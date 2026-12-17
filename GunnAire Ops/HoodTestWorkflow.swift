import Foundation
import SwiftData
import CryptoKit

/// Hood measurements use the same encrypted revision checks and job permissions as
/// other field work. A dedicated journal keeps structured data out of plain text forms.
@MainActor struct HoodTestWorkflow {
    let forms: FieldFormDraftWorkflow
    let store: FieldFormDraftStore
    let directory: URL
    private static let slotID = UUID(uuidString: "3AC8D52A-7F39-4723-8720-8A30FAC7463F")!
    private static let draftID = UUID(uuidString: "9F2B6988-39F7-4299-A734-78817F2AF266")!
    private static let digestID = UUID(uuidString: "CDF5C7A0-48A7-477D-A71F-2AE94CF225D8")!

    static func live(context: ModelContext, actorEmail: String?) throws -> Self {
        let forms = try FieldFormDraftWorkflow.live(context: context, actorEmail: actorEmail)
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { throw FieldFormDraftError.storage }
        return Self(forms: forms, store: .hoodTests,
                    directory: base.appendingPathComponent("HoodReports").appendingPathComponent(forms.scope.storageKey))
    }

    private func content(_ job: ServiceCall) throws -> FieldFormDraftContent {
        guard job.status != .cancelled else { throw FieldFormDraftError.contextChanged }
        let template = FieldFormTemplate(id: Self.slotID, title: "Hood Performance Test", questions: [
            FieldFormQuestion(id: Self.draftID, label: "Measurements", kind: .text, required: true),
            FieldFormQuestion(id: Self.digestID, label: "Reviewed PDF", kind: .text, required: true)
        ])
        return try FieldFormDraftWorkflow.content(template: template, job: job)
    }

    private static func sameSite(_ lhs: FieldFormDraftJob, _ rhs: FieldFormDraftJob) -> Bool {
        lhs.customerID == rhs.customerID && lhs.customerName == rhs.customerName &&
            lhs.siteAddress == rhs.siteAddress && lhs.serviceLocationID == rhs.serviceLocationID
    }

    nonisolated struct NewSite: LocalizedError {
        var errorDescription: String? {
            "The customer or site changed. The original readings are kept separately. Start a blank test for the current site."
        }
    }

