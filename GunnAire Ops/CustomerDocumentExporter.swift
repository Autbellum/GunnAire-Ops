import Foundation
import SwiftData
import UIKit

enum CustomerDocumentExportError: LocalizedError {
    case documentsDirectoryUnavailable
    case authoritativeTaxRequired(String)
    case statementNeedsReview(String)
    case fieldFormNeedsReview(String)
    case textLayoutUnavailable
    case sourceChangedDuringRender

    var errorDescription: String? {
        switch self {
        case .documentsDirectoryUnavailable:
            return "The app documents folder is unavailable."
        case .authoritativeTaxRequired(let message):
            return message
        case .statementNeedsReview(let message):
            return message
        case .fieldFormNeedsReview(let message):
            return message
        case .textLayoutUnavailable:
            return "The complete document could not be laid out. Your saved records and any previous PDF are unchanged. Please try again."
        case .sourceChangedDuringRender:
            return "These records changed while the document was being prepared, so it was not saved. Nothing was sent. Open the record and prepare the document again."
        }
    }
}

enum CustomerAccountStatementAgingBucket: String, CaseIterable, Equatable {
    case current
    case days1To30
    case days31To60
    case days61To90
    case days91Plus

    var displayName: String {
        switch self {
        case .current: "Current"
        case .days1To30: "1–30 days"
        case .days31To60: "31–60 days"
        case .days61To90: "61–90 days"
        case .days91Plus: "91+ days"
        }
    }
}

struct CustomerAccountStatementPaymentEntry: Equatable {
    let date: Date
    let amount: Double
    let isRefund: Bool
    let method: String
    let isSettlementPending: Bool
}

struct CustomerAccountStatementInvoiceEntry: Equatable {
    let invoiceID: UUID
    let reference: String
    let quickBooksReference: String?
    let quickBooksBalanceUpdatedAt: Date?
    let issuedAt: Date
    let dueAt: Date
    let workType: InvoiceWorkType
    let serviceAddress: String?
    let invoiceTotal: Double
    let balanceDue: Double
    let netRecordedPayments: Double
    let dueStatus: String
    let daysPastDue: Int
    let agingBucket: CustomerAccountStatementAgingBucket
    let paymentActivity: [CustomerAccountStatementPaymentEntry]
    let usesQuickBooksBalance: Bool
}

struct CustomerAccountStatementSnapshot: Equatable {
    let customerID: UUID
    let asOf: Date
    let entries: [CustomerAccountStatementInvoiceEntry]
    let preparedAt: Date
    let calendar: Calendar
    let isHistoricalProjection: Bool
    let reviewMessages: [String]

    var timeZoneIdentifier: String { calendar.timeZone.identifier }
    var exportBlockingMessage: String? { reviewMessages.first }
    var balanceSourceSummary: String {
        isHistoricalProjection
            ? "Dated app activity only; historical invoice and accounting values are not verified."
            : "Saved QuickBooks-linked balances and locally recorded invoice activity. This is not a live accounting refresh."
    }

    var openInvoiceCount: Int { entries.count }
    var totalBalance: Double { entries.reduce(0) { $0 + $1.balanceDue } }

    func balance(in bucket: CustomerAccountStatementAgingBucket) -> Double {
        entries.filter { $0.agingBucket == bucket }.reduce(0) { $0 + $1.balanceDue }
    }

    var agingSummary: String {
        CustomerAccountStatementAgingBucket.allCases
            .map { "\($0.displayName): \(balance(in: $0).formatted(.currency(code: "USD")))" }
            .joined(separator: " • ")
    }
}

/// An immutable, model-free description of one customer document. Everything
/// the renderer needs is copied in by value, so no SwiftData model ever
/// crosses an isolation boundary and the rendered bytes describe the records
/// exactly as they stood when the plan was captured.
nonisolated struct BusinessDocumentRenderPlan: Sendable, Equatable {
    struct Row: Sendable, Equatable {
        let label: String
        let value: String
    }

    struct Section: Sendable, Equatable {
        let title: String
        let rows: [Row]
        let keepsTogether: Bool
    }

    /// Paths and captions are frozen at projection, but the file behind a path
    /// is not. Size and modification date are recorded so that a photo replaced
    /// or deleted while the document rendered fails the export instead of
    /// silently producing a stale or incomplete customer record.
    struct Photo: Sendable, Equatable {
        let filePath: String
        let caption: String
        let fileSize: Int
        let modifiedAt: Date?
        /// Automatic billing snapshots retain exact source bytes off the main
        /// actor. Manual exports still read their guarded local path.
        let frozenData: Data?

        nonisolated static func fingerprint(_ path: String) -> (size: Int, modifiedAt: Date?) {
            let values = try? URL(fileURLWithPath: path)
                .resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return (values?.fileSize ?? -1, values?.contentModificationDate)
        }

        nonisolated var matchesFileOnDisk: Bool {
            let current = Self.fingerprint(filePath)
            return current.size == fileSize && current.modifiedAt == modifiedAt
        }
    }

    let title: String
    let customerBlock: String
    let sections: [Section]
    let approvalSignatureImageBase64: String?
    let photos: [Photo]
    let generatedAt: Date
}

/// A render plan together with the source values it was projected from. The
/// values are captured before rendering begins and are never recaptured: they
/// exist so that the records can be proven unchanged before the finished bytes
/// are published, rather than silently relabelled as current.
nonisolated struct PreparedCustomerDocument: Sendable, Equatable {
    let plan: BusinessDocumentRenderPlan
    let fileName: String
    let sourceValues: [String]
    /// The document header is drawn from the customer record but is not part of
    /// `mailSourceValues`, so it is carried separately. Without it a name or
    /// address edited while the document rendered would escape the fence.
    let customerHeader: [String]
    let customerID: UUID
    let documentID: UUID
}

enum CustomerDocumentExporter {
    /// Retains registration metadata without reading a deleted model's business
    /// properties after suspension. These closures stay on the main actor.
    @MainActor
    private struct RetainedInput {
        let isCurrent: @MainActor () -> Bool

        init<Model: PersistentModel>(_ model: Model) {
            let context = model.modelContext
            let identity = model.persistentModelID
            isCurrent = {
                guard !model.isDeleted, model.modelContext === context,
                      model.persistentModelID == identity else { return false }
                guard let context else { return true }
                let registered: Model? = context.registeredModel(for: identity)
                return registered === model
            }
        }
    }

    @MainActor
    private static func retainedInputs(
        customer: Customer?, estimate: Estimate? = nil, invoice: Invoice? = nil,
        serviceCall: ServiceCall? = nil, payments: [Payment] = [],
        attachments: [ServiceDocumentAttachment] = [], equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = [], fieldFormTemplates: [FieldFormTemplate] = [],
        fieldFormResponses: [FieldFormResponse] = [], timeEntries: [TimeEntry] = [],
        serviceCallActivities: [ServiceCallActivity] = []
    ) -> [RetainedInput] {
        var inputs: [RetainedInput] = []
        if let customer { inputs.append(RetainedInput(customer)) }
        if let estimate { inputs.append(RetainedInput(estimate)) }
        if let invoice { inputs.append(RetainedInput(invoice)) }
        if let serviceCall { inputs.append(RetainedInput(serviceCall)) }
        inputs += payments.map(RetainedInput.init)
        inputs += attachments.map(RetainedInput.init)
        inputs += equipmentProfiles.map(RetainedInput.init)
        inputs += serviceCalls.map(RetainedInput.init)
        inputs += fieldFormTemplates.map(RetainedInput.init)
        inputs += fieldFormResponses.map(RetainedInput.init)
        inputs += timeEntries.map(RetainedInput.init)
        inputs += serviceCallActivities.map(RetainedInput.init)
        return inputs
    }

    /// Source values only: no PDF rendering, file reads, or provider I/O. The
    /// same row builders used by the documents keep draft validation aligned
    /// with customer-visible text. Generated PDFs are outputs, not new inputs.
    static func mailSourceValues(
        estimate: Estimate?, invoice: Invoice?, serviceCall: ServiceCall?,
        payments: [Payment], attachments: [ServiceDocumentAttachment],
        equipmentProfiles: [CustomerEquipment], serviceCalls: [ServiceCall],
        fieldFormTemplates: [FieldFormTemplate] = [], fieldFormResponses: [FieldFormResponse] = [],
        timeEntries: [TimeEntry] = [], materialReadiness: JobMaterialCloseoutSummary = .notApplicable,
        serviceCallActivities: [ServiceCallActivity] = [], requireWorkPerformedLog: Bool = true
    ) -> [String] {
        let sourceAttachments = attachments.filter {
            !$0.isUnsignedHoodReport &&
            ![ServiceDocumentAttachmentKind.estimateSupport, .invoiceSupport, .serviceReport].contains($0.kind)
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        let orderedPayments = payments.sorted {
            $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date < $1.date
        }
        var sections: [DocumentSection] = []
        var values: [String] = []
        if let estimate {
            sections += estimateSections(estimate: estimate, serviceCall: serviceCall,
                attachments: sourceAttachments, equipmentProfiles: equipmentProfiles.sorted { $0.id.uuidString < $1.id.uuidString }, serviceCalls: serviceCalls.sorted { $0.id.uuidString < $1.id.uuidString })
            values += [estimate.customerApprovalSignatureImageBase64 ?? "", estimate.customerApprovalBlockedMessage ?? ""]
        }
        if let invoice {
            sections += invoiceSections(invoice: invoice, serviceCall: serviceCall, payments: orderedPayments,
                attachments: sourceAttachments, equipmentProfiles: equipmentProfiles.sorted { $0.id.uuidString < $1.id.uuidString }, serviceCalls: serviceCalls.sorted { $0.id.uuidString < $1.id.uuidString })
            values += [invoice.customerSignatureImageBase64 ?? "", invoice.paymentCollectionBlockedMessage ?? ""]
        }
        if let serviceCall {
            let scoped = onsiteReportAttachments(for: sourceAttachments, serviceCall: serviceCall,
                estimate: estimate, invoice: invoice)
            sections += onsiteReportSections(serviceCall: serviceCall, estimate: estimate, invoice: invoice,
                payments: orderedPayments, attachments: scoped, equipmentProfiles: equipmentProfiles.sorted { $0.id.uuidString < $1.id.uuidString },
                serviceCalls: serviceCalls.sorted { $0.id.uuidString < $1.id.uuidString },
                fieldFormTemplates: fieldFormTemplates.sorted { $0.id.uuidString < $1.id.uuidString },
                fieldFormResponses: fieldFormResponses.sorted { $0.id.uuidString < $1.id.uuidString },
                timeEntries: timeEntries.sorted { $0.id.uuidString < $1.id.uuidString },
                materialReadiness: materialReadiness,
                serviceCallActivities: serviceCallActivities.sorted { $0.id.uuidString < $1.id.uuidString },
                requireWorkPerformedLog: requireWorkPerformedLog)
        }
        for section in sections {
            values.append(section.title)
            for row in section.rows { values += [row.label, row.value] }
        }
        for attachment in sourceAttachments where
            (estimate != nil && attachment.estimateID == estimate?.id) ||
            (invoice != nil && attachment.invoiceID == invoice?.id) ||
            (serviceCall != nil && attachment.serviceCallID == serviceCall?.id) {
            values += [attachment.id.uuidString, attachment.kindRaw, attachment.displayName,
                attachment.caption ?? "", attachment.localFilePath, attachment.contentType,
                String(attachment.fileSizeBytes), attachment.createdAt.description,
                attachment.customerEquipmentID?.uuidString ?? ""]
        }
        return values
    }

    static func customerEmailAttachmentURLs(
        primaryDocumentURL: URL,
        serviceCallID: UUID?,
        invoiceID: UUID? = nil,
        estimateID: UUID? = nil,
        attachments: [ServiceDocumentAttachment]
    ) -> [URL] {
        var urls = [primaryDocumentURL]
        guard let serviceCallID else { return urls }

        let primaryPath = primaryDocumentURL.standardizedFileURL.path
        let onsiteReports = attachments
            .filter({
                $0.serviceCallID == serviceCallID &&
                    $0.kind == .serviceReport &&
                    !$0.localFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            })
            .sorted(by: { lhs, rhs in
                if lhs.createdAt == rhs.createdAt {
                    return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedDescending
                }
                return lhs.createdAt > rhs.createdAt
            })

        let latestOnsiteReport: ServiceDocumentAttachment?
        if let invoiceID {
            latestOnsiteReport = onsiteReports.first { $0.invoiceID == invoiceID } ??
                onsiteReports.first { report in
                    guard let estimateID else { return false }
                    return report.invoiceID == nil && report.estimateID == estimateID
                } ??
                singleConvertedEstimateReport(in: onsiteReports)
        } else if let estimateID {
            latestOnsiteReport = onsiteReports.first { $0.estimateID == estimateID }
        } else {
            latestOnsiteReport = onsiteReports.first
        }

        guard let latestOnsiteReport else {
            return urls
        }

        let onsiteReportURL = latestOnsiteReport.localFileURL.standardizedFileURL
        if onsiteReportURL.path != primaryPath {
            urls.append(onsiteReportURL)
        }
        return urls
    }

    private static func singleConvertedEstimateReport(in onsiteReports: [ServiceDocumentAttachment]) -> ServiceDocumentAttachment? {
        let convertedReports = onsiteReports.filter { report in
            report.invoiceID == nil && report.estimateID != nil
        }
        let estimateIDs = Set(convertedReports.compactMap(\.estimateID))
        guard estimateIDs.count == 1 else { return nil }
        return convertedReports.first
    }

    @MainActor
    static func preparedOnsiteReport(
        serviceCall: ServiceCall,
        estimate: Estimate?,
        invoice: Invoice?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = [],
        fieldFormTemplates: [FieldFormTemplate] = [],
        fieldFormResponses: [FieldFormResponse] = [],
        timeEntries: [TimeEntry] = [],
        materialReadiness: JobMaterialCloseoutSummary = .notApplicable,
        serviceCallActivities: [ServiceCallActivity] = [],
        requireWorkPerformedLog: Bool = false,
        includeFinancials: Bool = true
    ) throws -> PreparedCustomerDocument {
        let scopedAttachments = onsiteReportAttachments(
            for: attachments,
            serviceCall: serviceCall,
            estimate: estimate,
            invoice: invoice
        )
        let title = "\(serviceCall.type.displayName) Report"
        let fileName = makeFileName(
            prefix: "GunnAire-Onsite-Report",
            customerName: serviceCall.customer.name,
            descriptor: onsiteReportFileDescriptor(serviceCall: serviceCall, estimate: estimate, invoice: invoice)
        )
        let sections = onsiteReportSections(
            serviceCall: serviceCall,
            estimate: estimate,
            invoice: invoice,
            payments: payments,
            attachments: scopedAttachments,
            equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls,
            fieldFormTemplates: fieldFormTemplates,
            fieldFormResponses: fieldFormResponses,
            timeEntries: timeEntries,
            materialReadiness: materialReadiness,
            serviceCallActivities: serviceCallActivities,
            requireWorkPerformedLog: requireWorkPerformedLog,
            includeFinancials: includeFinancials
        )
        return PreparedCustomerDocument(
            plan: renderPlan(
                title: title,
                customer: serviceCall.customer,
                sections: sections,
                imageAttachments: scopedAttachments,
                imageServiceCall: serviceCall,
                imageEquipmentProfiles: equipmentProfiles
            ),
            fileName: uniqueExportFileName(fileName),
            sourceValues: onsiteReportSourceValues(serviceCall: serviceCall, estimate: estimate,
                invoice: invoice, payments: payments, attachments: attachments,
                equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls,
                fieldFormTemplates: fieldFormTemplates, fieldFormResponses: fieldFormResponses,
                timeEntries: timeEntries, materialReadiness: materialReadiness,
                serviceCallActivities: serviceCallActivities,
                requireWorkPerformedLog: requireWorkPerformedLog),
            customerHeader: customerHeaderValues(serviceCall.customer),
            customerID: serviceCall.customer.id,
            documentID: serviceCall.id
        )
    }

    @MainActor
    private static func onsiteReportSourceValues(
        serviceCall: ServiceCall,
        estimate: Estimate?,
        invoice: Invoice?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment],
        equipmentProfiles: [CustomerEquipment],
        serviceCalls: [ServiceCall],
        fieldFormTemplates: [FieldFormTemplate],
        fieldFormResponses: [FieldFormResponse],
        timeEntries: [TimeEntry],
        materialReadiness: JobMaterialCloseoutSummary,
        serviceCallActivities: [ServiceCallActivity],
        requireWorkPerformedLog: Bool
    ) -> [String] {
        mailSourceValues(estimate: estimate, invoice: invoice, serviceCall: serviceCall,
            payments: payments, attachments: attachments, equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls, fieldFormTemplates: fieldFormTemplates,
            fieldFormResponses: fieldFormResponses, timeEntries: timeEntries,
            materialReadiness: materialReadiness, serviceCallActivities: serviceCallActivities,
            requireWorkPerformedLog: requireWorkPerformedLog)
    }

