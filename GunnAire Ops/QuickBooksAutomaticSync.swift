import Combine
import CryptoKit
import Foundation
import SwiftData
import SwiftUI
import UIKit

/// When an unattended QuickBooks refresh may start.
nonisolated enum QuickBooksAutomaticSyncPolicy {
    /// Freshness target while the app is open.
    static let interval: TimeInterval = 15 * 60
    /// Extra random wait after each refresh. Devices signed in to one Apple
    /// account share records through CloudKit, which has no lock: two devices
    /// importing the same new record in the same minute would each create it.
    static let maximumStagger: TimeInterval = 5 * 60
    /// Time for records saved by another device to arrive after opening.
    static let openingPause: TimeInterval = 45
    /// How often the open app checks whether a refresh is due.
    static let pollInterval: TimeInterval = 30
    /// Unchanged checks are trusted only this long before a complete read.
    static let completeReadInterval: TimeInterval = 24 * 60 * 60
    static let firstRetry: TimeInterval = 2 * 60
    static let maximumRetry: TimeInterval = 60 * 60
    static let jitterShare = 0.2

    /// Doubling delay with jitter, so two administrator devices that collided
    /// on one collection do not keep colliding.
    static func retryDelay(failures: Int, jitter: Double) -> TimeInterval {
        let doublings = Double(min(max(failures, 1) - 1, 10))
        let delay = min(firstRetry * pow(2, doublings), maximumRetry)
        return delay * (1 + min(max(jitter, 0), 1) * jitterShare)
    }

    /// A device clock moved backwards must never postpone the refresh for
    /// longer than the policy's own limits.
    static func isDue(now: Date, lastCompleted: Date?, retryAfter: Date?, stagger: TimeInterval = 0) -> Bool {
        if let retryAfter {
            return now >= retryAfter ||
                retryAfter.timeIntervalSince(now) > maximumRetry * (1 + jitterShare)
        }
        guard let lastCompleted else { return true }
        return lastCompleted > now || now.timeIntervalSince(lastCompleted) >= interval + min(max(stagger, 0), maximumStagger)
    }
}

/// Decides which side's customer details an import may replace.
///
/// The last details both sides agreed on are remembered as digests. A change
/// on one side only is carried to the other. A change on both sides, or a
/// difference with no record of agreement, waits for a person.
struct QuickBooksCustomerAgreement {
    private(set) var digests: [String: String]
    /// Edits already reported this session, so they cannot cause a complete
    /// read on every check.
    private(set) var held: [String: String]
    /// The time of each QuickBooks version the app's details just replaced. A
    /// late change feed may still report it, and must not bring it back.
    private(set) var replaced: [String: Date]

    init(digests: [String: String] = [:], held: [String: String] = [:], replaced: [String: Date] = [:]) {
        self.digests = digests
        self.held = held
        self.replaced = replaced
    }

    struct Selection {
        var importable: [QuickBooksCustomer] = []
        /// Changed only in the app.
        var outgoing: [QuickBooksCustomerDifference] = []
        /// Changed on both sides, or not known to have agreed.
        var conflicts: [QuickBooksCustomerDifference] = []
        var keptLocalCount: Int { outgoing.count + conflicts.count }
    }

    func select(_ remote: [QuickBooksCustomer], local: [Customer]) -> Selection {
        let linked = Self.linked(local)
        var selection = Selection()
        for record in remote {
            // New and ambiguous customers go through the importer's own rules.
            guard let matches = linked[record.Id], matches.count == 1 else {
                selection.importable.append(record)
                continue
            }
            let app = QuickBooksCustomerDetails(matches[0]), quickBooks = QuickBooksCustomerDetails(record)
            let changedAt = record.MetaData?.lastUpdated
            if let changedAt, let replacedAt = replaced[record.Id], changedAt <= replacedAt { continue }
            if app == quickBooks || app.digest == digests[record.Id] || Self.isEarlierImport(app, of: record) {
                selection.importable.append(record)
                continue
            }
            let difference = QuickBooksCustomerDifference(localID: matches[0].id, remoteID: record.Id,
                app: app, quickBooks: quickBooks, quickBooksChangedAt: changedAt)
            if digests[record.Id] == quickBooks.digest, difference.canUpdateQuickBooks {
                selection.outgoing.append(difference)
            } else {
                selection.conflicts.append(difference)
            }
        }
        return selection
    }

