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

    /// Pins both behaviors: a requested import still replaces contact details
    /// with QuickBooks' values, and an unattended one keeps an app edit.
    @Test func automaticSyncKeepsAnEditedCustomerThatManualSyncReplaces() async throws {
        let server = Server(scope), lifecycle = QuickBooksSyncLifecycle(), context = try context()
        server.records[.customer] = [customer("Fixture Customer", phone: "555-0100")]
        let first = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: nil, agreement: .init()))
        let saved = try #require(try context.fetch(FetchDescriptor<Customer>()).first)
        saved.phone = "555-0199"
        try context.save()

        let second = try imported(try await QuickBooksAutomaticRefresh.run(try begin(server, lifecycle),
            context: context, applied: nil, agreement: first.agreement))
        #expect(saved.phone == "555-0199")
        #expect(second.reviewMessage != nil)

        let remote = QuickBooksCustomer(Id: "C1", DisplayName: "Fixture Customer",
            PrimaryPhone: .init(FreeFormNumber: "555-0100"), PrimaryEmailAddr: nil, BillAddr: nil)
        try QuickBooksLocalSync.importSnapshot(customers: [remote], items: [], estimates: [], invoices: [],
            payments: [], vendors: [], into: context)
        #expect(saved.phone == "555-0100")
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
}
