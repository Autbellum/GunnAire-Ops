import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import GunnAire_Ops

@MainActor
struct QuickBooksAutomaticSyncTests {
    private let scope = QuickBooksChangeHistoryScope(companyID: UUID(), realmID: "fixture-realm", environment: "sandbox")

    /// Serves one page per collection from in-memory records.
    @MainActor private final class Server {
        let scope: QuickBooksChangeHistoryScope
        var records: [QuickBooksChangeEntity: [[String: Any]]] = [:]
        var methods: [String] = []
        var onRequest: ((Int) throws -> Void)?
        init(_ scope: QuickBooksChangeHistoryScope) { self.scope = scope }

        func request(path: String, method: String, body: Data?) async throws -> Data {
            methods.append(method)
            try onRequest?(methods.count)
            let payload: [String: String]
            if let body {
                payload = try JSONDecoder().decode([String: String].self, from: body)
            } else {
                let items = URLComponents(string: path)?.queryItems ?? []
                payload = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            }
            let entity = try #require(QuickBooksChangeEntity(rawValue: payload["entityType"] ?? ""))
            let after = Int(payload["afterSequence"] ?? "0") ?? 0
            let all = try (records[entity] ?? []).enumerated().map { index, fields in
                try Self.version(sequence: index + 1, fields: fields)
            }
            let response: [String: Any] = [
                "companyID": scope.companyID.uuidString.lowercased(), "realmID": scope.realmID,
                "environment": scope.environment, "entityType": entity.rawValue,
                "connectionRevision": String(repeating: "a", count: 64), "revision": 7,
                "capturedThrough": "2026-09-08T00:00:00.000000+00:00",
                "baselineAt": "2026-09-07T12:00:00.000000+00:00", "issueCode": NSNull(),
                "legacyEventsNeedingReview": 0, "applicationState": "not_applied",
                "versions": Array(all.dropFirst(after)), "versionCount": all.count,
                "afterSequence": after, "throughSequence": all.count, "nextAfterSequence": NSNull()
            ]
            return try JSONSerialization.data(withJSONObject: response)
        }