    /// Whether the app holds an edit that has not been sent or reported yet.
    func hasNewEdits(in local: [Customer]) -> Bool {
        Self.linked(local).contains { identifier, matches in
            guard let agreed = digests[identifier], matches.count == 1 else { return false }
            let current = QuickBooksCustomerDetails(matches[0]).digest
            return current != agreed && current != held[identifier]
        }
    }

    /// Records agreement only where the saved customer now equals QuickBooks.
    mutating func recordAgreement(_ remote: [QuickBooksCustomer], local: [Customer]) {
        let linked = Self.linked(local)
        for record in remote {
            let details = QuickBooksCustomerDetails(record)
            guard let matches = linked[record.Id], matches.count == 1,
                  QuickBooksCustomerDetails(matches[0]) == details else { continue }
            agree(on: details, for: record.Id)
        }
    }

    mutating func agree(on details: QuickBooksCustomerDetails, for identifier: String) {
        digests[identifier] = details.digest
        held[identifier] = nil
    }

    /// The app's details are now confirmed in QuickBooks.
    mutating func recordSent(_ difference: QuickBooksCustomerDifference) {
        agree(on: difference.app, for: difference.remoteID)
        replaced[difference.remoteID] = difference.quickBooksChangedAt
    }

    mutating func hold(_ difference: QuickBooksCustomerDifference) {
        held[difference.remoteID] = difference.app.digest
    }

    private static func linked(_ local: [Customer]) -> [String: [Customer]] {
        Dictionary(grouping: local.filter { QuickBooksBillingIdentity.identifier($0.quickBooksID) != nil }) {
            QuickBooksBillingIdentity.identifier($0.quickBooksID) ?? ""
        }
    }

    /// Earlier imports saved only the first street line. A customer still
    /// holding exactly that was never edited and may receive the full address.
    private static func isEarlierImport(_ app: QuickBooksCustomerDetails, of remote: QuickBooksCustomer) -> Bool {
        app == QuickBooksCustomerDetails(name: remote.DisplayName, phone: remote.PrimaryPhone?.FreeFormNumber,
                                         email: remote.PrimaryEmailAddr?.Address, address: remote.BillAddr?.Line1)
    }
}

/// Sends app-only edits after an import and collects what needs a person.
@MainActor
enum QuickBooksCustomerEditDelivery {
    typealias Send = (QuickBooksCustomerDifference) async throws -> Void

    static func deliver(_ selection: QuickBooksCustomerAgreement.Selection, agreement: inout QuickBooksCustomerAgreement,
                        check: () throws -> Void, send: Send?) async throws
        -> (conflicts: [QuickBooksCustomerDifference], review: [String]) {
        var review: [String] = []
        for conflict in selection.conflicts { agreement.hold(conflict) }
        if !selection.conflicts.isEmpty {
            review.append("\(selection.conflicts.count) customer(s) have different details in the app and in QuickBooks. Neither was replaced. Review Customer Differences to choose.")
        }
        guard let send else {
            if !selection.outgoing.isEmpty {
                review.append("\(selection.outgoing.count) customer edit(s) have not been sent to QuickBooks.")
            }
            return (selection.conflicts, review)
        }
        for edit in selection.outgoing {
            try check()
            do {
                try await send(edit)
                agreement.recordSent(edit)
            } catch let error as QuickBooksCustomerUpdateError {
                try check()
                if error.waitsForReview { agreement.hold(edit) }
                review.append("\(edit.app.name): \(error.localizedDescription)")
                // One outage would fail every remaining edit the same way.
                if error == .unavailable { break }
            }
        }
        return (selection.conflicts, review)
    }
}

/// One complete unattended read and import, without any screen state.
@MainActor
enum QuickBooksAutomaticRefresh {
    typealias History = [QuickBooksChangeEntity: QuickBooksCollectionState]

