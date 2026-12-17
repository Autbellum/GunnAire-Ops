import Foundation
import Testing
@testable import GunnAire_Ops

@MainActor struct HoodReportDeliveryTests {
    @MainActor private final class Mailbox {
        let scope = GmailServerScope(company: .init(companyID: UUID(), backendOrigin: "https://office.example.invalid",
                                                    actorEmail: "operator@example.invalid"), grantID: UUID())
        var recipient = "reviewer@example.invalid"
        var permitted = true
        var wrongReply = false
        var submissions: [[String: String]] = []
        let jobID = UUID()
        let uploadID = UUID()
        let digest = String(repeating: "a", count: 64)

        func provider() throws -> WorkspaceProviderOperation {
            let client = try GmailServerMail(scope: scope, check: { [self] in
                guard permitted else { throw GmailServerMailError.access }
            }, request: { [self] path, method, body, _ in
                #expect(path.hasPrefix("/api/google/mail/hood-review"))
                var response = ["companyID": scope.company.companyID.uuidString,
                                "grantID": scope.grantID.uuidString, "actorEmail": scope.company.actorEmail]
                if method == "GET" {
                    #expect(body == nil)
                    response["recipient"] = recipient
                } else {
                    #expect(method == "POST")
                    let bytes = try #require(body)
                    submissions.append(try JSONDecoder().decode([String: String].self, from: bytes))
                    response["id"] = wrongReply ? UUID().uuidString : uploadID.uuidString
                    response["state"] = "confirmed"
                    response["kind"] = "send"
                    response["messageID"] = "fixture"
                    response["threadID"] = "fixturethread"
                }
                return try JSONEncoder().encode(response)
            })
            return WorkspaceProviderOperation(serverMail: client) { (try? client.check()) != nil }
        }

        func submit(_ operation: WorkspaceProviderOperation) async throws -> GmailServerOperation {
            let client = try #require(operation.serverMail)
            return try await client.submitHoodReport(jobID: jobID, uploadID: uploadID, sha256: digest,
                                                      recipient: recipient, operation: operation)
        }
    }

    @Test func onlyAnExplicitSubmissionPostsTheExistingFileReference() async throws {
        let box = Mailbox()
        let operation = try box.provider()
        let client = try #require(operation.serverMail)
        let address = try await client.hoodReviewer(operation: operation)
        #expect(address == box.recipient)
        #expect(box.submissions.isEmpty)
        let response = try await box.submit(operation)
        #expect(response.state == .confirmed)
        #expect(box.submissions == [["companyID": box.scope.company.companyID.uuidString.lowercased(),
                                     "grantID": box.scope.grantID.uuidString.lowercased(),
                                     "operationID": box.uploadID.uuidString.lowercased(),
                                     "jobID": box.jobID.uuidString.lowercased(),
                                     "sha256": box.digest, "recipient": box.recipient]])
    }

    @Test func rejectsUnrelatedResponseAndRevokedSession() async throws {
        let box = Mailbox()
        let operation = try box.provider()
        box.wrongReply = true
        await #expect(throws: GmailServerMailError.invalid) { try await box.submit(operation) }
        box.permitted = false
        await #expect(throws: (any Error).self) { try await box.submit(operation) }
        #expect(box.submissions.count == 1)
    }

    @Test func multipleRecipientsAndMixedGrantsNeverReachTransport() async throws {
        let box = Mailbox()
        let operation = try box.provider()
        let another = try box.provider()
        let client = try #require(operation.serverMail)
        await #expect(throws: GmailServerMailError.access) { try await client.hoodReviewer(operation: another) }
        box.recipient += ",other@example.invalid"
        await #expect(throws: (any Error).self) { try await client.hoodReviewer(operation: operation) }
        await #expect(throws: (any Error).self) { try await box.submit(operation) }
        #expect(box.submissions.isEmpty)
    }

    @Test func reviewerCannotBeHiddenInCustomerMailboxes() {
        let reviewer = "reviewer@example.invalid"
        #expect(GmailServerMail.isInternalReviewer(reviewer, customerEmail: nil))
        #expect(GmailServerMail.isInternalReviewer(reviewer, customerEmail: "Office <office@example.invalid>"))
        #expect(!GmailServerMail.isInternalReviewer(reviewer, customerEmail: "office@example.invalid, Office <REVIEWER@example.invalid>"))
        #expect(!GmailServerMail.isInternalReviewer(reviewer, customerEmail: "office@example.invalid; other@example.invalid"))
        #expect(!GmailServerMail.isInternalReviewer("bad-address", customerEmail: nil))
    }
}
