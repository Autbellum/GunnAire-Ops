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

/// Decides which customers an unattended refresh may write.
///
/// The app has no path that publishes an edited name, phone, email or address
/// of an already linked customer, and a snapshot import replaces all four with
/// QuickBooks' values. That is a deliberate choice when an administrator
/// presses Sync, but running it unattended would quietly undo field edits. So
/// the last values both sides agreed on are remembered as digests, and a
/// customer edited in the app since then keeps the app's values.
struct QuickBooksCustomerAgreement {
    private(set) var digests: [String: String]

    init(digests: [String: String] = [:]) { self.digests = digests }

    static func digest(name: String, email: String?, phone: String?, address: String?) -> String {
        // Length-prefixed so no two field combinations share one encoding.
        let encoded = [name, email, phone, address].map { value in
            value.map { "\($0.utf8.count):\($0)" } ?? "-"
        }.joined(separator: "|")
        return SHA256.hash(data: Data(encoded.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func digest(_ customer: Customer) -> String {
        digest(name: customer.name, email: customer.email, phone: customer.phone, address: customer.address)
    }

    static func digest(_ remote: QuickBooksCustomer) -> String {
        digest(name: remote.DisplayName, email: remote.PrimaryEmailAddr?.Address,
               phone: remote.PrimaryPhone?.FreeFormNumber, address: remote.BillAddr?.singleLine)
    }

    /// Earlier imports saved only the first street line. A customer still
    /// holding exactly that was never edited and may receive the full address.
    private static func isEarlierImport(_ customer: Customer, of remote: QuickBooksCustomer) -> Bool {
        digest(customer) == digest(name: remote.DisplayName, email: remote.PrimaryEmailAddr?.Address,
                                   phone: remote.PrimaryPhone?.FreeFormNumber, address: remote.BillAddr?.Line1)
    }

    struct Selection {
        let importable: [QuickBooksCustomer]
        let keptLocalCount: Int
    }

    func select(_ remote: [QuickBooksCustomer], local: [Customer]) -> Selection {
        let linked = Dictionary(grouping: local) { QuickBooksBillingIdentity.identifier($0.quickBooksID) ?? "" }
        var importable: [QuickBooksCustomer] = [], kept = 0
        for record in remote {
            // New and ambiguous customers go through the importer's own rules.
            guard let matches = linked[record.Id], matches.count == 1 else {
                importable.append(record)
                continue
            }
            let current = Self.digest(matches[0])
            if current == Self.digest(record) || current == digests[record.Id] ||
                Self.isEarlierImport(matches[0], of: record) {
                importable.append(record)
            } else {
                kept += 1
            }
        }
        return Selection(importable: importable, keptLocalCount: kept)
    }

    /// Records agreement only where the saved customer now equals QuickBooks.
    mutating func recordAgreement(_ remote: [QuickBooksCustomer], local: [Customer]) {
        let linked = Dictionary(grouping: local) { QuickBooksBillingIdentity.identifier($0.quickBooksID) ?? "" }
        for record in remote {
            let value = Self.digest(record)
            guard let matches = linked[record.Id], matches.count == 1,
                  Self.digest(matches[0]) == value else { continue }
            digests[record.Id] = value
        }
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
        pause: () async throws -> Void = { try await Task.sleep(for: quietPause) }
    ) async throws -> Outcome {
        guard let history = syncRun.sharedHistory else { throw QuickBooksChangeHistoryError.unavailable }
        if let applied, try await isUnchanged(history, since: applied) { return .unchanged }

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
                let selection = agreement.select(customers, local: try context.fetch(FetchDescriptor<Customer>()))
                do {
                    try QuickBooksLocalSync.importSnapshot(customers: selection.importable, items: items,
                        estimates: estimates, invoices: invoices, payments: payments, vendors: vendors,
                        into: context, catalogHistory: catalogHistory, uploadsPendingAttachments: false)
                } catch let partial as QuickBooksBillingImportReview {
                    // The importer saves the safe records before reporting these.
                    review.append(partial.localizedDescription)
                }
                updatedAgreement.recordAgreement(customers, local: try context.fetch(FetchDescriptor<Customer>()))
                if selection.keptLocalCount > 0 {
                    review.append("\(selection.keptLocalCount) customer(s) have different contact details in the app and in QuickBooks. The app's details were kept. Sync All replaces them with QuickBooks' details.")
                }
            }
            break
        }

        let affected = Set(invoices.map(\.Id)).union(payments.flatMap {
            QuickBooksPaymentAllocation.amountsByInvoiceID(for: $0).keys
        })
        let pendingChecks = try await FieldPaymentReceiptRefresh.afterImport(context: context,
            invoiceIDs: affected, check: { try syncRun.check() })
        if pendingChecks > 0 {
            review.append("\(pendingChecks) saved invoice accounting check(s) still need review.")
        }
        return .imported(Imported(history: history.verifiedStates(), agreement: updatedAgreement,
            reviewMessage: review.isEmpty ? nil : review.joined(separator: "\n")))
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

    private static let disabledKey = "QuickBooksAutomaticSyncDisabledOnThisDevice"
    private let lifecycle = QuickBooksSyncLifecycle()
    private var task: Task<Void, Never>?
    private var holds: Set<String> = []
    private var scopeKey: String?
    private var applied: QuickBooksAutomaticRefresh.History?
    private var completeReadAt: Date?
    private var reviewMessage: String?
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
        guard QuickBooksAutomaticSyncPolicy.isDue(now: now, lastCompleted: lastCompleted,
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
        let agreement = QuickBooksCustomerAgreement(
            digests: UserDefaults.standard.dictionary(forKey: Self.agreementKey(key)) as? [String: String] ?? [:])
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
                        agreement: agreement, isBusy: { AutomaticOutboundSync.shared.isPublishing })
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
        lastConfirmedAt = nil
        status = .waiting
    }

    private func recordSuccess(_ outcome: QuickBooksAutomaticRefresh.Outcome, key: String) {
        let now = Date()
        if case .imported(let imported) = outcome {
            applied = imported.history
            completeReadAt = now
            reviewMessage = imported.reviewMessage
            UserDefaults.standard.set(imported.agreement.digests, forKey: Self.agreementKey(key))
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
    }
}