    struct Imported {
        let history: History
        let agreement: QuickBooksCustomerAgreement
        let reviewMessage: String?
        let conflicts: [QuickBooksCustomerDifference]
    }

    enum Outcome {
        case unchanged
        case imported(Imported)
    }

    /// Waits between checks for a moment with no unsaved edits.
    static let quietPause: Duration = .seconds(2)
    static let maximumQuietPauses = 300

    /// - Parameters:
    ///   - applied: What this process last imported completely, or nil to
    ///     require a complete read.
    ///   - isBusy: Another QuickBooks publication is using the store.
    static func run(
        _ syncRun: QuickBooksSyncRun,
        context: ModelContext,
        applied: History?,
        agreement: QuickBooksCustomerAgreement,
        isBusy: () -> Bool = { false },
        sendCustomerEdit: QuickBooksCustomerEditDelivery.Send? = nil,
        pause: () async throws -> Void = { try await Task.sleep(for: quietPause) }
    ) async throws -> Outcome {
        guard let history = syncRun.sharedHistory else { throw QuickBooksChangeHistoryError.unavailable }
        if let applied, !agreement.hasNewEdits(in: try context.fetch(FetchDescriptor<Customer>())),
           try await isUnchanged(history, since: applied) { return .unchanged }

        func read<T: Decodable>(_ entity: QuickBooksChangeEntity, _ type: T.Type) async throws -> [T] {
            let records: [T] = try await syncRun.receiveResource(id: entity.resourceID) { completion in
                // Unattended work never falls back to a direct provider read.
                completion(.failure(QuickBooksChangeHistoryError.unavailable))
            }
            try syncRun.markSucceeded(entity.resourceID)
            return records
        }
        let customers = try await read(.customer, QuickBooksCustomer.self)
        let items = try await read(.item, QuickBooksItem.self)
        _ = try await read(.account, QuickBooksAccount.self)
        let estimates = try await read(.estimate, QuickBooksEstimate.self)
        _ = try await read(.bill, QuickBooksBill.self)
        _ = try await read(.vendorCredit, QuickBooksVendorCredit.self)
        _ = try await read(.purchase, QuickBooksPurchase.self)
        let vendors = try await read(.vendor, QuickBooksVendor.self)
        let payments = try await read(.payment, QuickBooksPayment.self)
        // Balances are read after payment activity, as in the manual refresh.
        let invoices = try await read(.invoice, QuickBooksInvoice.self)
        _ = try await read(.paymentMethod, QuickBooksPaymentMethod.self)
        _ = try await read(.salesReceipt, QuickBooksSalesReceipt.self)
        _ = try await read(.deposit, QuickBooksDeposit.self)

        var review: [String] = []
        var updatedAgreement = agreement
        var selection = QuickBooksCustomerAgreement.Selection()
        var pauses = 0
        while true {
            while context.hasChanges || isBusy() {
                guard pauses < maximumQuietPauses else { throw QuickBooksCatalogImportError.unsavedEdits }
                pauses += 1
                try await pause()
                try syncRun.check()
            }
            guard let catalogHistory = try await syncRun.prepareLocalImport() else {
                throw QuickBooksChangeHistoryError.unavailable
            }
            // Someone may have started editing while the history was rechecked.
            guard !context.hasChanges, !isBusy() else { continue }
            try syncRun.commit {
                selection = agreement.select(customers, local: try context.fetch(FetchDescriptor<Customer>()))
                do {
                    try QuickBooksLocalSync.importSnapshot(customers: selection.importable, items: items,
                        estimates: estimates, invoices: invoices, payments: payments, vendors: vendors,
                        into: context, catalogHistory: catalogHistory, uploadsPendingAttachments: false)
                } catch let partial as QuickBooksBillingImportReview {
                    // The importer saves the safe records before reporting these.
                    review.append(partial.localizedDescription)
                }
                updatedAgreement.recordAgreement(customers, local: try context.fetch(FetchDescriptor<Customer>()))
            }
            break
        }

        let delivery = try await QuickBooksCustomerEditDelivery.deliver(selection, agreement: &updatedAgreement,
            check: { try syncRun.check() }, send: sendCustomerEdit)
        review += delivery.review

        let affected = Set(invoices.map(\.Id)).union(payments.flatMap {
            QuickBooksPaymentAllocation.amountsByInvoiceID(for: $0).keys
        })
        let pendingChecks = try await FieldPaymentReceiptRefresh.afterImport(context: context,
            invoiceIDs: affected, check: { try syncRun.check() })
        if pendingChecks > 0 {
            review.append("\(pendingChecks) saved invoice accounting check(s) still need review.")
        }
        return .imported(Imported(history: history.verifiedStates(), agreement: updatedAgreement,
            reviewMessage: review.isEmpty ? nil : review.joined(separator: "\n"), conflicts: delivery.conflicts))
    }

