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

    @Test func staleWindowCannotOverwriteSavedReadingsOrDisplayThemAfterReassignment() throws {
        let f = try FieldFormDraftTests.Fixture()
        let workflow = flow(f)
        let first = try workflow.open(jobID: f.job.id)
        let stale = try workflow.open(jobID: f.job.id)
        let readings = HoodTestDraftTests.sample()
        try workflow.persist(readings, session: first)
        var unsaved = readings
        unsaved.notes = "Different measurements"
        #expect(throws: FieldFormDraftError.changed) { try workflow.persist(unsaved, session: stale) }
        #expect(workflow.mayViewConflict(stale))
        let reloaded = try workflow.open(jobID: f.job.id)
        #expect(try workflow.read(reloaded) == readings)
        f.allowed = false
        #expect(!workflow.mayViewConflict(stale))
        #expect(throws: FieldFormDraftError.access) { try workflow.open(jobID: f.job.id, new: true) }
        f.allowed = true
        f.job.siteAddress = "Different test site"
        try f.context.save()
        #expect(!workflow.mayViewConflict(stale))
        #expect(try f.counts() == [0, 0, 0])
    }

    @Test func changedSiteKeepsOriginalReadingsAndResumesTheCorrectDraft() throws {
        let f = try FieldFormDraftTests.Fixture()
        let workflow = flow(f)
        let first = try workflow.open(jobID: f.job.id)
        let firstAddress = f.job.siteAddress
        let firstDraft = HoodTestDraftTests.sample()
        try workflow.persist(firstDraft, session: first)
        f.job.siteAddress = "Second test site"
        try f.context.save()
        #expect(throws: FieldFormDraftError.contextChanged) { try workflow.read(first) }
        #expect(throws: HoodTestWorkflow.NewSite.self) { try workflow.open(jobID: f.job.id) }
        let second = try workflow.open(jobID: f.job.id, new: true)
        #expect(second.record.slot != first.record.slot)
        #expect(try workflow.read(second).permit.isEmpty)
        var secondDraft = HoodTestDraftTests.sample()
        secondDraft.permit = "Second permit"
        try workflow.persist(secondDraft, session: second)
        #expect(throws: FieldFormDraftError.locked) { try workflow.open(jobID: f.job.id, new: true) }
        f.job.siteAddress = firstAddress
        try f.context.save()
        let firstAgain = try workflow.open(jobID: f.job.id)
        #expect(try workflow.read(firstAgain) == firstDraft)
        f.job.siteAddress = "Second test site"
        try f.context.save()
        let secondAgain = try workflow.open(jobID: f.job.id)
        #expect(try workflow.read(secondAgain) == secondDraft)
    }

    @Test func completedTestAtFormerSiteDoesNotBlockNewWorkOrLoseItsPDF() async throws {
        let f = try FieldFormDraftTests.Fixture()
        let workflow = flow(f)
        let session = try workflow.open(jobID: f.job.id)
        try workflow.persist(HoodTestDraftTests.sample(), session: session)
        let reviewed = try await workflow.preview(session)
        let saved = try workflow.file(reviewed, session: session)
        let file = try #require(saved)
        let originalName = f.customer.name
        f.customer.name = "Corrected customer"
        try f.context.save()
        #expect(throws: HoodTestWorkflow.NewSite.self) { try workflow.open(jobID: f.job.id) }
        let current = try workflow.open(jobID: f.job.id, new: true)
        #expect(current.record.state == .editing)
        #expect(current.record.attachmentID != session.record.attachmentID)
        #expect(try Data(contentsOf: file.attachment.localFileURL) == reviewed.data)
        f.customer.name = originalName
        try f.context.save()
        let previous = try workflow.open(jobID: f.job.id)
        #expect(previous.record.state == .completed)
        let preserved = try await workflow.preview(previous)
        #expect(preserved.data == reviewed.data)
        #expect(try f.counts() == [0, 1, 1])
    }

    @Test func restoredReviewFileStaysOutOfBillingAndCustomerEvidence() {
        func file(_ name: String) -> ServiceDocumentAttachment {
            ServiceDocumentAttachment(customer: nil, serviceCallID: UUID(), kind: .customerDocument,
                displayName: name, localFilePath: "/job/" + name, contentType: "application/pdf", fileSizeBytes: 256)
        }
        let restored = file("Hood-Test-\(UUID().uuidString).pdf")
        let ordinary = file("Hood-Test-Signed.pdf")
        #expect(!restored.canLinkToQuickBooksInvoiceAttachment)
        #expect(!restored.canLinkToQuickBooksInvoiceDocument)
        #expect(!restored.canLinkToQuickBooksEstimateDocument)
        #expect(ordinary.canLinkToQuickBooksInvoiceAttachment)
        #expect(ordinary.canLinkToQuickBooksInvoiceDocument)
        #expect(ordinary.canLinkToQuickBooksEstimateDocument)
        let rows = CustomerDocumentExporter.attachmentManifestSummaries(for: [restored, ordinary])
        #expect(rows.count == 1)
        #expect(rows.first?.detail.contains(ordinary.displayName) == true)
    }
}