    @MainActor
    static func exportOnsiteReport(
        serviceCall: ServiceCall,
        estimate: Estimate?,
        invoice: Invoice?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = [],
        fieldFormTemplates: [FieldFormTemplate] = [],
        fieldFormResponses: [FieldFormResponse] = [],
        timeEntries: [TimeEntry] = [],
        materialReadiness: JobMaterialCloseoutSummary = .notApplicable,
        serviceCallActivities: [ServiceCallActivity] = [],
        requireWorkPerformedLog: Bool = false,
        includeFinancials: Bool = true
    ) throws -> URL {
        let prepared = try preparedOnsiteReport(serviceCall: serviceCall, estimate: estimate,
            invoice: invoice, payments: payments, attachments: attachments,
            equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls,
            fieldFormTemplates: fieldFormTemplates, fieldFormResponses: fieldFormResponses,
            timeEntries: timeEntries, materialReadiness: materialReadiness,
            serviceCallActivities: serviceCallActivities,
            requireWorkPerformedLog: requireWorkPerformedLog, includeFinancials: includeFinancials)
        return try writeDocument(renderDocumentData(prepared.plan), fileName: prepared.fileName)
    }

    /// Off-main-actor sibling of `exportOnsiteReport`. Field reports carry the
    /// job photos, so this is the path that benefits most from moving image
    /// decoding and rasterization away from layout.
    @MainActor
    static func exportOnsiteReportOffMainActor(
        serviceCall: ServiceCall,
        estimate: Estimate?,
        invoice: Invoice?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = [],
        fieldFormTemplates: [FieldFormTemplate] = [],
        fieldFormResponses: [FieldFormResponse] = [],
        timeEntries: [TimeEntry] = [],
        materialReadiness: JobMaterialCloseoutSummary = .notApplicable,
        serviceCallActivities: [ServiceCallActivity] = [],
        requireWorkPerformedLog: Bool = false,
        includeFinancials: Bool = true,
        beforePublication: (@MainActor () async -> Void)? = nil,
        authorize: @MainActor () throws -> Void
    ) async throws -> URL {
        guard !serviceCall.isDeleted, let customer = serviceCall.customer else {
            throw CustomerDocumentExportError.sourceChangedDuringRender
        }
        let retained = retainedInputs(customer: customer, estimate: estimate, invoice: invoice,
            serviceCall: serviceCall, payments: payments, attachments: attachments,
            equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls,
            fieldFormTemplates: fieldFormTemplates, fieldFormResponses: fieldFormResponses,
            timeEntries: timeEntries, serviceCallActivities: serviceCallActivities)
        guard retained.allSatisfy({ $0.isCurrent() }) else {
            throw CustomerDocumentExportError.sourceChangedDuringRender
        }
        let prepared = try preparedOnsiteReport(serviceCall: serviceCall, estimate: estimate,
            invoice: invoice, payments: payments, attachments: attachments,
            equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls,
            fieldFormTemplates: fieldFormTemplates, fieldFormResponses: fieldFormResponses,
            timeEntries: timeEntries, materialReadiness: materialReadiness,
            serviceCallActivities: serviceCallActivities,
            requireWorkPerformedLog: requireWorkPerformedLog, includeFinancials: includeFinancials)

        let staged = try await renderDetached(prepared)
        // Test-only seam: lets a caller act at the one moment that matters —
        // the document is rendered, nothing is published, the fences are next.
        // Production callers pass nothing, so there is no shared mutable state.
        if let beforePublication { await beforePublication() }
        return try publishOrDiscard(staged: staged, prepared: prepared, retained: retained, authorize: authorize,
            currentSourceValues: {
                onsiteReportSourceValues(serviceCall: serviceCall, estimate: estimate,
                    invoice: invoice, payments: payments, attachments: attachments,
                    equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls,
                    fieldFormTemplates: fieldFormTemplates, fieldFormResponses: fieldFormResponses,
                    timeEntries: timeEntries, materialReadiness: materialReadiness,
                    serviceCallActivities: serviceCallActivities,
                    requireWorkPerformedLog: requireWorkPerformedLog)
            }, currentIdentity: { (serviceCall.customer, serviceCall.id) })
    }