    private static func isUnchanged(_ history: QuickBooksChangeHistoryClient, since applied: History) async throws -> Bool {
        guard applied.count == QuickBooksChangeEntity.allCases.count else { return false }
        for entity in QuickBooksChangeEntity.allCases {
            // Captures the latest QuickBooks changes on the server, then compares.
            guard try await history.captureState(of: entity) == applied[entity] else { return false }
        }
        return true
    }
}

/// Keeps QuickBooks current while an administrator has the app open, on any
/// screen. Manual sync and QuickBooks actions always take precedence.
@MainActor
final class QuickBooksAutomaticSync: ObservableObject {
    static let shared = QuickBooksAutomaticSync()

    enum Status: Equatable {
        case off
        case waiting
        case running
        case current
        case needsReview(String)
        case failed(String)
    }

    @Published private(set) var status: Status = .waiting
    /// Set only when a run confirmed every collection with nothing to review.
    @Published private(set) var lastConfirmedAt: Date?
    /// Per device, on unless an administrator turns it off here.
    @Published var isEnabled = !UserDefaults.standard.bool(forKey: QuickBooksAutomaticSync.disabledKey) {
        didSet {
            UserDefaults.standard.set(!isEnabled, forKey: Self.disabledKey)
            if !isEnabled { lifecycle.cancel() }
            status = isEnabled ? .waiting : .off
        }
    }

    /// Customers changed in both places, waiting for a person to choose.
    @Published private(set) var customerDifferences: [QuickBooksCustomerDifference] = []

    private static let disabledKey = "QuickBooksAutomaticSyncDisabledOnThisDevice"
    private let lifecycle = QuickBooksSyncLifecycle()
    private var task: Task<Void, Never>?
    private var holds: Set<String> = []
    private var scopeKey: String?
    private var applied: QuickBooksAutomaticRefresh.History?
    private var completeReadAt: Date?
    private var reviewMessage: String?
    private var heldCustomerEdits: [String: String] = [:]
    private var replacedCustomerVersions: [String: Date] = [:]
    private var isRequested = false
    private var lastFinishedAt: Date?
    private var retryAfter: Date?
    private var failures = 0
    private var stagger = Double.random(in: 0...QuickBooksAutomaticSyncPolicy.maximumStagger)
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private init() {
        if !isEnabled { status = .off }
    }

    var statusText: String {
        switch status {
        case .off: "Off on this device"
        case .waiting: "Waiting"
        case .running: "Refreshing…"
        case .current: "Up to date"
        case .needsReview: "Refreshed, needs review"
        case .failed: "Will retry"
        }
    }

    var statusDetail: String? {
        switch status {
        case .off, .waiting, .running, .current: nil
        case .needsReview(let message), .failed(let message): message
        }
    }

    // MARK: - Precedence

    /// Blocks new automatic runs, and stops a current one, while a named
    /// owner is using QuickBooks.
    func setHold(_ owner: String, _ held: Bool) {
        if held {
            holds.insert(owner)
            lifecycle.cancel()
        } else {
            holds.remove(owner)
        }
    }

    /// Stops a current run at once. Its records can no longer be saved.
    func stopCurrentRun() { lifecycle.cancel() }

