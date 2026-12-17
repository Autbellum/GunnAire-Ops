import Foundation
import SwiftData
import Testing
@testable import GunnAire_Ops

@MainActor struct HoodTestWorkflowTests {
    private func flow(_ fixture: FieldFormDraftTests.Fixture) -> HoodTestWorkflow {
        HoodTestWorkflow(forms: fixture.workflow, store: fixture.store,
                         directory: fixture.root.appendingPathComponent("reports"))
    }

    @Test func previewDoesNotFileAndOldPreviewCannotBeUsedAfterEditing() async throws {
        let f = try FieldFormDraftTests.Fixture()
        let workflow = flow(f)
        let session = try workflow.open(jobID: f.job.id)
        var draft = HoodTestDraftTests.sample()
        try workflow.persist(draft, session: session)
        let preview = try await workflow.preview(session)
        #expect(try f.counts() == [0, 0, 0])
        draft.notes = "Revised observations"
        try workflow.persist(draft, session: session)
        #expect(throws: FieldFormDraftError.changed) { try workflow.file(preview, session: session) }
        let reopened = try workflow.open(jobID: f.job.id)
        #expect(try workflow.read(reopened) == draft)
        let revised = try await workflow.preview(reopened)
        f.allowed = false
        #expect(throws: FieldFormDraftError.access) { try workflow.file(revised, session: reopened) }
        #expect(try f.counts() == [0, 0, 0])
    }

    @Test func interruptedAcknowledgementReusesTheReviewedBytesAndOriginalIDs() async throws {
        let f = try FieldFormDraftTests.Fixture()
        let workflow = flow(f)
        let session = try workflow.open(jobID: f.job.id)
        try workflow.persist(HoodTestDraftTests.sample(), session: session)
        let preview = try await workflow.preview(session)
        f.failAcknowledgement = true
        #expect(throws: FieldFormDraftTests.Fault.self) { try workflow.file(preview, session: session) }
        #expect(try f.counts() == [0, 1, 1])
        f.failAcknowledgement = false
        let reopened = try workflow.open(jobID: f.job.id)
        #expect(reopened.record.state == .completing)
        let restored = try await workflow.preview(reopened)
        #expect(restored.data == preview.data)
        #expect(try workflow.file(restored, session: reopened) == nil)
        #expect(reopened.record.state == .completed)
        #expect(try f.counts() == [0, 1, 1])
        let next = try workflow.open(jobID: f.job.id, new: true)
        #expect(next.record.attachmentID != session.record.attachmentID)
    }
}