        private static func version(sequence: Int, fields: [String: Any]) throws -> [String: Any] {
            // Each later version of a record is newer in provider time.
            let time = String(format: "2026-09-07T10:00:%02d.000001+00:00", sequence)
            var record: [String: Any] = ["SyncToken": "1", "MetaData": ["LastUpdatedTime": time]]
            record.merge(fields) { _, new in new }
            let raw = String(decoding: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), as: UTF8.self)
            let digest = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
            return ["sequence": sequence, "entityID": try #require(record["Id"] as? String), "updatedAt": time,
                    "status": "present", "recordJSON": raw, "payloadSHA256": digest]
        }
    }

    private func context() throws -> ModelContext {
        let schema = GunnAireModelSchema.schema
        return ModelContext(try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ]))
    }

    private func begin(_ server: Server, _ lifecycle: QuickBooksSyncLifecycle,
                       check: @escaping () throws -> Void = {}) throws -> QuickBooksSyncRun {
        let api = QuickBooksDataAPI(testTokens: .init(accessToken: "fixture", expiration: .distantFuture),
            realmID: scope.realmID, environment: scope.environment, catalogCompanyID: scope.companyID,
            transport: { _ in
                Issue.record("Automatic sync used the direct provider connection")
                throw QuickBooksChangeHistoryError.invalid
            })
        return try lifecycle.begin(api: api, sharedHistoryRequest: server.request, validateAccess: check)
    }

    private func imported(_ outcome: QuickBooksAutomaticRefresh.Outcome) throws -> QuickBooksAutomaticRefresh.Imported {
        guard case .imported(let value) = outcome else {
            Issue.record("Expected an import")
            throw QuickBooksChangeHistoryError.incomplete
        }
        return value
    }

    private func customer(_ name: String, phone: String? = nil) -> [String: Any] {
        var record: [String: Any] = ["Id": "C1", "DisplayName": name]
        if let phone { record["PrimaryPhone"] = ["FreeFormNumber": phone] }
        return record
    }

    // MARK: - Schedule

    @Test func refreshIsDueAtOpenAndAgainOnlyAfterTheInterval() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let interval = QuickBooksAutomaticSyncPolicy.interval
        #expect(QuickBooksAutomaticSyncPolicy.isDue(now: now, lastCompleted: nil, retryAfter: nil))
        #expect(!QuickBooksAutomaticSyncPolicy.isDue(now: now, lastCompleted: now.addingTimeInterval(1 - interval), retryAfter: nil))
        #expect(QuickBooksAutomaticSyncPolicy.isDue(now: now, lastCompleted: now.addingTimeInterval(-interval), retryAfter: nil))
        #expect(!QuickBooksAutomaticSyncPolicy.isDue(now: now, lastCompleted: now.addingTimeInterval(-interval),
                                                     retryAfter: nil, stagger: 60))
        // A clock moved backwards cannot postpone the refresh.
        #expect(QuickBooksAutomaticSyncPolicy.isDue(now: now, lastCompleted: now.addingTimeInterval(86_400), retryAfter: nil))
    }

    @Test func failuresBackOffAndStayBounded() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(QuickBooksAutomaticSyncPolicy.retryDelay(failures: 1, jitter: 0) == 120)
        #expect(QuickBooksAutomaticSyncPolicy.retryDelay(failures: 2, jitter: 0) == 240)
        #expect(QuickBooksAutomaticSyncPolicy.retryDelay(failures: 500, jitter: 0) == 3_600)
        #expect(QuickBooksAutomaticSyncPolicy.retryDelay(failures: 500, jitter: 1) == 4_320)
        #expect(!QuickBooksAutomaticSyncPolicy.isDue(now: now, lastCompleted: nil, retryAfter: now.addingTimeInterval(60)))
        #expect(QuickBooksAutomaticSyncPolicy.isDue(now: now, lastCompleted: now, retryAfter: now))
    }

    // MARK: - Import

    @Test func completeRunImportsAndTheNextUnchangedCheckDownloadsNothing() async throws {
        let server = Server(scope), lifecycle = QuickBooksSyncLifecycle(), context = try context()
        server.records[.customer] = [customer("Fixture Customer")]
        server.records[.invoice] = [["Id": "I1", "CustomerRef": ["value": "C1"], "TotalAmt": 500, "Balance": 300]]
        let first = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: nil, agreement: .init()))
        #expect(first.history.count == QuickBooksChangeEntity.allCases.count)
        let invoice = try #require(try context.fetch(FetchDescriptor<Invoice>()).first)
        #expect(invoice.quickBooksBalanceDue == 300)
        #expect(invoice.customer.quickBooksID == "C1")

        server.methods = []
        let second = try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: first.history, agreement: first.agreement)
        guard case .unchanged = second else { Issue.record("Unchanged books were imported again"); return }
        // One capture for each collection, and no record download.
        #expect(server.methods == Array(repeating: "POST", count: 13))
    }

    @Test func anAddedVersionIsNoticedAndImported() async throws {
        let server = Server(scope), lifecycle = QuickBooksSyncLifecycle(), context = try context()
        server.records[.customer] = [customer("Before")]
        let first = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: nil, agreement: .init()))
        server.records[.customer]?.append(customer("After"))
        let second = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: first.history, agreement: first.agreement))
        #expect(second.reviewMessage == nil)
        #expect(try context.fetch(FetchDescriptor<Customer>()).map(\.name) == ["After"])
    }

    @Test func aFailedCollectionImportsNothing() async throws {
        let server = Server(scope), lifecycle = QuickBooksSyncLifecycle(), context = try context()
        server.records[.customer] = [customer("Fixture Customer")]
        // Customers download completely before this request fails.
        server.onRequest = { if $0 == 5 { throw URLError(.networkConnectionLost) } }
        let run = try begin(server, lifecycle)
        await #expect(throws: QuickBooksChangeHistoryError.unavailable) {
            _ = try await QuickBooksAutomaticRefresh.run(run, context: context, applied: nil, agreement: .init())
        }
        #expect(try context.fetchCount(FetchDescriptor<Customer>()) == 0)
    }

    @Test(arguments: ["cancelled", "revoked"])
    func aStoppedRunOrLostAdministratorAccessImportsNothing(reason: String) async throws {
        let server = Server(scope), lifecycle = QuickBooksSyncLifecycle(), context = try context()
        server.records[.customer] = [customer("Fixture Customer")]
        var isAdministrator = true
        let run = try begin(server, lifecycle) {
            guard isAdministrator else { throw CompanyWorkspaceFailure.administratorRequired }
        }
        // Stop at the last request, when every collection has been read.
        server.onRequest = { [server] _ in
            guard server.methods.filter({ $0 == "GET" }).count == 25 else { return }
            if reason == "cancelled" { lifecycle.cancel() } else { isAdministrator = false }
        }
        await #expect(throws: (any Error).self) {
            _ = try await QuickBooksAutomaticRefresh.run(run, context: context, applied: nil, agreement: .init())
        }
        #expect(try context.fetchCount(FetchDescriptor<Customer>()) == 0)
    }

    // MARK: - People's edits

    @Test func importWaitsForUnsavedEditsAndNeverSavesThem() async throws {
        let server = Server(scope), lifecycle = QuickBooksSyncLifecycle(), context = try context()
        context.autosaveEnabled = false
        server.records[.customer] = [customer("Fixture Customer")]
        let draft = Customer(name: "Being typed")
        context.insert(draft)
        var pauses = 0
        let outcome = try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle), context: context,
            applied: nil, agreement: .init(), pause: {
                pauses += 1
                #expect(try context.fetch(FetchDescriptor<Customer>()).allSatisfy { $0.quickBooksID == nil })
                if pauses == 3 { try context.save() }
            })
        _ = try imported(outcome)
        #expect(pauses == 3)
        #expect(try context.fetchCount(FetchDescriptor<Customer>()) == 2)
    }

    @Test func editsThatStayUnsavedStopTheRunWithoutImporting() async throws {
        let server = Server(scope), lifecycle = QuickBooksSyncLifecycle(), context = try context()
        context.autosaveEnabled = false
        server.records[.customer] = [customer("Fixture Customer")]
        context.insert(Customer(name: "Being typed"))
        let run = try begin(server, lifecycle)
        await #expect(throws: QuickBooksCatalogImportError.self) {
            _ = try await QuickBooksAutomaticRefresh.run(run, context: context, applied: nil, agreement: .init(), pause: {})
        }
        #expect(context.hasChanges)
        #expect(try context.fetch(FetchDescriptor<Customer>()).map(\.name) == ["Being typed"])
    }

    /// Previously a requested import replaced app edits and an unattended one
    /// only kept them. Now an app-only edit is sent, once.
    @Test func anAppOnlyEditIsSentToQuickBooksOnce() async throws {
        let server = Server(scope), lifecycle = QuickBooksSyncLifecycle(), context = try context()
        server.records[.customer] = [customer("Fixture Customer", phone: "555-0100")]
        let first = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: nil, agreement: .init()))
        let saved = try #require(try context.fetch(FetchDescriptor<Customer>()).first)
        saved.phone = "555-0199"
        try context.save()

        var sent: [QuickBooksCustomerDifference] = []
        // An unsent edit is noticed even though QuickBooks has not changed.
        let second = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: first.history, agreement: first.agreement, sendCustomerEdit: { sent.append($0) }))
        #expect(sent.map(\.app.phone) == ["555-0199"] && sent.map(\.quickBooks.phone) == ["555-0100"])
        #expect(second.reviewMessage == nil && second.conflicts.isEmpty)

        // The feed still reports the replaced version: it stays replaced.
        let third = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: nil, agreement: second.agreement, sendCustomerEdit: { sent.append($0) }))
        #expect(saved.phone == "555-0199" && sent.count == 1 && third.conflicts.isEmpty)
    }

    @Test func aCustomerChangedOnBothSidesWaitsForAChoice() async throws {
        let server = Server(scope), lifecycle = QuickBooksSyncLifecycle(), context = try context()
        server.records[.customer] = [customer("Fixture Customer", phone: "555-0100")]
        let first = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: nil, agreement: .init()))
        let saved = try #require(try context.fetch(FetchDescriptor<Customer>()).first)
        saved.phone = "555-0199"
        try context.save()
        server.records[.customer]?.append(customer("Fixture Customer", phone: "555-0111"))

        let second = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: first.history, agreement: first.agreement,
            sendCustomerEdit: { _ in Issue.record("A conflict was sent without a choice") }))
        let conflict = try #require(second.conflicts.first)
        #expect(saved.phone == "555-0199" && conflict.quickBooks.phone == "555-0111")
        #expect(second.reviewMessage != nil)
        // A reported conflict does not force a complete read on every check.
        #expect(!second.agreement.hasNewEdits(in: [saved]))

        try QuickBooksCustomerUpdate.keepQuickBooks(conflict, context: context)
        #expect(saved.phone == "555-0111")
        // The same choice cannot be applied to details that have since moved on.
        #expect(throws: QuickBooksCustomerUpdateError.localChanged) {
            try QuickBooksCustomerUpdate.keepQuickBooks(conflict, context: context)
        }
    }

    @Test func aFailedChoiceRestoresTheAppsDetails() throws {
        struct SaveFailure: Error {}
        let context = try context()
        let local = Customer(quickBooksID: "C1", name: "Fixture Customer", phone: "555-0199")
        context.insert(local)
        try context.save()
        let difference = QuickBooksCustomerDifference(localID: local.id, remoteID: "C1", app: .init(local),
            quickBooks: .init(name: "Other", phone: nil, email: nil, address: nil), quickBooksChangedAt: nil)
        #expect(throws: SaveFailure.self) {
            try QuickBooksCustomerUpdate.keepQuickBooks(difference, context: context, save: { _ in throw SaveFailure() })
        }
        #expect(local.name == "Fixture Customer" && local.phone == "555-0199")
    }

    @Test func undeliveredEditsAreReportedAndNeverRecordedAsAgreed() async throws {
        let edits = ["C1", "C2"].map { id in
            QuickBooksCustomerDifference(localID: UUID(), remoteID: id,
                app: .init(name: "Fixture", phone: "555-0199", email: nil, address: nil),
                quickBooks: .init(name: "Fixture", phone: "555-0100", email: nil, address: nil), quickBooksChangedAt: nil)
        }
        let failures: [(QuickBooksCustomerUpdateError, Int)] = [(.unavailable, 1), (.changed, 2), (.rejected, 2)]
        for (error, attempts) in failures {
            var agreement = QuickBooksCustomerAgreement(), calls = 0
            let result = try await QuickBooksCustomerEditDelivery.deliver(.init(outgoing: edits), agreement: &agreement,
                check: {}, send: { _ in calls += 1; throw error })
            #expect(calls == attempts && result.review.count == attempts)
            #expect(agreement.digests.isEmpty)
        }
    }

    @Test func removingADetailIsLeftForAPersonInQuickBooks() {
        let local = Customer(quickBooksID: "C1", name: "Fixture Customer")
        let remote = QuickBooksCustomer(Id: "C1", DisplayName: "Fixture Customer",
            PrimaryPhone: .init(FreeFormNumber: "555-0100"), PrimaryEmailAddr: nil, BillAddr: nil)
        var agreement = QuickBooksCustomerAgreement()
        agreement.agree(on: .init(remote), for: "C1")
        let selection = agreement.select([remote], local: [local])
        #expect(selection.outgoing.isEmpty && selection.conflicts.count == 1)
        #expect(selection.conflicts.first?.canUpdateQuickBooks == false)
    }

    @Test func quickBooksChangeReachesACustomerNobodyEditedInTheApp() throws {
        let local = Customer(quickBooksID: "C1", name: "Fixture Customer", phone: "555-0100")
        let old = QuickBooksCustomer(Id: "C1", DisplayName: "Fixture Customer",
            PrimaryPhone: .init(FreeFormNumber: "555-0100"), PrimaryEmailAddr: nil, BillAddr: nil)
        let new = QuickBooksCustomer(Id: "C1", DisplayName: "Fixture Customer",
            PrimaryPhone: .init(FreeFormNumber: "555-0111"), PrimaryEmailAddr: nil, BillAddr: nil)
        var agreement = QuickBooksCustomerAgreement()
        // With no record of agreement, a difference is kept for review.
        #expect(agreement.select([new], local: [local]).keptLocalCount == 1)
        agreement.recordAgreement([old], local: [local])
        let selection = agreement.select([new], local: [local])
        #expect(selection.importable.map(\.Id) == ["C1"] && selection.keptLocalCount == 0)
        // Disagreeing values never become the agreed baseline.
        let before = agreement.digests
        agreement.recordAgreement([new], local: [local])
        #expect(agreement.digests == before)
    }

    /// Importing between the send and the saved ID would add a second invoice.
    @Test func importWaitsUntilAPublishedInvoiceHasItsQuickBooksID() async throws {
        let server = Server(scope), lifecycle = QuickBooksSyncLifecycle(), context = try context()
        let activity = QuickBooksPublicationActivity()
        let local = Customer(name: "Fixture Customer")
        local.quickBooksID = "C1"
        let invoice = Invoice(customer: local, amount: 500)
        context.insert(local)
        context.insert(invoice)
        try context.save()
        server.records[.customer] = [customer("Fixture Customer")]
        server.records[.invoice] = [["Id": "I1", "CustomerRef": ["value": "C1"], "TotalAmt": 500, "Balance": 500]]
        activity.begin()
        var pauses = 0
        _ = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle), context: context,
            applied: nil, agreement: .init(), isBusy: { activity.isPublishing }, pause: {
                pauses += 1
                #expect(try context.fetchCount(FetchDescriptor<Invoice>()) == 1)
                guard pauses == 2 else { return }
                invoice.quickBooksID = "I1"
                try context.save()
                activity.end()
            }))
        #expect(pauses == 2)
        #expect(try context.fetch(FetchDescriptor<Invoice>()).map(\.id) == [invoice.id])
    }

    @Test func overlappingPublicationsHoldImportsUntilTheLastOneEnds() {
        let activity = QuickBooksPublicationActivity()
        #expect(!activity.isPublishing)
        activity.begin()
        activity.begin()
        activity.end()
        #expect(activity.isPublishing)
        activity.end()
        activity.end()
        #expect(!activity.isPublishing)
        activity.begin()
        #expect(activity.isPublishing)
    }
}