    /// Stops a current run and waits for its request already on the wire, so
    /// the server never captures one collection for two runs at once.
    func yieldToForegroundWork() async {
        lifecycle.cancel()
        await task?.value
    }

    // MARK: - Running

    func syncIfDue(now: Date = Date()) {
        guard isEnabled, task == nil, holds.isEmpty, !GunnAireCloudKit.usesTestDatabase,
              GunnAireBackendService.isConfigured,
              let context = CompanyWorkspaceAccessController.shared.authorizedContainer?.mainContext else { return }
        let api = QuickBooksDataAPI.shared
        guard api.isAuthenticated, let key = try? api.captureWorkspaceWorkflow().successfulSyncDateKey else { return }
        adopt(key)
        let confirmed = UserDefaults.standard.object(forKey: key) as? Date
        if let confirmed, let lastFinishedAt, confirmed > lastFinishedAt {
            // A manual sync finished cleanly since the last automatic run, so
            // earlier review notes and comparison evidence are out of date.
            applied = nil
            completeReadAt = nil
            reviewMessage = nil
        }
        let lastCompleted = [lastFinishedAt, confirmed].compactMap { $0 }.max()
        guard QuickBooksAutomaticSyncPolicy.isDue(now: now, lastCompleted: isRequested ? nil : lastCompleted,
                                                  retryAfter: retryAfter, stagger: stagger)
        else { return }

        let run: QuickBooksSyncRun
        do {
            run = try lifecycle.begin(api: api, sharedHistoryRequest: { path, method, body in
                try await GunnAireBackendService.quickBooksChangeHistoryRequest(path: path, method: method, body: body)
            }) {
                try QuickBooksSyncAccessPolicy.validate(context: context)
            }
        } catch {
            recordFailure(error, now: now)
            return
        }
        let mayCompare = completeReadAt.map {
            now >= $0 && now.timeIntervalSince($0) < QuickBooksAutomaticSyncPolicy.completeReadInterval
        } ?? false
        let comparison = mayCompare ? applied : nil
        let agreement = storedAgreement(key)
        isRequested = false
        status = .running
        beginBackgroundTime()
        task = Task { @MainActor in
            defer {
                endBackgroundTime()
                task = nil
            }
            do {
                let outcome = try await run.perform {
                    guard await api.refreshSessionIfPossible() else { throw QuickBooksDataAPI.QBError.unauthorized }
                    try run.check()
                    return try await QuickBooksAutomaticRefresh.run(run, context: context, applied: comparison,
                        agreement: agreement, isBusy: { QuickBooksPublicationActivity.shared.isPublishing },
                        sendCustomerEdit: { try await QuickBooksCustomerUpdate.send($0, workflow: run.workflow) })
                }
                guard lifecycle.finish(run) else { status = isEnabled ? .waiting : .off; return }
                recordSuccess(outcome, key: key)
            } catch {
                // A stopped run is not a failure; it starts over when free.
                guard lifecycle.finish(run) else { status = isEnabled ? .waiting : .off; return }
                recordFailure(error, now: Date())
            }
        }
    }

    private static func agreementKey(_ scopeKey: String) -> String { "\(scopeKey).customerAgreement" }

    private func storedAgreement(_ key: String) -> QuickBooksCustomerAgreement {
        .init(digests: UserDefaults.standard.dictionary(forKey: Self.agreementKey(key)) as? [String: String] ?? [:],
              held: heldCustomerEdits, replaced: replacedCustomerVersions)
    }

    private func store(_ agreement: QuickBooksCustomerAgreement, key: String) {
        UserDefaults.standard.set(agreement.digests, forKey: Self.agreementKey(key))
        heldCustomerEdits = agreement.held
        replacedCustomerVersions = agreement.replaced
    }

    // MARK: - Customer details

    /// Checks at the next opportunity instead of waiting for the interval.
    func requestSync() { isRequested = true }