    /// Renders and writes the bytes off the main actor. Only Sendable values
    /// cross the boundary, so the detached task cannot reach a SwiftData model
    /// or the main actor. The file it produces is staged, not published: it is
    /// a sibling of its destination so that publishing is a metadata-only
    /// replace, and an existing customer PDF is never overwritten by a document
    /// whose fences have not yet passed.
    nonisolated static func renderDetached(_ prepared: PreparedCustomerDocument) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try stageDocument(renderDocumentData(prepared.plan), fileName: prepared.fileName)
        }.value
    }

    nonisolated private static func stageDocument(_ data: Data, fileName: String) throws -> URL {
        let staged = try exportFolder()
            .appendingPathComponent(stagingPrefix + UUID().uuidString + "-" + fileName)
        do {
            try data.write(to: staged, options: .atomic)
            return staged
        } catch {
            discardStagedDocument(staged)
            throw error
        }
    }

    /// Publishing is a rename, so a rejected document cannot replace a complete
    /// one already on disk, and the expensive write has already happened.
    nonisolated private static func publishDocument(staged: URL, fileName: String) throws -> URL {
        let url = try exportFolder().appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: staged)
        } else {
            try FileManager.default.moveItem(at: staged, to: url)
        }
        return url
    }

    nonisolated private static func discardStagedDocument(_ staged: URL) {
        try? FileManager.default.removeItem(at: staged)
    }

    nonisolated static let stagingPrefix = ".staging-"

    /// Cancellation, current authorization and the exact original source are all
    /// required before the staged document is published. Anything that fails
    /// here leaves the previous PDF, if any, exactly as it was.
    @MainActor
    private static func publishOrDiscard(
        staged: URL,
        prepared: PreparedCustomerDocument,
        retained: [RetainedInput],
        authorize: @MainActor () throws -> Void,
        currentSourceValues: @MainActor () -> [String],
        currentIdentity: @MainActor () -> (customer: Customer?, documentID: UUID?)
    ) throws -> URL {
        do {
            try Task.checkCancellation()
            // Authorization runs before any retained model is read again, so a
            // record deleted or replaced while the renderer worked is never
            // touched on the strength of a session that has already ended.
            try authorize()
            guard retained.allSatisfy({ $0.isCurrent() }) else {
                throw CustomerDocumentExportError.sourceChangedDuringRender
            }
            let identity = currentIdentity()
            try requireUnchanged(prepared, customerID: identity.customer?.id,
                documentID: identity.documentID,
                currentSourceValues: currentSourceValues(),
                currentCustomerHeader: customerHeaderValues(identity.customer))
            try Task.checkCancellation()
            return try publishDocument(staged: staged, fileName: prepared.fileName)
        } catch {
            discardStagedDocument(staged)
            throw error
        }
    }

    /// Compare against the values captured before rendering; never recapture
    /// them as a fresh baseline. Bytes that describe a record as it used to be
    /// must not be published as if they were current.
    ///
    /// This compares the record graph it was handed. A row inserted during the
    /// await that is absent from both the retained arrays and this recompute
    /// cannot be seen here, so callers that need insertion coverage must also
    /// re-validate a whole-source snapshot fetched from the model context in
    /// their `authorize` closure — as the billing mail paths do.
    @MainActor
    private static func requireUnchanged(
        _ prepared: PreparedCustomerDocument,
        customerID: UUID?,
        documentID: UUID?,
        currentSourceValues: [String],
        currentCustomerHeader: [String]
    ) throws {
        guard let customerID, customerID == prepared.customerID,
              let documentID, documentID == prepared.documentID,
              currentCustomerHeader == prepared.customerHeader,
              currentSourceValues == prepared.sourceValues else {
            throw CustomerDocumentExportError.sourceChangedDuringRender
        }
    }

    /// The exact fields `startPage` draws, compared field by field rather than
    /// as the joined block, so one field cannot be emptied into another.
    nonisolated static func customerHeaderValues(_ customer: Customer?) -> [String] {
        guard let customer else { return [] }
        return [customer.name, customer.address ?? "", customer.phone ?? "", customer.email ?? ""]
    }

    @MainActor
    static func exportFieldFormResponse(
        _ response: FieldFormResponse,
        serviceCall: ServiceCall,
        template: FieldFormTemplate?
    ) throws -> URL {
        guard response.serviceCallID == serviceCall.id else {
            throw CustomerDocumentExportError.fieldFormNeedsReview("Open this form from its original job before creating a completion PDF.")
        }
        if let issue = response.completionReviewIssue(resolving: template) {
            throw CustomerDocumentExportError.fieldFormNeedsReview(issue)
        }
        let answerRows = response.answerRows(resolving: template)
        let fileName = makeFileName(
            prefix: "GunnAire-Field-Form",
            customerName: serviceCall.customer.name,
            descriptor: "\(response.templateTitle)-\(shortID(response.id))"
        )
        let sections = [
            DocumentSection(
                title: "Completion",
                rows: [
                    row("Form", response.templateTitle),
                    row("Job ID", shortID(serviceCall.id)),
                    row("Work Type", serviceCall.type.displayName),
                    row("Scheduled", formattedDateTime(serviceCall.scheduledDate)),
                    row("Service Address", serviceCall.siteAddress ?? serviceCall.customer.address),
                    row("Completed", formattedDateTime(response.completedAt)),
                    row("Completed By", response.completedByEmail)
                ]
            ),
            DocumentSection(
                title: "Responses",
                rows: answerRows.map { answer in
                    row(answer.required ? "\(answer.label) (Required)" : answer.label, answer.displayAnswer)
                }
            )
        ]
        return try renderPDF(
            title: "Completed Field Form",
            customer: serviceCall.customer,
            sections: sections,
            fileName: fileName
        )
    }

    @MainActor
    static func preparedEstimate(
        _ estimate: Estimate,
        serviceCall: ServiceCall?,
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = [],
        renderedAt: Date? = nil,
        deterministicFileName: String? = nil
    ) throws -> PreparedCustomerDocument {
        if let blockedMessage = estimate.customerApprovalBlockedMessage {
            throw CustomerDocumentExportError.authoritativeTaxRequired(blockedMessage)
        }
        let fileName = deterministicFileName
            ?? uniqueExportFileName(makeFileName(prefix: "GunnAire-Estimate",
                customerName: estimate.customer.name))
        let sections = estimateSections(
            estimate: estimate,
            serviceCall: serviceCall,
            attachments: attachments,
            equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls
        )
        let title = estimate.isProposalOption ? "\(estimate.proposalOptionDisplayName) Estimate" : "Estimate"
        return PreparedCustomerDocument(
            plan: renderPlan(
                title: title,
                customer: estimate.customer,
                sections: sections,
                imageAttachments: billingPhotoAttachments(
                    for: attachments,
                    serviceCall: serviceCall,
                    invoiceID: nil,
                    estimateID: estimate.id
                ),
                approvalSignatureImageBase64: estimate.customerApprovalSignatureImageBase64,
                generatedAt: renderedAt ?? Date()
            ),
            fileName: fileName,
            sourceValues: estimateSourceValues(estimate, serviceCall: serviceCall, attachments: attachments,
                equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls),
            customerHeader: customerHeaderValues(estimate.customer),
            customerID: estimate.customer.id,
            documentID: estimate.id
        )
    }

    /// The automatic archive snapshots only fields that appear in its PDF.
    /// Manual email preparation retains its broader closeout/source checks.
    nonisolated static func preparedEstimateForArchive(
        _ estimate: Estimate,
        serviceCall: ServiceCall?,
        attachments: [ServiceDocumentAttachment],
        equipmentProfiles: [CustomerEquipment],
        serviceCalls: [ServiceCall],
        renderedAt: Date,
        fileName: String
    ) throws -> PreparedCustomerDocument {
        if let blockedMessage = estimate.customerApprovalBlockedMessage {
            throw CustomerDocumentExportError.authoritativeTaxRequired(blockedMessage)
        }
        let sections = estimateSections(estimate: estimate, serviceCall: serviceCall,
            attachments: attachments, equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls)
        let title = estimate.isProposalOption ? "\(estimate.proposalOptionDisplayName) Estimate" : "Estimate"
        return PreparedCustomerDocument(
            plan: renderPlan(title: title, customer: estimate.customer, sections: sections,
                imageAttachments: billingPhotoAttachments(for: attachments,
                    serviceCall: serviceCall, invoiceID: nil, estimateID: estimate.id),
                approvalSignatureImageBase64: estimate.customerApprovalSignatureImageBase64,
                generatedAt: renderedAt),
            fileName: fileName, sourceValues: [],
            customerHeader: customerHeaderValues(estimate.customer),
            customerID: estimate.customer.id, documentID: estimate.id)
    }

    @MainActor
    private static func estimateSourceValues(
        _ estimate: Estimate,
        serviceCall: ServiceCall?,
        attachments: [ServiceDocumentAttachment],
        equipmentProfiles: [CustomerEquipment],
        serviceCalls: [ServiceCall]
    ) -> [String] {
        mailSourceValues(estimate: estimate, invoice: nil, serviceCall: serviceCall, payments: [],
            attachments: attachments, equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls)
    }

    @MainActor
    static func exportEstimate(
        _ estimate: Estimate,
        serviceCall: ServiceCall?,
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = []
    ) throws -> URL {
        let prepared = try preparedEstimate(estimate, serviceCall: serviceCall, attachments: attachments,
            equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls)
        return try writeDocument(renderDocumentData(prepared.plan), fileName: prepared.fileName)
    }

    /// Off-main-actor sibling of `exportEstimate`; see `exportInvoiceOffMainActor`.
    @MainActor
    static func exportEstimateOffMainActor(
        _ estimate: Estimate,
        serviceCall: ServiceCall?,
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = [],
        beforePublication: (@MainActor () async -> Void)? = nil,
        authorize: @MainActor () throws -> Void
    ) async throws -> URL {
        guard !estimate.isDeleted, let customer = estimate.customer else {
            throw CustomerDocumentExportError.sourceChangedDuringRender
        }
        let retained = retainedInputs(customer: customer, estimate: estimate, serviceCall: serviceCall,
            attachments: attachments, equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls)
        guard retained.allSatisfy({ $0.isCurrent() }) else {
            throw CustomerDocumentExportError.sourceChangedDuringRender
        }
        let prepared = try preparedEstimate(estimate, serviceCall: serviceCall, attachments: attachments,
            equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls)

        let staged = try await renderDetached(prepared)
        // Test-only seam: lets a caller act at the one moment that matters —
        // the document is rendered, nothing is published, the fences are next.
        // Production callers pass nothing, so there is no shared mutable state.
        if let beforePublication { await beforePublication() }
        return try publishOrDiscard(staged: staged, prepared: prepared, retained: retained, authorize: authorize,
            currentSourceValues: {
                estimateSourceValues(estimate, serviceCall: serviceCall, attachments: attachments,
                    equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls)
            }, currentIdentity: { (estimate.customer, estimate.id) })
    }

    @MainActor
    static func exportMaintenanceAgreement(
        _ contract: RecurringMaintenanceContract,
        equipmentProfiles: [CustomerEquipment] = []
    ) throws -> URL {
        let lifecycle = contract.lifecycle
        let coveredNames = equipmentProfiles
            .filter { contract.coveredEquipmentIDs.contains($0.id) }
            .map(\.displayName)
            .sorted()
        let fileName = makeFileName(
            prefix: "GunnAire-Maintenance-Agreement",
            customerName: contract.customer.name,
            descriptor: "Agreement-\(shortID(contract.id))"
        )

        var approvalRows = [
            row("Agreement Status", contract.lifecycleStatusDisplayName),
            row("Customer", contract.customer.name),
            row("Approval Date", (lifecycle?.approvedAt).map { formattedDateTime($0) }),
            row("Approved By", lifecycle?.approvedByName),
            row("Approval Method", contract.approvalMethod?.displayName),
            row("Approval Reference", lifecycle?.approvalReference),
            row("Recorded By", lifecycle?.approvalRecordedByEmail)
        ]
        if contract.isLegacyAgreement {
            approvalRows.append(row("Historical Record", "Agreement predates in-app approval tracking"))
        }

        let sections = [
            DocumentSection(
                title: "Agreement Summary",
                rows: [
                    row("Agreement ID", shortID(contract.id)),
                    row("Plan", contract.displayName),
                    row("Visit Cadence", contract.schedulePattern),
                    row("Next Visit", formattedDate(contract.nextDate)),
                    row("Term Ends", contract.termEndsOn.map { formattedDate($0) }),
                    row("Auto-renew", yesNo(contract.autoRenews)),
                    row("Renews Agreement", (lifecycle?.renewalOfContractID).map { shortID($0) }),
                    row("Pending Renewal", (lifecycle?.pendingRenewalContractID).map { shortID($0) }),
                    row("Renewed By Agreement", (lifecycle?.supersededByContractID).map { shortID($0) }),
                    row("Covered Equipment", coveredNames.isEmpty ? "Not specified" : coveredNames.joined(separator: ", "))
                ]
            ),
            DocumentSection(
                title: "Services & Pricing",
                rows: [
                    row("Agreement Price", contract.agreementPrice.map { currency($0) }),
                    row("Billing Interval", contract.billingInterval.displayName),
                    row(
                        "First Billing",
                        contract.billingInterval == .perVisit
                            ? "After each completed maintenance visit"
                            : contract.billingAnchorDate.map { formattedDate($0) }
                    ),
                    row("Member Visit Price", contract.pricePerVisit.map { currency($0) }),
                    row("Member Discount", contract.memberDiscountPercent.map { "\($0.formatted(.number.precision(.fractionLength(0...2))))%" }),
                    row("Included Visits Per Term", contract.includedVisitsPerTerm.map(String.init)),
                    row("Renewal Reminder", "\(contract.renewalReminderDays) days before term end"),
                    row("Terms", contract.termsSummary)
                ]
            ),
            DocumentSection(title: "Customer Approval", rows: approvalRows),
            DocumentSection(
                title: "Offer Audit",
                rows: [
                    row("Created", lifecycle.map { formattedDateTime($0.createdAt) }),
                    row("Created By", lifecycle?.createdByEmail),
                    row("Offered", (lifecycle?.offeredAt).map { formattedDateTime($0) }),
                    row("Offered By", lifecycle?.offeredByEmail),
                    row("Renewal Started", (lifecycle?.renewalStartedAt).map { formattedDateTime($0) }),
                    row("Renewal Started By", lifecycle?.renewalStartedByEmail),
                    row("Renewed", (lifecycle?.renewedAt).map { formattedDateTime($0) }),
                    row("Renewed By", lifecycle?.renewedByEmail),
                    row("Source Job", (lifecycle?.sourceServiceCallID).map { shortID($0) })
                ]
            )
        ]

        return try renderPDF(
            title: "Maintenance Agreement",
            customer: contract.customer,
            sections: sections,
            approvalSignatureImageBase64: contract.approvalSignatureImageBase64,
            fileName: fileName
        )
    }

    @MainActor
    static func preparedInvoice(
        _ invoice: Invoice,
        serviceCall: ServiceCall?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = [],
        renderedAt: Date? = nil,
        deterministicFileName: String? = nil
    ) throws -> PreparedCustomerDocument {
        // Authoritative tax must be settled before customer-facing invoice
        // bytes exist at all. This runs ahead of rendering on both the
        // synchronous and the off-main-actor path.
        if let blockedMessage = invoice.paymentCollectionBlockedMessage {
            throw CustomerDocumentExportError.authoritativeTaxRequired(blockedMessage)
        }
        let paid = isInvoicePaid(invoice, payments: payments)
        let workPrefix = invoice.workType.displayName.replacingOccurrences(of: " ", with: "-")
        let fileName = deterministicFileName
            ?? uniqueExportFileName(makeFileName(
                prefix: paid ? "GunnAire-Paid-\(workPrefix)-Invoice" : "GunnAire-\(workPrefix)-Invoice",
                customerName: invoice.customer.name))
        let sections = invoiceSections(
            invoice: invoice,
            serviceCall: serviceCall,
            payments: payments,
            attachments: attachments,
            equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls
        )
        return PreparedCustomerDocument(
            plan: renderPlan(
                title: paid ? "Paid \(invoice.workType.documentTitle)" : invoice.workType.documentTitle,
                customer: invoice.customer,
                sections: sections,
                imageAttachments: billingPhotoAttachments(
                    for: attachments,
                    serviceCall: serviceCall,
                    invoiceID: invoice.id,
                    estimateID: nil
                ),
                approvalSignatureImageBase64: invoice.customerSignatureImageBase64,
                generatedAt: renderedAt ?? Date()
            ),
            fileName: fileName,
            sourceValues: invoiceSourceValues(invoice, serviceCall: serviceCall, payments: payments,
                attachments: attachments, equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls),
            customerHeader: customerHeaderValues(invoice.customer),
            customerID: invoice.customer.id,
            documentID: invoice.id
        )
    }

    nonisolated static func preparedInvoiceForArchive(
        _ invoice: Invoice,
        serviceCall: ServiceCall?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment],
        equipmentProfiles: [CustomerEquipment],
        serviceCalls: [ServiceCall],
        renderedAt: Date,
        fileName: String
    ) throws -> PreparedCustomerDocument {
        if let blockedMessage = invoice.paymentCollectionBlockedMessage {
            throw CustomerDocumentExportError.authoritativeTaxRequired(blockedMessage)
        }
        let paid = isInvoicePaid(invoice, payments: payments)
        let sections = invoiceSections(invoice: invoice, serviceCall: serviceCall,
            payments: payments, attachments: attachments,
            equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls)
        return PreparedCustomerDocument(
            plan: renderPlan(title: paid ? "Paid \(invoice.workType.documentTitle)" : invoice.workType.documentTitle,
                customer: invoice.customer, sections: sections,
                imageAttachments: billingPhotoAttachments(for: attachments,
                    serviceCall: serviceCall, invoiceID: invoice.id, estimateID: nil),
                approvalSignatureImageBase64: invoice.customerSignatureImageBase64,
                generatedAt: renderedAt),
            fileName: fileName, sourceValues: [],
            customerHeader: customerHeaderValues(invoice.customer),
            customerID: invoice.customer.id, documentID: invoice.id)
    }

    @MainActor
    private static func invoiceSourceValues(
        _ invoice: Invoice,
        serviceCall: ServiceCall?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment],
        equipmentProfiles: [CustomerEquipment],
        serviceCalls: [ServiceCall]
    ) -> [String] {
        mailSourceValues(estimate: nil, invoice: invoice, serviceCall: serviceCall, payments: payments,
            attachments: attachments, equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls)
    }

    @MainActor
    static func exportInvoice(
        _ invoice: Invoice,
        serviceCall: ServiceCall?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = []
    ) throws -> URL {
        let prepared = try preparedInvoice(invoice, serviceCall: serviceCall, payments: payments,
            attachments: attachments, equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls)
        return try writeDocument(renderDocumentData(prepared.plan), fileName: prepared.fileName)
    }

    /// The same projection and the same fences as `exportInvoice`, but the
    /// CoreText layout, photo decoding, rasterization and the write of the
    /// rendered bytes all run off the main actor. What remains on the main
    /// actor is the projection, the fences, and a rename to publish. The
    /// document reaches its customer-facing path only once cancellation,
    /// authorization and the original source have all been re-checked.
    @MainActor
    static func exportInvoiceOffMainActor(
        _ invoice: Invoice,
        serviceCall: ServiceCall?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = [],
        beforePublication: (@MainActor () async -> Void)? = nil,
        authorize: @MainActor () throws -> Void
    ) async throws -> URL {
        guard !invoice.isDeleted, let customer = invoice.customer else {
            throw CustomerDocumentExportError.sourceChangedDuringRender
        }
        let retained = retainedInputs(customer: customer, invoice: invoice, serviceCall: serviceCall,
            payments: payments, attachments: attachments, equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls)
        guard retained.allSatisfy({ $0.isCurrent() }) else {
            throw CustomerDocumentExportError.sourceChangedDuringRender
        }
        let prepared = try preparedInvoice(invoice, serviceCall: serviceCall, payments: payments,
            attachments: attachments, equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls)

        let staged = try await renderDetached(prepared)
        // Test-only seam: lets a caller act at the one moment that matters —
        // the document is rendered, nothing is published, the fences are next.
        // Production callers pass nothing, so there is no shared mutable state.
        if let beforePublication { await beforePublication() }
        return try publishOrDiscard(staged: staged, prepared: prepared, retained: retained, authorize: authorize,
            currentSourceValues: {
                invoiceSourceValues(invoice, serviceCall: serviceCall, payments: payments,
                    attachments: attachments, equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls)
            }, currentIdentity: { (invoice.customer, invoice.id) })
    }

    @MainActor
    static func exportPaidInvoice(
        _ invoice: Invoice,
        serviceCall: ServiceCall?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = []
    ) throws -> URL {
        try exportInvoice(
            invoice,
            serviceCall: serviceCall,
            payments: payments,
            attachments: attachments,
            equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls
        )
    }

    @MainActor
    static func accountStatementSnapshot(
        for customer: Customer,
        invoices: [Invoice],
        payments: [Payment],
        asOf: Date? = nil,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> CustomerAccountStatementSnapshot {
        CustomerAccountStatementPolicy.snapshot(customer: customer, invoices: invoices,
            payments: payments, asOf: asOf, calendar: calendar, now: now)
    }

    @MainActor
    static func exportAccountStatement(
        customer: Customer,
        invoices: [Invoice],
        payments: [Payment],
        asOf: Date? = nil,
        calendar: Calendar = .current,
        now: Date = Date()
    ) throws -> URL {
        let snapshot = accountStatementSnapshot(
            for: customer,
            invoices: invoices,
            payments: payments,
            asOf: asOf,
            calendar: calendar,
            now: now
        )
        return try exportAccountStatement(customer: customer, snapshot: snapshot)
    }

    @MainActor
    static func exportAccountStatement(
        customer: Customer,
        snapshot: CustomerAccountStatementSnapshot
    ) throws -> URL {
        guard snapshot.customerID == customer.id else {
            throw CustomerDocumentExportError.statementNeedsReview("This statement belongs to a different customer.")
        }
        if let message = snapshot.exportBlockingMessage {
            throw CustomerDocumentExportError.statementNeedsReview(message)
        }
        func statementDate(_ date: Date, includesTime: Bool = false) -> String {
            let formatter = DateFormatter()
            formatter.calendar = snapshot.calendar
            formatter.timeZone = snapshot.calendar.timeZone
            formatter.dateStyle = .medium
            formatter.timeStyle = includesTime ? .short : .none
            return formatter.string(from: date)
        }
        var summaryRows = [
            row("Statement Date", statementDate(snapshot.asOf)),
            row("Activity Through", statementDate(snapshot.asOf, includesTime: true)),
            row("Time Zone", snapshot.timeZoneIdentifier),
            row("Open Invoices", String(snapshot.openInvoiceCount)),
            row("Current", currency(snapshot.balance(in: .current))),
            row("1–30 Days", currency(snapshot.balance(in: .days1To30))),
            row("31–60 Days", currency(snapshot.balance(in: .days31To60))),
            row("61–90 Days", currency(snapshot.balance(in: .days61To90))),
            row("91+ Days", currency(snapshot.balance(in: .days91Plus))),
            row("Total Balance Due", currency(snapshot.totalBalance))
        ]
        if snapshot.entries.isEmpty {
            summaryRows.append(row("Account Status", "No open invoice balance as of this statement date."))
        } else {
            summaryRows.append(row(
                "Balance Source",
                snapshot.balanceSourceSummary
            ))
        }
        summaryRows.append(row("Scope",
            "Open invoices recorded in GunnAire. Unapplied customer credits and transactions not imported from accounting are not included."))

        var sections = [DocumentSection(title: "Account Summary", rows: summaryRows)]
        sections.append(contentsOf: snapshot.entries.map { entry in
            let activityRows = entry.paymentActivity.map { payment in
                row(
                    payment.isSettlementPending
                        ? (payment.isRefund ? "Bank Refund Pending" : "Bank Payment Pending")
                        : (payment.isRefund ? "Refund" : "Payment"),
                    "\(statementDate(payment.date)) - \(currency(payment.amount)) via \(payment.method)"
                )
            }
            return DocumentSection(
                title: "Invoice \(entry.reference)",
                rows: [
                    row("Issued", statementDate(entry.issuedAt)),
                    row("Due", statementDate(entry.dueAt)),
                    row("Status", entry.dueStatus),
                    row("Aging", entry.agingBucket.displayName),
                    row("Work Type", entry.workType.displayName),
                    row("Service Address", entry.serviceAddress),
                    row("Invoice Total", currency(entry.invoiceTotal)),
                    row("App-recorded Payments", currency(entry.netRecordedPayments)),
                    row("Balance Due", currency(entry.balanceDue)),
                    row("Accounting Last Refreshed", entry.quickBooksBalanceUpdatedAt.map { statementDate($0, includesTime: true) }),
                    row("Balance Source", entry.usesQuickBooksBalance ? "Saved QuickBooks-linked balance" : "Recorded invoice payments and refunds"),
                    row("Payment Activity", entry.paymentActivity.isEmpty ? "No payment activity recorded." : nil)
                ] + activityRows,
                keepsTogether: true
            )
        })

        let fileName = makeFileName(
            prefix: "GunnAire-Account-Statement",
            customerName: customer.name,
            descriptor: "\(formattedStatementFileDate(snapshot.asOf))-\(String(UUID().uuidString.prefix(8)).uppercased())"
        )
        return try renderPDF(
            title: "Account Statement",
            customer: customer,
            sections: sections,
            fileName: fileName
        )
    }

    private static func onsiteReportSections(
        serviceCall: ServiceCall,
        estimate: Estimate?,
        invoice: Invoice?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment],
        equipmentProfiles: [CustomerEquipment],
        serviceCalls: [ServiceCall],
        fieldFormTemplates: [FieldFormTemplate],
        fieldFormResponses: [FieldFormResponse],
        timeEntries: [TimeEntry],
        materialReadiness: JobMaterialCloseoutSummary,
        serviceCallActivities: [ServiceCallActivity],
        requireWorkPerformedLog: Bool,
        includeFinancials: Bool = true
    ) -> [DocumentSection] {
        var sections: [DocumentSection] = [
            DocumentSection(
                title: "Job",
                rows: onsiteReportJobRows(for: serviceCall).map { row($0.label, $0.value) }
            ),
            linkedRecordSection(serviceCall: serviceCall, estimate: estimate, invoice: invoice, payments: payments, includeFinancials: includeFinancials),
            serviceReportReadinessSection(for: serviceCall),
            closeoutReadinessSection(
                for: serviceCall,
                invoice: invoice,
                payments: payments,
                attachments: attachments,
                fieldFormTemplates: fieldFormTemplates,
                fieldFormResponses: fieldFormResponses,
                timeEntries: timeEntries,
                materialReadiness: materialReadiness,
                serviceCallActivities: serviceCallActivities,
                requireWorkPerformedLog: requireWorkPerformedLog
            ),
            DocumentSection(
                title: "Equipment",
                rows: [
                    row("Type", serviceCall.equipmentType?.displayName),
                    row("Name", serviceCall.equipmentName),
                    row("Manufacturer", serviceCall.equipmentManufacturer),
                    row("Model", serviceCall.equipmentModel),
                    row("Serial", serviceCall.equipmentSerialNumber),
                    row("Location", serviceCall.equipmentLocation),
                    row("Install Date", serviceCall.equipmentInstallDate.map { formattedDate($0) }),
                    row("Warranty Expiration", serviceCall.equipmentWarrantyExpiration.map { formattedDate($0) }),
                    row("Filter Size", serviceCall.filterSize),
                    row("Filter Condition", serviceCall.filterCondition),
                    row("Equipment Notes", serviceCall.equipmentNotes)
                ]
            ),
            DocumentSection(
                title: "Service Notes",
                rows: [
                    row("Findings", serviceCall.findingsSummary),
                    row("Recommended Work", serviceCall.recommendedWorkSummary),
                    row("Notes", serviceCall.notes)
                ]
            ),
            checklistSection(for: serviceCall, attachments: attachments)
        ]

        if let equipmentHistorySection = equipmentHistorySection(
            serviceCall: serviceCall,
            equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls
        ) {
            sections.insert(equipmentHistorySection, at: 4)
        }

        sections.append(contentsOf: technicalReportSections(for: serviceCall))
        sections.append(contentsOf: fieldFormSections(
            for: serviceCall,
            responses: fieldFormResponses,
            templates: fieldFormTemplates
        ))
        sections.append(contentsOf: photoEvidenceSections(
            for: attachments,
            serviceCall: serviceCall,
            estimate: estimate,
            invoice: invoice,
            equipmentProfiles: equipmentProfiles
        ))
        sections.append(contentsOf: attachmentSections(
            for: attachments,
            serviceCall: serviceCall,
            estimate: estimate,
            invoice: invoice,
            equipmentProfiles: equipmentProfiles
        ))

        if let estimate {
            sections.append(DocumentSection(
                title: "Estimate",
                rows: estimateDetailRows(for: estimate)
                    .filter { $0.label != "Created" && $0.label != "QuickBooks ID" }
                    .map { detailRow in
                        row(detailRow.label == "Total" ? "Amount" : detailRow.label, detailRow.value)
                    }
            ))
        }

        if let invoice {
            sections.append(contentsOf: invoiceSections(invoice: invoice, serviceCall: nil, payments: payments, includeCustomerHeader: false))
        }

        return sections
    }

    private static func fieldFormSections(
        for serviceCall: ServiceCall,
        responses: [FieldFormResponse],
        templates: [FieldFormTemplate]
    ) -> [DocumentSection] {
        responses
            .filter { $0.serviceCallID == serviceCall.id }
            .sorted { $0.completedAt < $1.completedAt }
            .map { response in
                let original = templates.first { $0.id == response.templateID }
                let needsReview = response.completionReviewIssue(resolving: original) != nil
                var rows = [
                    row(needsReview ? "Recorded" : "Completed", formattedDateTime(response.completedAt)),
                    row(needsReview ? "Recorded By" : "Completed By", response.completedByEmail)
                ]
                if needsReview {
                    rows.append(row("Status", "Needs review. Original record retained; completion is not verified."))
                }
                rows.append(contentsOf: response.answerRows(resolving: original).map { answer in
                    row(answer.required ? "\(answer.label) (Required)" : answer.label, answer.displayAnswer)
                })
                return DocumentSection(title: "Field Form — \(response.templateTitle)", rows: rows)
            }
    }

    nonisolated static func equipmentHistoryRows(
        serviceCall: ServiceCall,
        equipmentProfiles: [CustomerEquipment],
        serviceCalls: [ServiceCall],
        includeCurrentJob: Bool = true
    ) -> [(label: String, value: String)] {
        guard let equipment = matchingEquipmentProfile(
            for: serviceCall,
            equipmentProfiles: equipmentProfiles
        ) else { return [] }
        let relatedCalls = serviceCalls.filter {
            $0.customer.id == serviceCall.customer.id &&
                (includeCurrentJob || $0.id != serviceCall.id)
        }
        var rows: [(label: String, value: String)] = [
            ("Equipment Profile", equipment.displayName)
        ]
        if let lifecycleSummary = equipment.lifecycleSnapshot(now: serviceCall.scheduledDate).summary {
            rows.append(("Equipment Lifecycle", lifecycleSummary))
        }
        if let history = equipment.serviceHistorySummary(in: relatedCalls, now: serviceCall.scheduledDate) {
            rows.append(("Service History", history))
        }
        if let latestContext = equipment.latestServiceContextSummary(
            in: relatedCalls.filter { $0.id != serviceCall.id },
            now: serviceCall.scheduledDate
        ) {
            rows.append(("Previous Service Context", latestContext))
        }
        if let trends = equipment.recentTechnicalTrendSummary(in: relatedCalls, now: serviceCall.scheduledDate) {
            rows.append(("Reading Trends", trends))
        } else if !includeCurrentJob,
                  let latestReadings = equipment.latestTechnicalReadingsSummary(
                    in: relatedCalls,
                    now: serviceCall.scheduledDate
                  ) {
            rows.append(("Reading Trends", latestReadings))
        }
        return rows.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func equipmentHistorySection(
        serviceCall: ServiceCall,
        equipmentProfiles: [CustomerEquipment],
        serviceCalls: [ServiceCall]
    ) -> DocumentSection? {
        let rows = equipmentHistoryRows(
            serviceCall: serviceCall,
            equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls
        )
        guard !rows.isEmpty else { return nil }
        return DocumentSection(
            title: "Equipment History",
            rows: rows.map { row($0.label, $0.value) }
        )
    }

    nonisolated private static func matchingEquipmentProfile(
        for serviceCall: ServiceCall,
        equipmentProfiles: [CustomerEquipment]
    ) -> CustomerEquipment? {
        if let equipmentID = serviceCall.customerEquipmentID,
           let linked = equipmentProfiles.first(where: { $0.id == equipmentID }) {
            return linked
        }
        return equipmentProfiles.first {
            $0.customer?.id == serviceCall.customer.id && $0.matches(serviceCall)
        }
    }

    static func onsiteReportJobRows(for serviceCall: ServiceCall) -> [(label: String, value: String)] {
        [
            ("Customer", serviceCall.customer.name),
            ("Customer Address", serviceCall.customer.address ?? ""),
            ("Customer Phone", serviceCall.customer.phone ?? ""),
            ("Customer Email", serviceCall.customer.email ?? ""),
            ("Scheduled", formattedDateTime(serviceCall.scheduledDate)),
            ("Job Type", serviceCall.type.displayName),
            ("Status", serviceCall.status.rawValue.capitalized),
            ("Technician", serviceCall.assignedTechnician?.name ?? ""),
            ("Site Address", serviceCall.siteAddress ?? serviceCall.customer.address ?? "")
        ].filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    static func linkedRecordRows(
        serviceCall: ServiceCall,
        estimate: Estimate?,
        invoice: Invoice?,
        payments: [Payment] = [],
        includeFinancials: Bool = true
    ) -> [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = [
            ("Job ID", shortID(serviceCall.id))
        ]
        if let estimate {
            rows.append(("Estimate ID", shortID(estimate.id)))
            rows.append(("Estimate Status", estimate.status.capitalized))
            if let approvedAt = estimate.customerApprovedAt {
                rows.append(("Customer Approval", "\(estimate.customerApprovedByName ?? estimate.customer.name) • \(formattedDateTime(approvedAt))"))
            }
            if includeFinancials {
                rows.append(("Estimate Amount", currency(estimate.amount)))
            }
            if includeFinancials, let quickBooksID = normalizedValue(estimate.quickBooksID) {
                rows.append(("QuickBooks Estimate ID", quickBooksID))
            }
        } else if serviceCall.linkedEstimateID != nil {
            rows.append(("Estimate ID", shortID(serviceCall.linkedEstimateID)))
        }
        if let invoice {
            let resolvedStatus = Invoice.resolvedStatus(for: invoice, payments: payments)
            rows.append(("Invoice ID", shortID(invoice.id)))
            rows.append(("Invoice Status", resolvedStatus.capitalized))
            if includeFinancials {
                let balance = Invoice.outstandingBalance(for: invoice, payments: payments)
                rows.append(("Invoice Total", currency(invoice.amount)))
                rows.append(("Invoice Balance Due", currency(balance)))
            }
            if includeFinancials, let quickBooksID = normalizedValue(invoice.quickBooksID) {
                rows.append(("QuickBooks Invoice ID", quickBooksID))
            }
        } else if serviceCall.linkedInvoiceID != nil {
            rows.append(("Invoice ID", shortID(serviceCall.linkedInvoiceID)))
        }
        return rows
    }

    static func onsiteReportAttachmentCaption(
        serviceCall: ServiceCall,
        estimate: Estimate?,
        invoice: Invoice?,
        includeFinancials: Bool = true
    ) -> String {
        let details = linkedRecordRows(serviceCall: serviceCall, estimate: estimate, invoice: invoice, includeFinancials: includeFinancials)
            .filter { $0.label != "Job ID" || !$0.value.isEmpty }
            .map { "\($0.label): \($0.value)" }
            .joined(separator: " - ")
        let base = "Generated onsite \(serviceCall.type.displayName.lowercased()) report"
        return details.isEmpty ? base : "\(base) - \(details)"
    }

    private static func linkedRecordSection(
        serviceCall: ServiceCall,
        estimate: Estimate?,
        invoice: Invoice?,
        payments: [Payment],
        includeFinancials: Bool = true
    ) -> DocumentSection {
        DocumentSection(
            title: "Linked Records",
            rows: linkedRecordRows(serviceCall: serviceCall, estimate: estimate, invoice: invoice, payments: payments, includeFinancials: includeFinancials).map { row($0.label, $0.value) }
        )
    }

    nonisolated static func serviceReportReadinessRows(for serviceCall: ServiceCall) -> [(label: String, value: String)] {
        let completionIssues = serviceCall.serviceReportMissingRequirementLabels
        let missing = serviceCall.serviceReportMissingRequiredItemLabels
        let validationIssues = serviceCall.serviceReportReadingValidationIssueLabels
        let safetyAlerts = serviceCall.serviceReportSafetyAlertLabels
        var rows: [(label: String, value: String)] = [
            ("Completion", completionIssues.isEmpty ? "Ready" : "Needs details"),
            ("Required Items", serviceCall.serviceReportReadinessSummary)
        ]
        if !safetyAlerts.isEmpty {
            rows.append(("Safety Alerts", safetyAlerts.joined(separator: ", ")))
        }
        if let nextAction = serviceCall.nextServiceReportActionLabel {
            rows.append(("Next Required Action", nextAction))
        }
        if let actionSummary = serviceCall.serviceReportActionSummary {
            rows.append(("Action Summary", actionSummary))
        }
        if !missing.isEmpty {
            rows.append(("Missing Required Items", missing.joined(separator: ", ")))
        }
        if !validationIssues.isEmpty {
            rows.append(("Reading Validation", validationIssues.joined(separator: ", ")))
        }
        return rows
    }

    private static func serviceReportReadinessSection(for serviceCall: ServiceCall) -> DocumentSection {
        DocumentSection(
            title: "Report Readiness",
            rows: serviceReportReadinessRows(for: serviceCall).map { row($0.label, $0.value) }
        )
    }

    static func closeoutReadinessRows(
        for serviceCall: ServiceCall,
        invoice: Invoice?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment],
        fieldFormTemplates: [FieldFormTemplate] = [],
        fieldFormResponses: [FieldFormResponse] = [],
        timeEntries: [TimeEntry] = [],
        materialReadiness: JobMaterialCloseoutSummary = .notApplicable,
        serviceCallActivities: [ServiceCallActivity] = [],
        requireWorkPerformedLog: Bool = false
    ) -> [(label: String, value: String)] {
        let readiness = serviceCall.closeoutReadiness(
            invoice: invoice,
            payments: payments,
            attachments: attachments,
            fieldFormTemplates: fieldFormTemplates,
            fieldFormResponses: fieldFormResponses,
            timeEntries: timeEntries,
            materialReadiness: materialReadiness,
            serviceCallActivities: serviceCallActivities,
            requireWorkPerformedLog: requireWorkPerformedLog
        )
        var rows: [(label: String, value: String)] = [
            ("Status", readiness.statusLabel),
            ("Progress", readiness.summary)
        ]
        if !readiness.missingItems.isEmpty {
            rows.append(("Missing Closeout Items", readiness.missingItems.joined(separator: ", ")))
        }
        return rows
    }

    private static func closeoutReadinessSection(
        for serviceCall: ServiceCall,
        invoice: Invoice?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment],
        fieldFormTemplates: [FieldFormTemplate],
        fieldFormResponses: [FieldFormResponse],
        timeEntries: [TimeEntry],
        materialReadiness: JobMaterialCloseoutSummary,
        serviceCallActivities: [ServiceCallActivity],
        requireWorkPerformedLog: Bool
    ) -> DocumentSection {
        DocumentSection(
            title: "Closeout Readiness",
            rows: closeoutReadinessRows(
                for: serviceCall,
                invoice: invoice,
                payments: payments,
                attachments: attachments,
                fieldFormTemplates: fieldFormTemplates,
                fieldFormResponses: fieldFormResponses,
                timeEntries: timeEntries,
                materialReadiness: materialReadiness,
                serviceCallActivities: serviceCallActivities,
                requireWorkPerformedLog: requireWorkPerformedLog
            ).map { row($0.label, $0.value) }
        )
    }

    private static func technicalReportSections(for serviceCall: ServiceCall) -> [DocumentSection] {
        var sections: [DocumentSection] = []
        sections.append(contentsOf: technicalReportSectionSummaries(for: serviceCall).map { summary in
            DocumentSection(
                title: summary.title,
                rows: summary.rows.map { row($0.label, $0.value) }
            )
        })

        let conditionRows = [
            row("Indoor Coil", serviceCall.indoorCoilCondition),
            row("Outdoor Coil", serviceCall.outdoorCoilCondition),
            row("Drain Line", serviceCall.drainLineCondition),
            row("Thermostat", serviceCall.thermostatOperation),
            row("Report Summary", serviceCall.serviceReportSummary)
        ]
        if conditionRows.contains(where: { !$0.value.isEmpty }) {
            sections.append(DocumentSection(title: "Maintenance Observations", rows: conditionRows))
        }
        let actionRows = serviceCall.groupedServiceActionDefinitions.flatMap { group in
            group.definitions.compactMap { definition -> DocumentRow? in
                let status = serviceCall.serviceActionStatus(for: definition.key)
                if status == .notChecked {
                    return definition.required ? row("\(definition.label) Requirement", "Missing Required Action") : nil
                }
                return row("\(group.title) - \(definition.label)", status.label)
            }
        }
        if !actionRows.isEmpty {
            sections.append(DocumentSection(title: "Equipment Service Actions", rows: actionRows))
        }
        let safetyRows = serviceCall.serviceReportSafetyAlertLabels.map { row("Alert", $0) }
        if !safetyRows.isEmpty {
            sections.append(DocumentSection(title: "Safety Alerts", rows: safetyRows))
        }
        return sections
    }

    static func technicalReportSectionSummaries(for serviceCall: ServiceCall) -> [(title: String, rows: [(label: String, value: String)])] {
        let requiredDefinitions = Set(serviceCall.requiredTechnicalReadingDefinitions)
        return serviceCall.groupedTechnicalReadingDefinitions.compactMap { group -> (title: String, rows: [(label: String, value: String)])? in
            let rows = group.definitions.flatMap { definition -> [(label: String, value: String)] in
                let value = serviceCall.technicalReading(for: definition.key).trimmingCharacters(in: .whitespacesAndNewlines)
                let isRequired = requiredDefinitions.contains(definition)
                if value.isEmpty {
                    return isRequired
                        ? [(definition.displayLabel, "Missing Required Reading")]
                        : []
                }
                var rows: [(label: String, value: String)] = [(definition.displayLabel, value)]
                if isRequired { rows.append(("\(definition.displayLabel) Requirement", "Required")) }
                if let issue = serviceCall.technicalReadingValidationIssue(for: definition) {
                    rows.append(("\(definition.displayLabel) Validation", issue))
                }
                return rows
            }
            guard !rows.isEmpty else { return nil }
            return ("Technical Readings - \(group.title)", rows)
        }
    }

    private static func attachmentSections(
        for attachments: [ServiceDocumentAttachment],
        serviceCall: ServiceCall?,
        estimate: Estimate?,
        invoice: Invoice?,
        equipmentProfiles: [CustomerEquipment] = []
    ) -> [DocumentSection] {
        let rows = attachmentManifestSummaries(
            for: attachments,
            serviceCall: serviceCall,
            estimate: estimate,
            invoice: invoice,
            equipmentProfiles: equipmentProfiles
        ).map { summary in
            row(summary.label, summary.detail)
        }
        guard !rows.isEmpty else { return [] }
        return [DocumentSection(title: "Attached Job Files", rows: rows)]
    }

    private static func photoEvidenceSections(
        for attachments: [ServiceDocumentAttachment],
        serviceCall: ServiceCall?,
        estimate: Estimate?,
        invoice: Invoice?,
        equipmentProfiles: [CustomerEquipment] = []
    ) -> [DocumentSection] {
        let rows = photoEvidenceSummaries(
            for: attachments,
            serviceCall: serviceCall,
            estimate: estimate,
            invoice: invoice,
            equipmentProfiles: equipmentProfiles
        ).map { summary in
            row(summary.label, summary.detail)
        }
        guard !rows.isEmpty else { return [] }
        return [DocumentSection(title: "Photo Evidence", rows: rows)]
    }

    static func photoEvidenceSummaries(
        for attachments: [ServiceDocumentAttachment],
        serviceCall: ServiceCall? = nil,
        estimate: Estimate? = nil,
        invoice: Invoice? = nil,
        equipmentProfiles: [CustomerEquipment] = []
    ) -> [(label: String, detail: String)] {
        photoEvidenceAttachments(for: attachments)
            .map { attachment in
                let details = [
                    attachment.caption,
                    attachment.displayName,
                    formattedDateTime(attachment.createdAt),
                    attachmentEquipmentTrace(attachment, serviceCall: serviceCall, equipmentProfiles: equipmentProfiles),
                    attachmentRecordTrace(attachment, serviceCall: serviceCall, estimate: estimate, invoice: invoice)
                ]
                    .compactMap { value -> String? in
                        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            return nil
                        }
                        return value
                    }
                    .joined(separator: " - ")
                return (attachment.kind.label, details)
            }
    }

    nonisolated static func photoEvidenceAttachments(for attachments: [ServiceDocumentAttachment]) -> [ServiceDocumentAttachment] {
        attachments
            .filter { $0.kind != .serviceReport && !$0.isUnsignedHoodReport }
            .filter { $0.kind != .customerProfilePhoto }
            .filter { $0.kind.isPhoto || $0.isImage }
            .sorted { lhs, rhs in
                if lhs.createdAt == rhs.createdAt {
                    return lhs.displayName == rhs.displayName
                        ? lhs.id.uuidString < rhs.id.uuidString
                        : lhs.displayName < rhs.displayName
                }
                return lhs.createdAt < rhs.createdAt
            }
    }

    nonisolated static func embeddedPhotoEvidenceAttachments(for attachments: [ServiceDocumentAttachment]) -> [ServiceDocumentAttachment] {
        photoEvidenceAttachments(for: attachments)
    }

    nonisolated static func billingPhotoAttachments(
        for attachments: [ServiceDocumentAttachment],
        serviceCall: ServiceCall?,
        invoiceID: UUID?,
        estimateID: UUID?
    ) -> [ServiceDocumentAttachment] {
        guard let serviceCall else { return [] }
        return photoEvidenceAttachments(for: reportEvidenceAttachments(for: attachments, serviceCall: serviceCall))
            .filter { attachment in
                billingTargetMatches(attachment: attachment, invoiceID: invoiceID, estimateID: estimateID)
            }
    }

    static func onsiteReportAttachments(
        for attachments: [ServiceDocumentAttachment],
        serviceCall: ServiceCall,
        estimate: Estimate?,
        invoice: Invoice?
    ) -> [ServiceDocumentAttachment] {
        let invoiceID = invoice?.id ?? serviceCall.linkedInvoiceID
        let estimateID = estimate?.id ?? serviceCall.linkedEstimateID
        return reportEvidenceAttachments(for: attachments, serviceCall: serviceCall).filter { attachment in
            if let attachmentInvoiceID = attachment.invoiceID {
                return invoiceID == attachmentInvoiceID
            }
            if let attachmentEstimateID = attachment.estimateID {
                if invoiceID != nil {
                    return estimateID == attachmentEstimateID
                }
                return estimateID == attachmentEstimateID
            }
            return true
        }
    }

    nonisolated static func reportEvidenceAttachments(
        for attachments: [ServiceDocumentAttachment],
        serviceCall: ServiceCall
    ) -> [ServiceDocumentAttachment] {
        attachments.filter { attachment in
            guard canIncludeInOnsiteReportEvidence(attachment) else {
                return false
            }
            if attachment.serviceCallID == serviceCall.id {
                return true
            }
            guard let equipmentID = serviceCall.customerEquipmentID,
                  attachment.customerEquipmentID == equipmentID,
                  attachment.serviceCallID == nil else {
                return false
            }
            return true
        }
    }

    nonisolated private static func canIncludeInOnsiteReportEvidence(_ attachment: ServiceDocumentAttachment) -> Bool {
        guard !attachment.isUnsignedHoodReport else { return false }
        switch attachment.kind {
        case .beforePhoto, .afterPhoto, .diagnosticPhoto, .equipmentDataPlatePhoto, .customerDocument, .other:
            return true
        case .warrantyEvidence, .serviceReport, .customerProfilePhoto, .maintenanceAgreement, .invoiceSupport, .estimateSupport, .receipt, .expenseReceipt, .fleetService:
            return false
        }
    }

    nonisolated private static func billingTargetMatches(
        attachment: ServiceDocumentAttachment,
        invoiceID: UUID?,
        estimateID: UUID?
    ) -> Bool {
        if let invoiceID {
            if let attachmentInvoiceID = attachment.invoiceID {
                return attachmentInvoiceID == invoiceID
            }
            return attachment.estimateID == nil
        }
        if let estimateID {
            if attachment.invoiceID != nil {
                return false
            }
            if let attachmentEstimateID = attachment.estimateID {
                return attachmentEstimateID == estimateID
            }
            return true
        }
        return attachment.invoiceID == nil && attachment.estimateID == nil
    }

    nonisolated static func photoAttachmentCaption(
        for attachment: ServiceDocumentAttachment,
        serviceCall: ServiceCall? = nil,
        equipmentProfiles: [CustomerEquipment] = []
    ) -> String {
        [
            attachment.kind.label,
            attachment.caption,
            attachment.displayName,
            attachmentEquipmentTrace(attachment, serviceCall: serviceCall, equipmentProfiles: equipmentProfiles),
            formattedDateTime(attachment.createdAt)
        ]
            .compactMap { value -> String? in
                guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return value
            }
            .joined(separator: " - ")
    }

    static func attachmentManifestSummaries(
        for attachments: [ServiceDocumentAttachment],
        serviceCall: ServiceCall? = nil,
        estimate: Estimate? = nil,
        invoice: Invoice? = nil,
        equipmentProfiles: [CustomerEquipment] = []
    ) -> [(label: String, detail: String)] {
        attachments
            .filter { $0.kind != .serviceReport && !$0.isUnsignedHoodReport }
            .sorted { lhs, rhs in
                if lhs.kind.label == rhs.kind.label {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.kind.label < rhs.kind.label
            }
            .map { attachment in
                let details = [
                    attachment.displayName,
                    attachment.caption,
                    attachment.fileSizeBytes > 0 ? formattedFileSize(attachment.fileSizeBytes) : nil,
                    attachmentEquipmentTrace(attachment, serviceCall: serviceCall, equipmentProfiles: equipmentProfiles),
                    attachmentRecordTrace(attachment, serviceCall: serviceCall, estimate: estimate, invoice: invoice),
                    attachmentQuickBooksTrace(attachment)
                ]
                    .compactMap { value -> String? in
                        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            return nil
                        }
                        return value
                    }
                    .joined(separator: " - ")
                return (attachment.kind.label, details)
            }
    }

    private static func attachmentRecordTrace(
        _ attachment: ServiceDocumentAttachment,
        serviceCall: ServiceCall?,
        estimate: Estimate?,
        invoice: Invoice?
    ) -> String? {
        var details: [String] = []
        let serviceCallID = attachment.serviceCallID ?? serviceCall?.id
        if let serviceCallID {
            details.append("Job ID: \(shortID(serviceCallID))")
        }
        let estimateID = attachment.estimateID ?? estimate?.id
        if let estimateID {
            details.append("Estimate ID: \(shortID(estimateID))")
        }
        let invoiceID = attachment.invoiceID ?? invoice?.id
        if let invoiceID {
            details.append("Invoice ID: \(shortID(invoiceID))")
        }
        return details.isEmpty ? nil : details.joined(separator: " | ")
    }

    nonisolated private static func attachmentEquipmentTrace(
        _ attachment: ServiceDocumentAttachment,
        serviceCall: ServiceCall?,
        equipmentProfiles: [CustomerEquipment]
    ) -> String? {
        if let equipmentID = attachment.customerEquipmentID,
           let equipment = equipmentProfiles.first(where: { $0.id == equipmentID }) {
            return "Equipment: \(equipment.displayName)"
        }
        guard let serviceCall,
              attachment.serviceCallID == nil || attachment.serviceCallID == serviceCall.id else {
            return nil
        }
        if let equipment = matchingEquipmentProfile(for: serviceCall, equipmentProfiles: equipmentProfiles) {
            return "Equipment: \(equipment.displayName)"
        }
        return normalizedValue(serviceCall.equipmentSummary).map { "Equipment: \($0)" }
    }

    private static func attachmentQuickBooksTrace(_ attachment: ServiceDocumentAttachment) -> String? {
        if let attachableID = normalizedValue(attachment.quickBooksAttachableID) {
            return "QuickBooks Attachment ID: \(attachableID)"
        }
        if let error = normalizedValue(attachment.quickBooksSyncError) {
            return "QuickBooks Attachment Error: \(error)"
        }
        return nil
    }

    nonisolated private static func estimateSections(
        estimate: Estimate,
        serviceCall: ServiceCall?,
        attachments: [ServiceDocumentAttachment] = [],
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = []
    ) -> [DocumentSection] {
        var sections: [DocumentSection] = []
        if let serviceCall {
            sections.append(DocumentSection(
                title: "Job",
                rows: billingJobContextRows(
                    for: serviceCall,
                    equipmentProfiles: equipmentProfiles,
                    serviceCalls: serviceCalls
                )
            ))
            sections.append(contentsOf: billingDocumentationSections(for: serviceCall))
        }

        let documentationStatus = serviceCall?.estimateDocumentationStatus(estimate: estimate, attachments: attachments)
        sections.append(DocumentSection(
            title: "Estimate Detail",
            rows: estimateDetailRows(for: estimate, documentationStatus: documentationStatus).map { row($0.label, $0.value) }
        ))
        return sections
    }

    nonisolated static func estimateDetailRows(
        for estimate: Estimate,
        documentationStatus: EstimateDocumentationStatus? = nil
    ) -> [(label: String, value: String)] {
        var rows = [
            ("Created", formattedDateTime(estimate.createdAt)),
            ("Status", estimate.status.capitalized),
            ("Service Address", estimate.siteAddress ?? ""),
            ("QuickBooks ID", estimate.quickBooksID ?? ""),
            ("Items", estimate.lineItemSummary),
            ("Notes", estimate.notes ?? ""),
            ("Total", currency(estimate.amount))
        ]
        if let totalIndex = rows.firstIndex(where: { $0.0 == "Total" }) {
            var financialRows: [(String, String)] = []
            if estimate.documentDiscount != nil {
                financialRows.append(("Gross Subtotal", currency(estimate.grossSubtotalAmount)))
                financialRows.append(("Discount", "−\(currency(estimate.documentDiscountAmount))"))
                financialRows.append(("Net Subtotal", currency(estimate.subtotalAmount)))
            } else if estimate.hasTaxableLines {
                financialRows.append(("Subtotal", currency(estimate.subtotalAmount)))
            }
            if estimate.hasTaxableLines {
                financialRows.append(("Sales Tax", currency(estimate.salesTaxAmount)))
                financialRows.append(("Tax Status", estimate.taxCalculationStatus.displayName))
            }
            rows.insert(contentsOf: financialRows, at: totalIndex)
        }
        if let itemsIndex = rows.firstIndex(where: { $0.0 == "Items" }) {
            var adjustmentRows: [(String, String)] = []
            if let adjustments = BillingPriceAdjustmentAudit.customerDocumentSummary(
                snapshotJSON: estimate.catalogSnapshotJSON
            ) {
                adjustmentRows.append(("Line Price Adjustments", adjustments))
            }
            if let documentDiscount = BillingDocumentDiscountAudit.customerDocumentSummary(
                snapshotJSON: estimate.catalogSnapshotJSON
            ) {
                adjustmentRows.append(("Document Discount", documentDiscount))
            }
            rows.insert(contentsOf: adjustmentRows, at: itemsIndex + 1)
        }
        if estimate.isProposalOption {
            rows.insert(
                ("Proposal Option", estimate.proposalOptionDisplayDetail),
                at: 2
            )
        }
        if let approvedAt = estimate.customerApprovedAt {
            rows.insert(
                ("Customer Approval", "\(estimate.customerApprovedByName ?? estimate.customer.name) • \(formattedDateTime(approvedAt))"),
                at: 2
            )
            if let method = estimate.customerApprovalMethod {
                rows.insert(("Approval Method", method.displayName), at: 3)
            }
            if let reference = normalizedValue(estimate.customerApprovalReference) {
                rows.insert(("Authorization Reference", reference), at: 4)
            }
            if let recorder = normalizedValue(estimate.customerApprovalRecordedByEmail) {
                rows.insert(("Recorded By", recorder), at: 5)
            }
        }
        if let documentationStatus {
            rows.append(("Documentation Status", documentationStatus.statusLabel))
            rows.append(("Documentation Summary", documentationStatus.summary))
            rows.append(("Documentation Action", documentationStatus.actionSummary))
        }
        return rows
    }

    nonisolated private static func invoiceSections(
        invoice: Invoice,
        serviceCall: ServiceCall?,
        payments: [Payment],
        attachments: [ServiceDocumentAttachment] = [],
        includeCustomerHeader: Bool = true,
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = []
    ) -> [DocumentSection] {
        var sections: [DocumentSection] = []
        if includeCustomerHeader, let serviceCall {
            sections.append(DocumentSection(
                title: "Job",
                rows: billingJobContextRows(
                    for: serviceCall,
                    equipmentProfiles: equipmentProfiles,
                    serviceCalls: serviceCalls
                )
            ))
            sections.append(contentsOf: billingDocumentationSections(for: serviceCall))
        }

        let documentationStatus = serviceCall?.invoiceDocumentationStatus(invoice: invoice, attachments: attachments)
        sections.append(DocumentSection(
            title: "Invoice Detail",
            rows: invoiceDetailRows(for: invoice, payments: payments, documentationStatus: documentationStatus).map { row($0.label, $0.value) }
        ))

        if !payments.isEmpty {
            sections.append(DocumentSection(
                title: "Payment History",
                rows: invoicePaymentHistoryRows(for: payments).map { paymentRow in
                    row(paymentRow.label, paymentRow.value)
                }
            ))
        }

        if invoice.customerSignatureName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false || invoice.customerSignedAt != nil {
            sections.append(DocumentSection(
                title: "Customer Approval",
                rows: [
                    row("Signed By", invoice.customerSignatureName),
                    row("Signed At", invoice.customerSignedAt.map { formattedDateTime($0) })
                ]
            ))
        }

        return sections
    }

    nonisolated static func invoiceDetailRows(
        for invoice: Invoice,
        payments: [Payment],
        documentationStatus: InvoiceDocumentationStatus? = nil
    ) -> [(label: String, value: String)] {
        let paidTotal = payments.reduce(0) { partial, payment in
            partial + (payment.isRefund ? -payment.amount : payment.amount)
        }
        let balance = Invoice.outstandingBalance(for: invoice, payments: payments)
        let status = Invoice.resolvedStatus(for: invoice, payments: payments)
        var rows = [
            ("Created", formattedDateTime(invoice.createdAt)),
            ("Payment Terms", invoice.paymentTermsDisplayName),
            ("Due Date", formattedDate(invoice.effectiveDueDate())),
            ("Work Type", invoice.workType.displayName),
            ("Status", status.capitalized),
            ("QuickBooks ID", invoice.quickBooksID ?? ""),
            ("Items", invoice.lineItemSummary),
            ("Completion Notes", invoice.completionNotes ?? ""),
            ("Invoice Total", currency(invoice.amount)),
            ("Payments", currency(paidTotal)),
            ("Balance Due", currency(balance))
        ]
        if let totalIndex = rows.firstIndex(where: { $0.0 == "Invoice Total" }) {
            var financialRows: [(String, String)] = []
            if invoice.documentDiscount != nil {
                financialRows.append(("Gross Subtotal", currency(invoice.grossSubtotalAmount)))
                financialRows.append(("Discount", "−\(currency(invoice.documentDiscountAmount))"))
                financialRows.append(("Net Subtotal", currency(invoice.subtotalAmount)))
            } else if invoice.hasTaxableLines {
                financialRows.append(("Subtotal", currency(invoice.subtotalAmount)))
            }
            if invoice.hasTaxableLines {
                financialRows.append(("Sales Tax", currency(invoice.salesTaxAmount)))
                financialRows.append(("Tax Status", invoice.taxCalculationStatus.displayName))
            }
            rows.insert(contentsOf: financialRows, at: totalIndex)
        }
        if let itemsIndex = rows.firstIndex(where: { $0.0 == "Items" }) {
            var adjustmentRows: [(String, String)] = []
            if let adjustments = BillingPriceAdjustmentAudit.customerDocumentSummary(
                snapshotJSON: invoice.catalogSnapshotJSON
            ) {
                adjustmentRows.append(("Line Price Adjustments", adjustments))
            }
            if let documentDiscount = BillingDocumentDiscountAudit.customerDocumentSummary(
                snapshotJSON: invoice.catalogSnapshotJSON
            ) {
                adjustmentRows.append(("Document Discount", documentDiscount))
            }
            rows.insert(contentsOf: adjustmentRows, at: itemsIndex + 1)
        }
        if let siteAddress = normalizedValue(invoice.siteAddress) {
            rows.insert(("Service Address", siteAddress), at: 2)
        }
        if let projectTitle = invoice.projectBillingDisplayTitle {
            rows.insert(("Billing Stage", projectTitle), at: 2)
        }
        if let milestoneTitle = normalizedValue(invoice.projectMilestoneTitle) {
            rows.insert(("Project Milestone", milestoneTitle), at: 3)
        }
        if let percent = invoice.projectBillingPercent {
            rows.insert(("Contract Progress Billed", "\(percent.formatted(.number.precision(.fractionLength(0...2))))%"), at: 4)
        }
        if let contractAmount = invoice.projectContractAmount {
            rows.insert(("Approved Contract", currency(contractAmount)), at: 5)
        }
        if let documentationStatus {
            rows.append(("Documentation Status", documentationStatus.statusLabel))
            rows.append(("Documentation Summary", documentationStatus.summary))
            rows.append(("Documentation Action", documentationStatus.actionSummary))
        }
        return rows
    }

    static func billingJobContextSummaries(for serviceCall: ServiceCall) -> [(label: String, value: String)] {
        billingJobContextSummaries(for: serviceCall, equipmentProfiles: [], serviceCalls: [])
    }

    static func billingJobContextSummaries(
        for serviceCall: ServiceCall,
        equipmentProfiles: [CustomerEquipment],
        serviceCalls: [ServiceCall]
    ) -> [(label: String, value: String)] {
        billingJobContextRows(
            for: serviceCall,
            equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls
        )
        .map { ($0.label, $0.value) }
    }

    nonisolated static func invoicePaymentHistoryRows(for payments: [Payment]) -> [(label: String, value: String)] {
        payments
            .sorted { $0.date < $1.date }
            .map { payment in
                let amount = payment.isRefund ? "-\(currency(abs(payment.amount)))" : currency(payment.amount)
                let kind = payment.isRefund ? "Refund" : "Payment"
                return (
                    label: formattedDateTime(payment.date),
                    value: "\(kind) \(amount) - \(payment.methodSummary)"
                )
            }
    }

    static func invoiceDocumentLabel(for invoice: Invoice, payments: [Payment]) -> String {
        isInvoicePaid(invoice, payments: payments) ? "Paid Invoice" : "Invoice"
    }

    static func invoiceDocumentCaption(for invoice: Invoice, payments: [Payment]) -> String {
        "Generated \(invoiceDocumentLabel(for: invoice, payments: payments).lowercased()) PDF"
    }

    nonisolated private static func isInvoicePaid(_ invoice: Invoice, payments: [Payment]) -> Bool {
        Invoice.isPaid(invoice, payments: payments)
    }

    nonisolated private static func billingJobContextRows(
        for serviceCall: ServiceCall,
        equipmentProfiles: [CustomerEquipment] = [],
        serviceCalls: [ServiceCall] = []
    ) -> [DocumentRow] {
        var rows = [
            row("Job ID", shortID(serviceCall.id)),
            row("Customer", serviceCall.customer.name),
            row("Customer Phone", serviceCall.customer.phone),
            row("Customer Email", serviceCall.customer.email),
            row("Scheduled", formattedDateTime(serviceCall.scheduledDate)),
            row("Job Type", serviceCall.type.displayName),
            row("Site Address", serviceCall.siteAddress ?? serviceCall.customer.address),
            row("Technician", serviceCall.assignedTechnician?.name),
            row("Equipment", serviceCall.equipmentSummary),
            row("Equipment Location", serviceCall.equipmentLocation),
            row("Equipment Notes", serviceCall.equipmentNotes)
        ]
        let historyRows = equipmentHistoryRows(
            serviceCall: serviceCall,
            equipmentProfiles: equipmentProfiles,
            serviceCalls: serviceCalls,
            includeCurrentJob: false
        )
        rows.append(contentsOf: historyRows.map { row($0.label, $0.value) })
        return rows
    }

    nonisolated static func billingDocumentationSummaries(for serviceCall: ServiceCall) -> [(title: String, rows: [(label: String, value: String)])] {
        var summaries: [(title: String, rows: [(label: String, value: String)])] = []
        let readinessRows = serviceReportReadinessRows(for: serviceCall)
        if !readinessRows.isEmpty {
            summaries.append(("Onsite Documentation", readinessRows))
        }

        let serviceSummaryRows: [(label: String, value: String)] = [
            ("Findings", serviceCall.findingsSummary ?? ""),
            ("Recommended Work", serviceCall.recommendedWorkSummary ?? ""),
            ("Report Summary", serviceCall.serviceReportSummary ?? "")
        ].filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !serviceSummaryRows.isEmpty {
            summaries.append(("Service Summary", serviceSummaryRows))
        }

        let technicalRows = serviceCall.populatedTechnicalReadingRows
        if !technicalRows.isEmpty {
            summaries.append(("Technical Snapshot", technicalRows))
        }

        let serviceActionRows = serviceCall.populatedServiceActionRows.map { row in
            // Billing documents present a completed task in completion language,
            // while customer equipment history retains the inspection terminology.
            if row.label == "Electrical connections inspected" {
                return (label: "Electrical connections checked", value: row.value)
            }
            return row
        }
        if !serviceActionRows.isEmpty {
            summaries.append(("Service Actions", serviceActionRows))
        }
        let openConcernRows = serviceCall.openServiceConcernRows
        if !openConcernRows.isEmpty {
            summaries.append(("Open Service Concerns", openConcernRows))
        }
        return summaries
    }

    nonisolated private static func billingDocumentationSections(for serviceCall: ServiceCall) -> [DocumentSection] {
        billingDocumentationSummaries(for: serviceCall).map { summary in
            DocumentSection(
                title: summary.title,
                rows: summary.rows.map { row($0.label, $0.value) }
            )
        }
    }

    static func checklistRows(for serviceCall: ServiceCall, attachments: [ServiceDocumentAttachment] = []) -> [(label: String, value: String)] {
        let photoEvidence = serviceCall.photoEvidenceStatus(from: attachments)
        return [
            ("Customer Notified", yesNo(serviceCall.customerNotified)),
            ("Arrival Confirmed", yesNo(serviceCall.arrivalConfirmed)),
            ("Work Completed", yesNo(serviceCall.workCompletedChecklist)),
            ("Documentation Completed", yesNo(serviceCall.documentationChecklist)),
            ("Payment Collected", yesNo(serviceCall.paymentCollectedChecklist)),
            ("Diagnostics Captured", yesNo(serviceCall.diagnosticsCaptured)),
            ("Safety Checklist", yesNo(serviceCall.safetyChecklistComplete)),
            ("Photo Evidence", "\(photoEvidence.statusLabel) - \(photoEvidence.summary)"),
            ("Before Photos", "\(photoEvidence.beforeCount)"),
            ("After Photos", "\(photoEvidence.afterCount)")
        ]
    }

    private static func checklistSection(for serviceCall: ServiceCall, attachments: [ServiceDocumentAttachment]) -> DocumentSection {
        DocumentSection(
            title: "Checklist",
            rows: checklistRows(for: serviceCall, attachments: attachments).map { row($0.label, $0.value) }
        )
    }

    private static func fieldPhotoCounts(
        for serviceCall: ServiceCall,
        attachments: [ServiceDocumentAttachment]
    ) -> (beforeCount: Int, afterCount: Int) {
        let jobAttachments = attachments.filter { $0.serviceCallID == serviceCall.id }
        let beforeCount = max(serviceCall.beforePhotoCount, jobAttachments.filter { $0.kind == .beforePhoto }.count)
        let afterCount = max(serviceCall.afterPhotoCount, jobAttachments.filter { $0.kind == .afterPhoto }.count)
        return (beforeCount, afterCount)
    }

    /// Every SwiftData read belongs in the caller's model context before the
    /// rendering boundary. The returned value cannot observe later model edits.
    nonisolated private static func renderPlan(
        title: String,
        customer: Customer,
        sections: [DocumentSection],
        imageAttachments: [ServiceDocumentAttachment] = [],
        imageServiceCall: ServiceCall? = nil,
        imageEquipmentProfiles: [CustomerEquipment] = [],
        approvalSignatureImageBase64: String? = nil,
        generatedAt: Date = Date()
    ) -> BusinessDocumentRenderPlan {
        let customerBlock = [customer.name, customer.address, customer.phone, customer.email]
            .compactMap { value -> String? in
                guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return value
            }
            .joined(separator: "\n")
        return BusinessDocumentRenderPlan(
            title: title,
            customerBlock: customerBlock,
            sections: sections.map { section in
                BusinessDocumentRenderPlan.Section(
                    title: section.title,
                    rows: section.rows.map { .init(label: $0.label, value: $0.value) },
                    keepsTogether: section.keepsTogether
                )
            },
            approvalSignatureImageBase64: approvalSignatureImageBase64,
            photos: embeddedPhotoEvidenceAttachments(for: imageAttachments).map { attachment -> BusinessDocumentRenderPlan.Photo in
                let fingerprint = BusinessDocumentRenderPlan.Photo.fingerprint(attachment.localFilePath)
                return BusinessDocumentRenderPlan.Photo(
                    filePath: attachment.localFilePath,
                    caption: photoAttachmentCaption(
                        for: attachment,
                        serviceCall: imageServiceCall,
                        equipmentProfiles: imageEquipmentProfiles
                    ),
                    fileSize: fingerprint.size,
                    modifiedAt: fingerprint.modifiedAt,
                    frozenData: nil
                )
            },
            generatedAt: generatedAt
        )
    }

    @MainActor
    private static func renderPDF(
        title: String,
        customer: Customer,
        sections: [DocumentSection],
        imageAttachments: [ServiceDocumentAttachment] = [],
        imageServiceCall: ServiceCall? = nil,
        imageEquipmentProfiles: [CustomerEquipment] = [],
        approvalSignatureImageBase64: String? = nil,
        fileName: String
    ) throws -> URL {
        let plan = renderPlan(
            title: title,
            customer: customer,
            sections: sections,
            imageAttachments: imageAttachments,
            imageServiceCall: imageServiceCall,
            imageEquipmentProfiles: imageEquipmentProfiles,
            approvalSignatureImageBase64: approvalSignatureImageBase64
        )
        return try writeDocument(renderDocumentData(plan), fileName: uniqueExportFileName(fileName))
    }

    /// Reads nothing but the plan: no SwiftData, no main-actor state. The
    /// CoreText layout, photo decoding and rasterization here are the
    /// expensive part of producing a customer document, and this is what makes
    /// them safe to run off the main actor.
    nonisolated static func renderDocumentData(_ plan: BusinessDocumentRenderPlan) throws -> Data {
        let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: pageBounds)

        var layoutError: Error?
        let data = renderer.pdfData { context in
            var y = startPage(context: context, bounds: pageBounds, plan: plan)
            do {
                for section in plan.sections {
                    y = try drawSection(section, at: y, in: pageBounds, context: context, plan: plan)
                }
            } catch {
                layoutError = error
                return
            }
            do {
                y = drawApprovalSignature(
                    plan.approvalSignatureImageBase64,
                    at: y,
                    in: pageBounds,
                    context: context,
                    plan: plan
                )
                y = try drawPhotos(plan.photos, at: y, in: pageBounds, context: context, plan: plan)
            } catch {
                layoutError = error
                return
            }
            drawFooter(in: pageBounds, generatedAt: plan.generatedAt)
        }
        if let layoutError { throw layoutError }
        return data
    }

    /// A layout failure must not replace an existing, complete customer PDF,
    /// so nothing is written until the whole document has rendered.
    nonisolated private static func writeDocument(_ data: Data, fileName: String) throws -> URL {
        let url = try exportFolder().appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        return url
    }

    nonisolated private static func drawApprovalSignature(
        _ base64: String?,
        at initialY: CGFloat,
        in bounds: CGRect,
        context: UIGraphicsPDFRendererContext,
        plan: BusinessDocumentRenderPlan
    ) -> CGFloat {
        guard let base64,
              let data = Data(base64Encoded: base64),
              let image = UIImage(data: data) else {
            return initialY
        }

        let margin: CGFloat = 42
        var y = initialY
        if y > bounds.height - 190 {
            drawFooter(in: bounds, generatedAt: plan.generatedAt)
            y = startPage(context: context, bounds: bounds, plan: plan)
        }
        "Customer Signature".draw(at: CGPoint(x: margin, y: y), withAttributes: [
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: UIColor.black
        ])
        y += 24
        let maxSize = CGSize(width: 260, height: 105)
        let scale = min(maxSize.width / max(image.size.width, 1), maxSize.height / max(image.size.height, 1), 1)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: margin, y: y, width: size.width, height: size.height))
        return y + size.height + 18
    }

    nonisolated private static func startPage(
        context: UIGraphicsPDFRendererContext,
        bounds: CGRect,
        plan: BusinessDocumentRenderPlan
    ) -> CGFloat {
        context.beginPage()
        let margin: CGFloat = 42
        "GunnAire".draw(at: CGPoint(x: margin, y: 34), withAttributes: [
            .font: UIFont.systemFont(ofSize: 28, weight: .bold),
            .foregroundColor: UIColor.black
        ])
        "Targeting Solutions for Comfort".draw(at: CGPoint(x: margin, y: 66), withAttributes: [
            .font: UIFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: UIColor.darkGray
        ])
        plan.title.draw(at: CGPoint(x: margin, y: 96), withAttributes: [
            .font: UIFont.systemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: UIColor.black
        ])
        drawWrapped(plan.customerBlock, in: CGRect(x: margin, y: 126, width: bounds.width - margin * 2, height: 84), font: .systemFont(ofSize: 11), color: .darkGray)
        return 216
    }

    nonisolated private static func drawSection(
        _ section: BusinessDocumentRenderPlan.Section,
        at initialY: CGFloat,
        in bounds: CGRect,
        context: UIGraphicsPDFRendererContext,
        plan: BusinessDocumentRenderPlan
    ) throws -> CGFloat {
        let rows = section.rows.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !rows.isEmpty else { return initialY }
        let margin: CGFloat = 42
        let contentWidth = bounds.width - margin * 2
        let labelWidth: CGFloat = 138
        let valueWidth = contentWidth - labelWidth - 14
        let bottom = bounds.height - 70
        let headingHeight: CGFloat = 24
        let minimumFragmentHeight: CGFloat = 30
        let rowCapacity = bottom - 216 - headingHeight
        let layouts = rows.map { row in
            (label: BusinessDocumentTextLayout(row.label, font: .systemFont(ofSize: 10, weight: .semibold), color: .darkGray),
             value: BusinessDocumentTextLayout(row.value, font: .systemFont(ofSize: 11), color: .black))
        }
        let heights = layouts.map { max(22, max($0.label.height(width: labelWidth) + 2, $0.value.height(width: valueWidth)) + 8) }
        var y = initialY
        func nextPage() -> CGFloat {
            drawFooter(in: bounds, generatedAt: plan.generatedAt)
            return startPage(context: context, bounds: bounds, plan: plan)
        }
        func heading(at position: CGFloat, continued: Bool) {
            (continued ? "\(section.title) (continued)" : section.title).draw(
                at: CGPoint(x: margin, y: position), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
                    .foregroundColor: UIColor.black
                ])
        }
        // Use the same safe frame minimum when reserving a heading/group as
        // when drawing it, so a boundary cannot strand a heading or final row.
        let finalRowReserve = max(0, minimumFragmentHeight - (heights.last ?? 0))
        let sectionHeight = headingHeight + heights.reduce(0, +) + finalRowReserve
        let firstHeight = max(minimumFragmentHeight, heights[0] <= rowCapacity ? heights[0] : minimumFragmentHeight)
        if y + headingHeight + firstHeight > bottom ||
            (section.keepsTogether && sectionHeight <= bottom - 216 && y + sectionHeight > bottom) {
            y = nextPage()
        }
        heading(at: y, continued: false)
        y += headingHeight

        for (index, pair) in layouts.enumerated() {
            var label = pair.label
            var value = pair.value
            // Keep an ordinary row intact. Only a row taller than a fresh page
            // needs to consume multiple frames, with each column tracked alone.
            if heights[index] <= rowCapacity && y + heights[index] > bottom {
                y = nextPage()
                heading(at: y, continued: true)
                y += headingHeight
            }
            while !label.isComplete || !value.isComplete {
                if bottom - y < minimumFragmentHeight {
                    y = nextPage()
                    heading(at: y, continued: true)
                    y += headingHeight
                }
                let available = bottom - y - 8
                let labelHeight = try label.draw(in: CGRect(x: margin, y: y + 2, width: labelWidth, height: available - 2), context: context.cgContext)
                let valueHeight = try value.draw(in: CGRect(x: margin + labelWidth + 14, y: y, width: valueWidth, height: available), context: context.cgContext)
                y += max(22, max(labelHeight + 2, valueHeight) + 8)
                if !label.isComplete || !value.isComplete {
                    y = nextPage()
                    heading(at: y, continued: true)
                    y += headingHeight
                }
            }
        }
        return y + 12
    }

    /// Photo selection and captions were already projected. Automatic billing
    /// uses frozen bytes; manual exports retain their guarded local-file read.
    /// Image decoding stays off the main actor.
    nonisolated private static func drawPhotos(
        _ photos: [BusinessDocumentRenderPlan.Photo],
        at initialY: CGFloat,
        in bounds: CGRect,
        context: UIGraphicsPDFRendererContext,
        plan: BusinessDocumentRenderPlan
    ) throws -> CGFloat {
        // A customer document that quietly loses its evidence photos is worse
        // than one that fails: the missing page is invisible to whoever sends it.
        let images = try photos.map { photo -> (photo: BusinessDocumentRenderPlan.Photo, image: UIImage) in
            let image: UIImage?
            if let frozenData = photo.frozenData {
                image = UIImage(data: frozenData)
            } else if photo.matchesFileOnDisk {
                image = UIImage(contentsOfFile: photo.filePath)
            } else {
                image = nil
            }
            guard let image else {
                throw CustomerDocumentExportError.sourceChangedDuringRender
            }
            return (photo, image)
        }
        guard !images.isEmpty else { return initialY }

        let margin: CGFloat = 42
        let contentWidth = bounds.width - margin * 2
        var y = initialY
        if y > bounds.height - 180 {
            drawFooter(in: bounds, generatedAt: plan.generatedAt)
            y = startPage(context: context, bounds: bounds, plan: plan)
        }

        "Attached Photos".draw(at: CGPoint(x: margin, y: y), withAttributes: [
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: UIColor.black
        ])
        y += 26

        for item in images {
            if y > bounds.height - 230 {
                drawFooter(in: bounds, generatedAt: plan.generatedAt)
                y = startPage(context: context, bounds: bounds, plan: plan)
            }

            let maxHeight: CGFloat = 190
            let imageSize = item.image.size
            let scale = min(contentWidth / max(imageSize.width, 1), maxHeight / max(imageSize.height, 1))
            let drawSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
            let imageRect = CGRect(x: margin, y: y, width: drawSize.width, height: drawSize.height)
            item.image.draw(in: imageRect)
            y += drawSize.height + 6

            let caption = item.photo.caption
            drawWrapped(caption, in: CGRect(x: margin, y: y, width: contentWidth, height: 42), font: .systemFont(ofSize: 9), color: .darkGray)
            y += measuredHeight(caption, width: contentWidth, font: .systemFont(ofSize: 9)) + 16
        }

        return y
    }

    nonisolated private static func drawFooter(in bounds: CGRect, generatedAt: Date) {
        let footer = "Generated \(formattedDateTime(generatedAt))"
        footer.draw(at: CGPoint(x: 42, y: bounds.height - 44), withAttributes: [
            .font: UIFont.systemFont(ofSize: 9),
            .foregroundColor: UIColor.gray
        ])
    }

    nonisolated private static func drawWrapped(_ text: String, in rect: CGRect, font: UIFont, color: UIColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 2
        NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]).draw(in: rect)
    }

    nonisolated private static func measuredHeight(_ text: String, width: CGFloat, font: UIFont) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 2
        let rect = NSAttributedString(string: text, attributes: [
            .font: font,
            .paragraphStyle: paragraph
        ]).boundingRect(
            with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return ceil(rect.height)
    }

    nonisolated private static func exportFolder() throws -> URL {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw CustomerDocumentExportError.documentsDirectoryUnavailable
        }
        let folder = documents.appendingPathComponent("GunnAire Customer Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func onsiteReportFileDescriptor(
        serviceCall: ServiceCall,
        estimate: Estimate?,
        invoice: Invoice?
    ) -> String {
        let references = [
            "Job-\(shortID(serviceCall.id))",
            invoice.map { "Invoice-\(shortID($0.id))" },
            estimate.map { "Estimate-\(shortID($0.id))" }
        ]
            .compactMap { $0 }
        return references.joined(separator: "-")
    }

    /// A retained URL identifies one immutable export, even when another window
    /// regenerates the same document. Reusable attachment records may point at
    /// the new output without changing a PDF already held by a pending draft.
    nonisolated private static func uniqueExportFileName(_ fileName: String) -> String {
        let stem = (fileName as NSString).deletingPathExtension
        return "\(stem)-\(UUID().uuidString).pdf"
    }

    private static func makeFileName(prefix: String, customerName: String, descriptor: String? = nil) -> String {
        let customer = sanitizeFileComponent(customerName)
        let cleanDescriptor = descriptor.flatMap { value -> String? in
            let sanitized = sanitizeFileComponent(value)
            return sanitized.isEmpty ? nil : sanitized
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        let date = formatter.string(from: Date())
        return [prefix, customer, cleanDescriptor, date]
            .compactMap { $0 }
            .joined(separator: "-") + ".pdf"
    }

    private static func sanitizeFileComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = value
            .replacingOccurrences(of: " ", with: "-")
            .unicodeScalars
            .map { allowed.contains($0) ? String($0) : "-" }
        let sanitized = scalars.joined()
            .split(separator: "-")
            .joined(separator: "-")
        return sanitized.isEmpty ? "Customer" : sanitized
    }

    nonisolated private static func row(_ label: String, _ value: String?) -> DocumentRow {
        DocumentRow(label: label, value: value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    nonisolated private static func normalizedValue(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    nonisolated private static func shortID(_ id: UUID?) -> String {
        guard let id else { return "" }
        return String(id.uuidString.prefix(8)).uppercased()
    }

    private static func yesNo(_ value: Bool) -> String {
        value ? "Yes" : "No"
    }

    nonisolated private static func currency(_ value: Double) -> String {
        value.formatted(.currency(code: "USD"))
    }

    private static func formattedFileSize(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    nonisolated private static func formattedDate(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    nonisolated private static func formattedDateTime(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private static func formattedStatementFileDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

nonisolated private struct DocumentSection {
    let title: String
    let rows: [DocumentRow]
    var keepsTogether: Bool = false
}

nonisolated private struct DocumentRow {
    let label: String
    let value: String
}
