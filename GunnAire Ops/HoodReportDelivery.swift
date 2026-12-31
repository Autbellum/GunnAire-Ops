import SwiftUI
import SwiftData
import CryptoKit
import Foundation

/// A saved report can be reviewed without initiating a send. The reviewer
/// address comes from the authorized office account on the server.
struct HoodReportDelivery: View {
    let workflow: HoodTestWorkflow
    let session: FieldFormDraftSession
    let preview: HoodTestWorkflow.Preview
    @Environment(\.dismiss) private var dismiss
    @State private var operation: WorkspaceProviderOperation?
    @State private var recipient: String?
    @State private var status: String?
    @State private var submitting = false
    @State private var confirmed = false
    @State private var confirmSend = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let status { Text(status).font(.footnote) }
            if confirmed {
                Button("Review job billing") { openBilling() }.buttonStyle(.bordered)
            } else if let recipient {
                Text("Reviewer • \(recipient)").font(.callout).textSelection(.enabled)
                Button("Submit report for review") { confirmSend = true }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("SubmitHoodReport")
            } else {
                Button("Check reviewer and upload") { Task { await prepare() } }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.regularMaterial)
        .disabled(submitting)
        .confirmationDialog("Email the displayed unsigned PDF to \(recipient ?? "")?",
            isPresented: $confirmSend, titleVisibility: .visible) {
            Button("Send report") { Task { await submit() } }
        } message: {
            Text("Only this report goes to the reviewer. No invoice will be sent.")
        }
    }

    private func checkedJob(in context: ModelContext? = nil) throws -> ServiceCall {
        let job = try workflow.verify(session, in: context)
        guard CompanyWorkspaceAccessController.shared.verifiedRole == .admin,
              session.record.state == .completed, session.record.id == preview.id,
              session.record.revision == preview.revision else { throw GmailServerMailError.access }
        return job
    }

    private func verifiedUpload() throws -> UUID {
        let context = ModelContext(workflow.forms.context.container)
        context.autosaveEnabled = false
        let job = try checkedJob(in: context)
        let id = session.record.attachmentID
        let rows = try context.fetch(FetchDescriptor<ServiceDocumentAttachment>(predicate: #Predicate { $0.id == id }))
        guard rows.count == 1, let file = rows.first, file.serviceCallID == job.id,
              file.customer?.id == session.record.content?.job.customerID,
              file.kind == .customerDocument, file.contentType == "application/pdf",
              file.invoiceID == nil, file.estimateID == nil,
              try file.retainedCompanyUploadOperationID() == id,
              try Data(contentsOf: file.localFileURL) == preview.data else { throw FieldFormDraftError.completionReview }
        guard let remote = file.backendDocumentID, UUID(uuidString: remote) != nil else {
            throw HoodInputError("Wait for the shared upload or check the PDF in job Files, then check again.")
        }
        return id
    }

    private func prepare() async {
        guard !submitting else { return }
        submitting = true
        defer { submitting = false }
        status = "Checking the saved report and business mailbox…"
        do {
            _ = try verifiedUpload()
            let provider = try await GmailServerMail.capture(context: workflow.forms.context)
            guard let client = provider.serverMail else { throw GmailServerMailError.access }
            let address = try await client.hoodReviewer(operation: provider)
            try verifyReviewer(address)
            operation = provider
            recipient = address
            status = "Verify the reviewer and this PDF before sending."
        } catch {
            status = (error as? HoodInputError)?.localizedDescription ??
                "Could not verify the report or reviewer. Check shared Mail and the server’s reviewer setting."
        }
    }

    @discardableResult
    private func verifyReviewer(_ address: String) throws -> UUID {
        let current = try checkedJob()
        let persisted = ModelContext(workflow.forms.context.container)
        persisted.autosaveEnabled = false
        let saved = try checkedJob(in: persisted)
        for job in [current, saved] {
            guard let customer = job.customer,
                  GmailServerMail.isInternalReviewer(address, customerEmail: customer.email) else {
                throw HoodInputError("Check the customer email list. The reviewer must be a separate address.")
            }
        }
        return saved.id
    }

    private func submit() async {
        guard !submitting, !confirmed, let operation, let client = operation.serverMail, let recipient else { return }
        submitting = true
        defer { submitting = false }
        status = "Checking the original report and Gmail status…"
        do {
            let id = try verifiedUpload()
            let jobID = try verifyReviewer(recipient)
            let hash = SHA256.hash(data: preview.data).map { String(format: "%02x", $0) }.joined()
            let result = try await client.submitHoodReport(jobID: jobID, uploadID: id, sha256: hash,
                                                           recipient: recipient, operation: operation)
            _ = try checkedJob()
            guard result.state == .confirmed else { throw GmailServerMailError.pending }
            confirmed = true
            status = "Gmail confirmed the message in Sent. Invoice delivery requires a separate review."
        } catch {
            status = "Send unconfirmed. Check shared Mail before retrying this report. Billing has not started."
            self.recipient = nil
            self.operation = nil
        }
    }

    private func openBilling() {
        do {
            guard confirmed else { return }
            let persisted = ModelContext(workflow.forms.context.container)
            persisted.autosaveEnabled = false
            let id = session.record.slot.jobID
            var query = FetchDescriptor<Invoice>(predicate: #Predicate { $0.serviceCallID == id })
            query.fetchLimit = 1
            for source in [workflow.forms.context, persisted] {
                let job = try checkedJob(in: source)
                guard job.type != .estimate, job.status != .invoiced, job.canCreateInvoiceDocument,
                      try source.fetch(query).isEmpty else {
                    status = job.invoiceCreationBlockedMessage ?? "Review the job’s existing billing records in Billing."
                    return
                }
            }
            dismiss()
            GunnAireAppIntentRouter.storeInvoiceBuilderRoute(id)
        } catch { status = "Reopen the original job to verify billing access." }
    }
}