    /// What a requested import may replace. Without a verified QuickBooks
    /// scope there is no record of agreement, so differences are kept.
    func customerSelection(_ customers: [QuickBooksCustomer], context: ModelContext) throws -> QuickBooksCustomerAgreement.Selection {
        let key = try QuickBooksDataAPI.shared.captureWorkspaceWorkflow().successfulSyncDateKey
        if let key { adopt(key) }
        return (key.map(storedAgreement) ?? .init()).select(customers, local: try context.fetch(FetchDescriptor<Customer>()))
    }

    /// Completes a requested import: records what now agrees, sends app-only
    /// edits and lists the customers that need a choice.
    func finishRequestedImport(_ customers: [QuickBooksCustomer], selection: QuickBooksCustomerAgreement.Selection,
                               run: QuickBooksSyncRun, context: ModelContext) async throws -> [String] {
        try run.check()
        guard let key = run.workflow.successfulSyncDateKey else { return [] }
        adopt(key)
        var agreement = storedAgreement(key)
        agreement.recordAgreement(customers, local: try context.fetch(FetchDescriptor<Customer>()))
        store(agreement, key: key)
        // Details someone is still typing are not ready to send.
        var send: QuickBooksCustomerEditDelivery.Send?
        if !context.hasChanges {
            send = { try await QuickBooksCustomerUpdate.send($0, workflow: run.workflow) }
        }
        let delivery = try await QuickBooksCustomerEditDelivery.deliver(selection, agreement: &agreement,
            check: { try run.check() }, send: send)
        store(agreement, key: key)
        customerDifferences = delivery.conflicts
        return delivery.review
    }

    /// Applies one person's choice, then checks everything again.
    func resolve(_ difference: QuickBooksCustomerDifference, keepsApp: Bool) async throws {
        guard let context = CompanyWorkspaceAccessController.shared.authorizedContainer?.mainContext else {
            throw QuickBooksCustomerUpdateError.accessRequired
        }
        try QuickBooksSyncAccessPolicy.validate(context: context)
        let owner = "CustomerDifference"
        setHold(owner, true)
        defer { setHold(owner, false) }
        await yieldToForegroundWork()
        let workflow = try QuickBooksDataAPI.shared.captureWorkspaceWorkflow()
        guard let key = workflow.successfulSyncDateKey else { throw QuickBooksCustomerUpdateError.accessRequired }
        // Differences listed for another company were cleared with its scope.
        guard key == scopeKey, customerDifferences.contains(difference) else { throw QuickBooksCustomerUpdateError.localChanged }
        if keepsApp {
            let current = try context.fetch(FetchDescriptor<Customer>()).filter { $0.id == difference.localID }
            guard current.count == 1, QuickBooksCustomerDetails(current[0]) == difference.app else {
                throw QuickBooksCustomerUpdateError.localChanged
            }
            try await workflow.perform { _ in try await QuickBooksCustomerUpdate.send(difference, workflow: workflow) }
        } else {
            try QuickBooksCustomerUpdate.keepQuickBooks(difference, context: context)
        }
        var agreement = storedAgreement(key)
        if keepsApp {
            agreement.recordSent(difference)
        } else {
            agreement.agree(on: difference.quickBooks, for: difference.remoteID)
        }
        store(agreement, key: key)
        customerDifferences.removeAll { $0.id == difference.id }
        applied = nil
        requestSync()
    }

    /// A different company or QuickBooks connection inherits nothing.
    private func adopt(_ key: String) {
        guard scopeKey != key else { return }
        scopeKey = key
        applied = nil
        completeReadAt = nil
        reviewMessage = nil
        lastFinishedAt = nil
        retryAfter = nil
        failures = 0
        heldCustomerEdits = [:]
        replacedCustomerVersions = [:]
        customerDifferences = []
        lastConfirmedAt = nil
        status = .waiting
    }