    /// Keep the original job slot accessible if the office corrects a site and
    /// then restores it. A different customer or site gets a separate journal.
    private static func alternateID(for site: FieldFormDraftJob) throws -> UUID {
        let key = try JSONEncoder().encode([Self.slotID.uuidString, site.customerID.uuidString,
            site.customerName, site.siteAddress, site.serviceLocationID?.uuidString ?? ""])
        var bytes = Array(SHA256.hash(data: key).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    func open(jobID: UUID, new: Bool = false) throws -> FieldFormDraftSession {
        let job = try forms.requireJob(jobID)
        var data = try content(job)
        var slot = FieldFormDraftSlot(scope: forms.scope, jobID: jobID, templateID: Self.slotID)
        var previous = try store.read(slot)
        if let site = previous?.content?.job, !Self.sameSite(site, data.job) {
            slot = FieldFormDraftSlot(scope: forms.scope, jobID: jobID, templateID: try Self.alternateID(for: data.job))
            previous = try store.read(slot)
            guard previous != nil || new else { throw NewSite() }
        }
        if let site = previous?.content?.job, !Self.sameSite(site, data.job) {
            throw FieldFormDraftError.contextChanged
        }
        let record: FieldFormDraftRecord
        if let previous, !new {
            record = previous
        } else {
            guard previous == nil || previous?.state == .completed else { throw FieldFormDraftError.locked }
            var draft = HoodTestDraft()
            draft.technician = job.assignedTechnician?.name ?? ""
            data.answers[Self.draftID] = try Self.encode(draft)
            record = FieldFormDraftRecord(slot: slot, content: data, revision: previous.map { $0.revision + 1 } ?? 0)
            try store.write(record, previous?.revision)
        }
        let session = try FieldFormDraftSession(record: record, store: store) {
            _ = try forms.requireJob(jobID)
        }
        _ = try verify(session)
        return session
    }

    @discardableResult
    func verify(_ session: FieldFormDraftSession, in context: ModelContext? = nil) throws -> ServiceCall {
        try session.verify()
        return try requireSite(session.record, in: context)
    }

    /// A stale window may show its own unsaved values only while the actor still
    /// has access to that exact site. This never authorizes writing or filing.
    func mayViewConflict(_ session: FieldFormDraftSession) -> Bool {
        (try? requireSite(session.record, in: nil)) != nil
    }

    private func requireSite(_ record: FieldFormDraftRecord, in context: ModelContext?) throws -> ServiceCall {
        guard record.slot.scope == forms.scope, let original = record.content else { throw FieldFormDraftError.access }
        let id = record.slot.templateID
        guard try id == Self.slotID || id == Self.alternateID(for: original.job) else { throw FieldFormDraftError.access }
        let job = try forms.requireJob(record.slot.jobID, in: context)
        let current = try content(job)
        guard Self.sameSite(current.job, original.job) else { throw FieldFormDraftError.contextChanged }
        return job
    }

    private static func encode(_ draft: HoodTestDraft) throws -> String {
        String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
    }

    func read(_ session: FieldFormDraftSession) throws -> HoodTestDraft {
        try verify(session)
        guard let encoded = session.record.content?.answers[Self.draftID] else { throw FieldFormDraftError.storage }
        return try JSONDecoder().decode(HoodTestDraft.self, from: Data(encoded.utf8))
    }

    func persist(_ draft: HoodTestDraft, session: FieldFormDraftSession) throws {
        try verify(session)
        try session.save([Self.draftID: try Self.encode(draft)])
    }

    struct Preview: Identifiable {
        let id: UUID
        let revision: Int
        let data: Data
        fileprivate init(_ record: FieldFormDraftRecord, data: Data) {
            id = record.id
            revision = record.revision
            self.data = data
        }
    }

    private func file(_ record: FieldFormDraftRecord) -> URL {
        directory.appendingPathComponent("Hood-Test-\(record.attachmentID.uuidString).pdf")
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func preview(_ session: FieldFormDraftSession) async throws -> Preview {
        let draft = try read(session)
        let record = session.record
        guard let original = record.content else { throw FieldFormDraftError.storage }
        let bytes: Data
        if record.state == .editing {
            let report = try draft.report(customer: original.job.customerName, address: original.job.siteAddress,
                                          jobID: record.slot.jobID)
            bytes = try await Task.detached(priority: .userInitiated) { try HoodReportPDF.render(report) }.value
        } else {
            bytes = try Data(contentsOf: file(record))
            guard digest(bytes) == original.answers[Self.digestID] else { throw FieldFormDraftError.completionReview }
        }
        try verify(session)
        guard session.record == record else { throw FieldFormDraftError.changed }
        return Preview(record, data: bytes)
    }

    struct SavedFile {
        let context: ModelContext
        let attachment: ServiceDocumentAttachment
        let bytes: Data
    }

    /// The reviewed bytes are the bytes written. On interruption, recover the same
    /// file, activity and attachment IDs before permitting another report.
    func file(_ preview: Preview, session: FieldFormDraftSession) throws -> SavedFile? {
        try verify(session)
        let record = session.record
        guard preview.id == record.id, preview.revision == record.revision, !preview.data.isEmpty,
              let original = record.content, [.editing, .completing].contains(record.state) else {
            throw FieldFormDraftError.changed
        }
        let transaction = ModelContext(forms.context.container)
        transaction.autosaveEnabled = false
        let job = try verify(session, in: transaction)
        try forms.verifyFileLineage(job: job, in: transaction)
        let url = file(record)
        let hash = digest(preview.data)
        if record.state == .editing {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try preview.data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var answers = original.answers
            answers[Self.digestID] = hash
            try session.save(answers)
            try session.begin()
        }
        guard session.record.content?.answers[Self.digestID] == hash,
              try Data(contentsOf: url) == preview.data, let date = session.record.completedAt else {
            throw FieldFormDraftError.completionReview
        }
        let fileID = record.attachmentID
        let activityID = record.activityID
        let files = try transaction.fetch(FetchDescriptor<ServiceDocumentAttachment>(
            predicate: #Predicate { $0.id == fileID }))
        let activities = try transaction.fetch(FetchDescriptor<ServiceCallActivity>(
            predicate: #Predicate { $0.id == activityID }))
        let action = "Hood test filed"
        if !files.isEmpty || !activities.isEmpty {
            guard files.count == 1, activities.count == 1, files[0].serviceCallID == job.id,
                  files[0].customer?.id == original.job.customerID, files[0].localFilePath == url.path,
                  files[0].contentType == "application/pdf", files[0].fileSizeBytes == preview.data.count,
                  activities[0].serviceCallID == job.id, activities[0].action == action,
                  activities[0].actorEmail == forms.scope.actorEmail else { throw FieldFormDraftError.completionReview }
            try session.finish()
            return nil
        }
        let attachment = ServiceDocumentAttachment(id: fileID, customer: job.customer, serviceCallID: job.id,
            kind: .customerDocument, displayName: url.lastPathComponent,
            caption: "Hood Performance Test • Unsigned field report", localFilePath: url.path,
            contentType: "application/pdf", fileSizeBytes: preview.data.count, createdAt: date)
        transaction.insert(attachment)
        transaction.insert(ServiceCallActivity(id: activityID, serviceCallID: job.id, action: action,
            detail: "Saved the unsigned hood performance report in job Files.",
            actorEmail: forms.scope.actorEmail, occurredAt: date))
        try verify(session)
        try transaction.save()
        try session.finish()
        AutomaticGoogleDriveArchive.shared.wakeAfterSave(attachment, context: transaction)
        return SavedFile(context: transaction, attachment: attachment, bytes: preview.data)
    }

    func upload(_ file: SavedFile) async {
        #if DEBUG
        if GunnAireCloudKit.usesTestDatabase { return }
        #endif
        let attachment = file.attachment
        guard GunnAireBackendService.isConfigured, let jobID = attachment.serviceCallID else { return }
        func verifyFile() throws {
            let job = try forms.requireJob(jobID, in: file.context)
            guard !attachment.isDeleted, attachment.serviceCallID == job.id,
                  job.customer?.id == attachment.customer?.id, attachment.backendDocumentID == nil,
                  try Data(contentsOf: attachment.localFileURL) == file.bytes else {
                throw FieldFormDraftError.completionReview
            }
        }
        do {
            try verifyFile()
            let stored = try await GunnAireBackendService.uploadDocument(
                operationID: try attachment.retainedCompanyUploadOperationID(), data: file.bytes,
                filename: attachment.displayName, contentType: attachment.contentType, kind: attachment.kindRaw,
                serviceCallID: jobID, invoiceID: nil, estimateID: nil, customerName: attachment.customer?.name)
            try verifyFile()
            guard UUID(uuidString: stored.id) != nil else { throw FieldFormDraftError.storage }
            attachment.markSharedCompanyStored(id: stored.id)
            try file.context.save()
        } catch {
            guard (try? verifyFile()) != nil else { return }
            attachment.markSharedCompanyUploadFailed("Upload unconfirmed. Check the original PDF in job Files before retrying.")
            try? file.context.save()
        }
    }
}