    private func recordSuccess(_ outcome: QuickBooksAutomaticRefresh.Outcome, key: String) {
        let now = Date()
        if case .imported(let imported) = outcome {
            applied = imported.history
            completeReadAt = now
            reviewMessage = imported.reviewMessage
            store(imported.agreement, key: key)
            customerDifferences = imported.conflicts
        }
        lastFinishedAt = now
        stagger = Double.random(in: 0...QuickBooksAutomaticSyncPolicy.maximumStagger)
        retryAfter = nil
        failures = 0
        if let reviewMessage {
            status = .needsReview(reviewMessage)
        } else {
            status = .current
            lastConfirmedAt = now
            UserDefaults.standard.set(now, forKey: key)
        }
    }

    private func recordFailure(_ error: Error, now: Date) {
        failures += 1
        retryAfter = now.addingTimeInterval(QuickBooksAutomaticSyncPolicy.retryDelay(
            failures: failures, jitter: Double.random(in: 0...1)))
        status = .failed("Automatic QuickBooks sync did not finish. \(error.localizedDescription)")
    }

    // MARK: - Leaving the app

    /// Asks iOS for time to finish a run that is already under way. iOS decides
    /// how much; when it ends, the run stops and starts over on return.
    private func beginBackgroundTime() {
        endBackgroundTime()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "QuickBooks refresh") {
            MainActor.assumeIsolated {
                let sync = QuickBooksAutomaticSync.shared
                sync.lifecycle.cancel()
                sync.task?.cancel()
                sync.endBackgroundTime()
            }
        }
    }

    private func endBackgroundTime() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

/// Runs automatic sync for the verified administrator on every screen.
struct QuickBooksAutomaticSyncModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var access = CompanyWorkspaceAccessController.shared

    /// An unfocused Mac window is `inactive`, not closed, so only background
    /// stops the checks.
    private var isOpen: Bool { scenePhase != .background }

    func body(content: Content) -> some View {
        content.task(id: "\(access.generation)-\(isOpen)-\(access.verifiedRole == .admin)") {
            guard isOpen, access.verifiedRole == .admin, !GunnAireCloudKit.usesTestDatabase else { return }
            do { try await Task.sleep(for: .seconds(QuickBooksAutomaticSyncPolicy.openingPause)) }
            catch { return }
            while !Task.isCancelled {
                QuickBooksAutomaticSync.shared.syncIfDue()
                do { try await Task.sleep(for: .seconds(QuickBooksAutomaticSyncPolicy.pollInterval)) }
                catch { return }
            }
        }
    }
}

/// Lets a QuickBooks screen take precedence while it is working, and shows it
/// when an automatic run confirms the books.
struct QuickBooksAutomaticSyncPrecedenceModifier: ViewModifier {
    @ObservedObject private var automaticSync = QuickBooksAutomaticSync.shared
    @State private var owner = UUID().uuidString
    let isWorking: Bool
    let onConfirmed: (Date) -> Void

    init(isWorking: Bool, onConfirmed: @escaping (Date) -> Void) {
        self.isWorking = isWorking
        self.onConfirmed = onConfirmed
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: isWorking, initial: true) { _, working in
                automaticSync.setHold(owner, working)
            }
            .onDisappear { automaticSync.setHold(owner, false) }
            .onChange(of: automaticSync.lastConfirmedAt) { _, date in
                if let date { onConfirmed(date) }
            }
    }
}

/// The automatic sync line in QuickBooks Management's Sync Health section.
struct QuickBooksAutomaticSyncStatusRow: View {
    @ObservedObject private var automaticSync = QuickBooksAutomaticSync.shared
    @State private var showingDifferences = false

    var body: some View {
        Toggle("Sync Automatically on This Device", isOn: $automaticSync.isEnabled)
            .accessibilityIdentifier("QuickBooksAutomaticSyncToggle")
        LabeledContent("Automatic Sync", value: automaticSync.statusText)
            .accessibilityIdentifier("QuickBooksAutomaticSyncStatus")
        if let detail = automaticSync.statusDetail {
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if !automaticSync.customerDifferences.isEmpty {
            Button("Review Customer Differences (\(automaticSync.customerDifferences.count))") { showingDifferences = true }
                .accessibilityIdentifier("ReviewCustomerDifferences")
                .sheet(isPresented: $showingDifferences) { QuickBooksCustomerDifferencesView() }
        }
    }
}
