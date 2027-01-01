import SwiftUI
import SwiftData

private enum QuickBooksSyncState: String {
    case idle = "Idle"
    case syncing = "Syncing"
    case success = "Synced"
    case warning = "Warning"
    case failed = "Failed"
    /// The sync ended before this resource ran. It is not a failure: nothing
    /// was read, so this says nothing about the company's books either way.
    case notAttempted = "Not attempted"

    var tint: Color {
        switch self {
        case .idle: return .secondary
        case .syncing: return .blue
        case .success: return .green
        case .warning: return .orange
        case .failed: return .red
        case .notAttempted: return .secondary
        }
    }

    var icon: String {
        switch self {
        case .idle: return "circle"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.octagon.fill"
        case .notAttempted: return "minus.circle"
        }
    }
}

private struct QuickBooksSyncResourceStatus: Identifiable {
    let id: String
    let name: String
    let lane: String
    let required: Bool
    var state: QuickBooksSyncState
    var detail: String
    var count: Int?
    var updatedAt: Date?
}

struct QuickBooksInvoicePublicationInputs {
    let customerRef: QuickBooksReference
    let lines: [QuickBooksLineItem]
    let billEmail: QuickBooksEmailAddress?
    let privateNote: String?
    let shipAddress: QuickBooksAddress?
}

nonisolated enum QuickBooksDocumentLinePublicationError: LocalizedError, Equatable {
    case missingCatalogSnapshot
    case missingCatalogItem(String)
    case ambiguousLocalCatalogItem(String)
    case pricebookReviewRequired(String)
    case catalogItemArchived(String)
    case missingQuickBooksItemMapping(String)
    case invalidLineAmount(String)
    case catalogIdentityChanged(String)
    case unsupportedItemType(String)
    case invalidDocumentDiscount
    case amountMismatch(expected: Double, mapped: Double)

    var errorDescription: String? {
        switch self {
        case .missingCatalogSnapshot:
            return "This document has no durable catalog snapshot. Open Job Billing and review its line items before retrying."
        case .missingCatalogItem(let name):
            return "The local catalog item for \(name) is missing. Open Job Billing and replace that line before retrying."
        case .ambiguousLocalCatalogItem(let name):
            return "More than one local catalog record identifies \(name). Ask an administrator to resolve the item identity before publishing this document."
        case .pricebookReviewRequired(let name):
            return "\(name) needs administrator pricebook review before this document can publish to QuickBooks."
        case .catalogItemArchived(let name):
            return "\(name) is archived from new work. Restore and reconcile that pricebook item or replace the line before publishing to QuickBooks."
        case .missingQuickBooksItemMapping(let name):
            return "\(name) is not linked to a QuickBooks product or service. Review and publish the catalog item first."
        case .invalidLineAmount(let name):
            return "\(name) has an invalid quantity or price. Correct the line in Job Billing before publishing to QuickBooks."
        case .catalogIdentityChanged(let name):
            return "The accounting type or QuickBooks identity of \(name) changed after this line was saved. Review and replace the line explicitly; its saved price has been kept."
        case .unsupportedItemType(let name):
            return "\(name) is not an ordinary sales item. Categories organize the catalog; bundles require their component lines. Review this line before publishing."
        case .invalidDocumentDiscount:
            return "The document discount no longer matches its authorized line-item subtotal. Reauthorize or remove it in Job Billing before publishing to QuickBooks."
        case .amountMismatch(let expected, let mapped):
            return "The local document subtotal \(expected.formatted(.currency(code: "USD"))) does not match its mapped QuickBooks lines \(mapped.formatted(.currency(code: "USD"))). Review the line items before retrying."
        }
    }
}

/// Builds QuickBooks sales lines only from the immutable document snapshot and
/// the current, administrator-approved one-to-one catalog mapping. Recovery
/// paths use this same gate so an offline retry cannot bypass pricebook review,
/// reuse an ambiguous QBO Item ID, or publish a different total than the local
/// customer document.
enum QuickBooksDocumentLinePublication {
    nonisolated struct CatalogItem: Sendable {
        let id: UUID
        let name: String
        let createdAt: Date
        let quickBooksID: String?
        let itemTypeRawValue: String
        let requiresPricebookReview: Bool
        let isCatalogArchived: Bool

        var itemType: CatalogItemType { CatalogItemType(rawValue: itemTypeRawValue) ?? .unknown }

        @MainActor init(_ item: Item) {
            id = item.id
            name = item.name
            createdAt = item.createdAt
            quickBooksID = item.quickBooksID
            itemTypeRawValue = item.itemTypeRawValue
            requiresPricebookReview = item.requiresPricebookReview
            isCatalogArchived = item.isCatalogArchived
        }
    }

    nonisolated static func validateSnapshotTotals(snapshotJSON: String?, expectedSubtotal: Double) throws {
        let snapshots = try CatalogSnapshotPayload.read(snapshotJSON)?.lines ?? []
        guard !snapshots.isEmpty else { throw QuickBooksDocumentLinePublicationError.missingCatalogSnapshot }
        var gross = 0.0
        for line in snapshots {
            if line.bundle != nil { try CatalogBundlePolicy.validate(line) }
            let extended = line.extendedAmount
            guard line.quantity.isFinite, line.quantity > 0, line.unitPrice.isFinite, line.unitPrice >= 0,
                  extended.isFinite, extended >= 0 else {
                throw QuickBooksDocumentLinePublicationError.invalidLineAmount(line.name)
            }
            gross += extended
        }
        var total = gross
        if let discount = CatalogLineItemSnapshot.documentDiscount(from: snapshotJSON) {
            guard let amount = discount.amount(for: gross) else {
                throw QuickBooksDocumentLinePublicationError.invalidDocumentDiscount
            }
            total -= amount
        }
        guard currencyCents(expectedSubtotal) != nil, currencyCents(expectedSubtotal) == currencyCents(total) else {
            throw QuickBooksDocumentLinePublicationError.amountMismatch(expected: expectedSubtotal, mapped: total)
        }
    }


    /// Retain conflicting model identities for validation. Merging by UUID
    /// would hide the very duplicates the publication boundary must reject.
    static func catalogIncluding(_ documentItems: [Item], storedItems: [Item]) -> [Item] {
        var seen: Set<ObjectIdentifier> = []
        return (storedItems + documentItems).filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    @MainActor static func lines(
        snapshotJSON: String?,
        expectedSubtotal: Double,
        catalogItems: [Item]
    ) throws -> [QuickBooksLineItem] {
        try mappedLines(snapshotJSON: snapshotJSON, expectedSubtotal: expectedSubtotal,
            catalogItems: catalogItems.map(CatalogItem.init))
    }

    @MainActor static func linesAsync(
        snapshotJSON: String?,
        expectedSubtotal: Double,
        catalogItems: [Item]
    ) async throws -> [QuickBooksLineItem] {
        let items = catalogItems.map(CatalogItem.init)
        return try await Task.detached(priority: .userInitiated) {
            try mappedLines(snapshotJSON: snapshotJSON, expectedSubtotal: expectedSubtotal,
                catalogItems: items)
        }.value
    }

    nonisolated private static func mappedLines(
        snapshotJSON: String?,
        expectedSubtotal: Double,
        catalogItems: [CatalogItem]
    ) throws -> [QuickBooksLineItem] {
        let snapshots = try CatalogSnapshotPayload.read(snapshotJSON)?.lines ?? []
        guard !snapshots.isEmpty else {
            throw QuickBooksDocumentLinePublicationError.missingCatalogSnapshot
        }

        let itemsByID = Dictionary(grouping: catalogItems, by: \.id)
        let allSnapshots = snapshots.flatMap { $0.bundle == nil ? [$0] : [$0] + $0.soldLeaves }
        let documentItems = try allSnapshots.map { snapshot in
            guard let matches = itemsByID[snapshot.catalogItemID], let item = matches.first else {
                throw QuickBooksDocumentLinePublicationError.missingCatalogItem(snapshot.name)
            }
            guard matches.count == 1 else {
                throw QuickBooksDocumentLinePublicationError.ambiguousLocalCatalogItem(snapshot.name)
            }
            guard !item.requiresPricebookReview else {
                throw QuickBooksDocumentLinePublicationError.pricebookReviewRequired(snapshot.name)
            }
            guard !item.isCatalogArchived else {
                throw QuickBooksDocumentLinePublicationError.catalogItemArchived(snapshot.name)
            }
            return item
        }
        let linkedItems = Dictionary(grouping: catalogItems.filter {
            !QuickBooksCatalogMappingIntegrity.normalizedIdentifier($0.quickBooksID ?? "").isEmpty
        }, by: { QuickBooksCatalogMappingIntegrity.normalizedIdentifier($0.quickBooksID ?? "") })
        for item in documentItems {
            let identifier = QuickBooksCatalogMappingIntegrity.normalizedIdentifier(item.quickBooksID ?? "")
            guard !identifier.isEmpty, let matches = linkedItems[identifier], matches.count > 1 else { continue }
            let sorted = matches.sorted {
                let nameOrder = $0.name.localizedCaseInsensitiveCompare($1.name)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
            throw QuickBooksCatalogMappingIntegrityError.ambiguousIdentifier(
                quickBooksID: item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? identifier,
                localItemNames: sorted.map(\.name)
            )
        }

        func mappedLine(_ snapshot: CatalogLineItemSnapshot) throws -> QuickBooksLineItem {
            guard let item = itemsByID[snapshot.catalogItemID]?.first else {
                throw QuickBooksDocumentLinePublicationError.missingCatalogItem(snapshot.name)
            }
            guard snapshot.itemTypeRawValue == nil || snapshot.itemTypeRawValue == item.itemTypeRawValue,
                  snapshot.quickBooksItemID == nil || snapshot.quickBooksItemID == item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw QuickBooksDocumentLinePublicationError.catalogIdentityChanged(snapshot.name)
            }
            guard snapshot.quantity.isFinite,
                  snapshot.quantity > 0,
                  snapshot.unitPrice.isFinite,
                  snapshot.unitPrice >= 0 else {
                throw QuickBooksDocumentLinePublicationError.invalidLineAmount(snapshot.name)
            }
            guard let quickBooksItemID = item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !quickBooksItemID.isEmpty else {
                throw QuickBooksDocumentLinePublicationError.missingQuickBooksItemMapping(snapshot.name)
            }
            if let bundle = snapshot.bundle {
                try CatalogBundlePolicy.validate(snapshot)
                guard item.itemType == .group else {
                    throw QuickBooksDocumentLinePublicationError.catalogIdentityChanged(snapshot.name)
                }
                return .bundle(description: snapshot.quickBooksDescription,
                    reference: .init(value: quickBooksItemID, name: snapshot.name),
                    quantity: snapshot.quantity, components: try bundle.members.map { try mappedLine($0.line) })
            }
            guard item.itemType.isDirectSalesItem else {
                throw QuickBooksDocumentLinePublicationError.unsupportedItemType(snapshot.name)
            }
            let extendedAmount = snapshot.extendedAmount
            guard extendedAmount.isFinite, extendedAmount >= 0 else {
                throw QuickBooksDocumentLinePublicationError.invalidLineAmount(snapshot.name)
            }
            return QuickBooksLineItem(
                Amount: extendedAmount,
                DetailType: "SalesItemLineDetail",
                Description: snapshot.quickBooksDescription,
                SalesItemLineDetail: QuickBooksSalesItemLineDetail(
                    ItemRef: QuickBooksReference(value: quickBooksItemID, name: snapshot.name),
                    Qty: snapshot.quantity,
                    UnitPrice: snapshot.unitPrice,
                    TaxCodeRef: QuickBooksReference(
                        value: snapshot.isTaxable ? "TAX" : "NON",
                        name: nil
                    )
                )
            )
        }
        var lines = try snapshots.map(mappedLine)

        let grossSubtotal = QuickBooksSalesLineContract.double(try QuickBooksSalesLineContract.totals(lines).gross)
        var mappedTotal = grossSubtotal
        if let discount = CatalogLineItemSnapshot.documentDiscount(from: snapshotJSON) {
            guard let discountAmount = discount.amount(for: grossSubtotal) else {
                throw QuickBooksDocumentLinePublicationError.invalidDocumentDiscount
            }
            lines.append(.documentDiscount(amount: discountAmount, discount: discount))
            mappedTotal -= discountAmount
        }
        guard currencyCents(expectedSubtotal) != nil,
              currencyCents(expectedSubtotal) == currencyCents(mappedTotal) else {
            throw QuickBooksDocumentLinePublicationError.amountMismatch(
                expected: expectedSubtotal,
                mapped: mappedTotal
            )
        }
        return lines
    }

    nonisolated private static func currencyCents(_ amount: Double) -> Int64? {
        guard amount.isFinite,
              amount >= 0,
              (amount * 100).rounded() < Double(Int64.max) else { return nil }
        return Int64((amount * 100).rounded())
    }
}

enum QuickBooksInvoicePublicationRecoveryError: LocalizedError, Equatable {
    case protectedHistory(String)
    case missingCustomerMapping
    case ambiguousRemoteMarker

    var errorDescription: String? {
        switch self {
        case .protectedHistory(let detail):
            return detail
        case .missingCustomerMapping:
            return "Publish this invoice from Job Billing first so the customer can be linked to QuickBooks."
        case .ambiguousRemoteMarker:
            return "More than one QuickBooks invoice has this GunnAire operation marker. Review the duplicates in QuickBooks before retrying."
        }
    }
}

enum QuickBooksInvoicePublicationRecovery {
    static func queuedInvoices(from invoices: [Invoice]) -> [Invoice] {
        invoices
            .filter { $0.quickBooksSyncState != "synced" }
            .sorted { lhs, rhs in
                if lhs.needsQuickBooksAttention != rhs.needsQuickBooksAttention {
                    return lhs.needsQuickBooksAttention && !rhs.needsQuickBooksAttention
                }
                return lhs.createdAt > rhs.createdAt
            }
    }

    static func publicationInputs(
        for invoice: Invoice,
        catalogItems: [Item],
        payments: [Payment]
    ) throws -> QuickBooksInvoicePublicationInputs {
        _ = try validatedCustomerID(for: invoice, payments: payments)
        let lines = try QuickBooksDocumentLinePublication.lines(
            snapshotJSON: invoice.catalogSnapshotJSON,
            expectedSubtotal: invoice.subtotalAmount,
            catalogItems: catalogItems
        )
        let note = accountingNote(existing: invoice.accountingPrivateNote,
            snapshotJSON: invoice.catalogSnapshotJSON)
        return try publicationInputs(for: invoice, payments: payments, lines: lines, auditNote: note)
    }

    static func publicationInputsAsync(
        for invoice: Invoice,
        catalogItems: [Item],
        payments: [Payment],
        validateCurrent: () throws -> Void
    ) async throws -> QuickBooksInvoicePublicationInputs {
        try validateCurrent()
        _ = try validatedCustomerID(for: invoice, payments: payments)
        let snapshotJSON = invoice.catalogSnapshotJSON
        let expectedSubtotal = invoice.subtotalAmount
        let existingNote = invoice.accountingPrivateNote
        async let note = Task.detached(priority: .userInitiated) {
            accountingNote(existing: existingNote, snapshotJSON: snapshotJSON)
        }.value
        let lines = try await QuickBooksDocumentLinePublication.linesAsync(
            snapshotJSON: snapshotJSON, expectedSubtotal: expectedSubtotal, catalogItems: catalogItems)
        let auditNote = await note
        try validateCurrent()
        guard invoice.catalogSnapshotJSON == snapshotJSON, invoice.subtotalAmount == expectedSubtotal,
              invoice.accountingPrivateNote == existingNote else {
            throw QuickBooksBillingWorkflowError.changed
        }
        return try publicationInputs(for: invoice, payments: payments, lines: lines, auditNote: auditNote)
    }

    nonisolated private static func accountingNote(existing: String?, snapshotJSON: String?) -> String? {
        BillingDocumentDiscountAudit.quickBooksPrivateNote(
            existing: BillingPriceAdjustmentAudit.quickBooksPrivateNote(
                existing: existing, snapshotJSON: snapshotJSON),
            snapshotJSON: snapshotJSON)
    }

    private static func publicationInputs(
        for invoice: Invoice,
        payments: [Payment],
        lines: [QuickBooksLineItem],
        auditNote: String?
    ) throws -> QuickBooksInvoicePublicationInputs {
        let customerID = try validatedCustomerID(for: invoice, payments: payments)
        return QuickBooksInvoicePublicationInputs(
            customerRef: QuickBooksReference(value: customerID, name: invoice.customer.name),
            lines: lines,
            billEmail: invoice.customer.email.flatMap { email in
                let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : QuickBooksEmailAddress(Address: trimmed)
            },
            privateNote: QuickBooksInvoiceLineage.appendingLineage(to: auditNote, for: invoice),
            shipAddress: invoice.siteAddress.flatMap { address in
                let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : QuickBooksAddress(Line1: trimmed)
            }
        )
    }

    private static func validatedCustomerID(for invoice: Invoice, payments: [Payment]) throws -> String {
        if let message = invoice.quickBooksIdentityReviewMessage {
            throw QuickBooksInvoicePublicationRecoveryError.protectedHistory(message)
        }
        if invoice.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
           let blockedMessage = BillingInvoiceMutationPolicy.blockedMessage(for: invoice, payments: payments) {
            throw QuickBooksInvoicePublicationRecoveryError.protectedHistory(blockedMessage)
        }

        guard let customerID = invoice.customer.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !customerID.isEmpty else {
            throw QuickBooksInvoicePublicationRecoveryError.missingCustomerMapping
        }
        return customerID
    }

    static func matchingRemoteInvoice(
        for invoice: Invoice,
        in remoteInvoices: [QuickBooksInvoice]
    ) throws -> QuickBooksInvoice? {
        let matches = QuickBooksInvoiceLineage.matchingRemoteInvoices(
            for: invoice,
            in: remoteInvoices
        )
        guard matches.count <= 1 else {
            throw QuickBooksInvoicePublicationRecoveryError.ambiguousRemoteMarker
        }
        return matches.first
    }
}

struct QuickBooksEstimatePublicationInputs {
    let customerRef: QuickBooksReference
    let lines: [QuickBooksLineItem]
    let billEmail: QuickBooksEmailAddress?
    let privateNote: String
    let shipAddress: QuickBooksAddress?
}

enum QuickBooksEstimatePublicationRecoveryError: LocalizedError, Equatable {
    case missingCustomerMapping
    case ambiguousRemoteMarker

    var errorDescription: String? {
        switch self {
        case .missingCustomerMapping:
            return "Publish this estimate from Job Billing first so the customer can be linked to QuickBooks."
        case .ambiguousRemoteMarker:
            return "More than one QuickBooks estimate has this GunnAire operation marker. Review the duplicates in QuickBooks before retrying."
        }
    }
}

enum QuickBooksEstimatePublicationRecovery {
    static func queuedEstimates(from estimates: [Estimate]) -> [Estimate] {
        let closedStatuses = Set(["rejected", "invoiced", "not-selected"])
        return estimates
            .filter { estimate in
                estimate.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false &&
                    !closedStatuses.contains(estimate.status.lowercased())
            }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
    }

    /// A converted estimate with no saved provider ID may have been accepted
    /// remotely before the local confirmation failed. Creating it now could
    /// expose an open proposal after its invoice already exists, so present
    /// the original for reconciliation instead of automatic publication.
    static func convertedEstimatesNeedingReview(from estimates: [Estimate]) -> [Estimate] {
        estimates.filter {
            $0.status.lowercased() == "invoiced" &&
                $0.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        }.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    static func publicationInputs(
        for estimate: Estimate,
        catalogItems: [Item]
    ) throws -> QuickBooksEstimatePublicationInputs {
        _ = try validatedCustomerID(for: estimate)
        let lines = try QuickBooksDocumentLinePublication.lines(
            snapshotJSON: estimate.catalogSnapshotJSON,
            expectedSubtotal: estimate.subtotalAmount,
            catalogItems: catalogItems
        )
        let note = accountingNote(existing: draftNote(for: estimate), snapshotJSON: estimate.catalogSnapshotJSON)
        return try publicationInputs(for: estimate, lines: lines, auditNote: note)
    }

    static func publicationInputsAsync(
        for estimate: Estimate,
        catalogItems: [Item],
        validateCurrent: () throws -> Void
    ) async throws -> QuickBooksEstimatePublicationInputs {
        try validateCurrent()
        _ = try validatedCustomerID(for: estimate)
        let snapshotJSON = estimate.catalogSnapshotJSON
        let expectedSubtotal = estimate.subtotalAmount
        let existingNote = draftNote(for: estimate)
        async let note = Task.detached(priority: .userInitiated) {
            accountingNote(existing: existingNote, snapshotJSON: snapshotJSON)
        }.value
        let lines = try await QuickBooksDocumentLinePublication.linesAsync(
            snapshotJSON: snapshotJSON, expectedSubtotal: expectedSubtotal, catalogItems: catalogItems)
        let auditNote = await note
        try validateCurrent()
        guard estimate.catalogSnapshotJSON == snapshotJSON, estimate.subtotalAmount == expectedSubtotal,
              draftNote(for: estimate) == existingNote else { throw QuickBooksBillingWorkflowError.changed }
        return try publicationInputs(for: estimate, lines: lines, auditNote: auditNote)
    }

    private static func draftNote(for estimate: Estimate) -> String {
        [estimate.notes, estimate.changeOrderReason.map { "Change order reason: \($0)" }]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    nonisolated private static func accountingNote(existing: String?, snapshotJSON: String?) -> String? {
        BillingDocumentDiscountAudit.quickBooksPrivateNote(
            existing: BillingPriceAdjustmentAudit.quickBooksPrivateNote(
                existing: existing, snapshotJSON: snapshotJSON),
            snapshotJSON: snapshotJSON)
    }

    private static func publicationInputs(
        for estimate: Estimate,
        lines: [QuickBooksLineItem],
        auditNote: String?
    ) throws -> QuickBooksEstimatePublicationInputs {
        let customerID = try validatedCustomerID(for: estimate)

        return QuickBooksEstimatePublicationInputs(
            customerRef: QuickBooksReference(value: customerID, name: estimate.customer.name),
            lines: lines,
            billEmail: estimate.customer.email.flatMap { email in
                let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : QuickBooksEmailAddress(Address: trimmed)
            },
            privateNote: QuickBooksEstimateLineage.appendingLineage(to: auditNote, for: estimate),
            shipAddress: estimate.siteAddress.flatMap { address in
                let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : QuickBooksAddress(Line1: trimmed)
            }
        )
    }

    private static func validatedCustomerID(for estimate: Estimate) throws -> String {
        guard let customerID = estimate.customer.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !customerID.isEmpty else { throw QuickBooksEstimatePublicationRecoveryError.missingCustomerMapping }
        return customerID
    }

    static func matchingRemoteEstimate(
        for estimate: Estimate,
        in remoteEstimates: [QuickBooksEstimate]
    ) throws -> QuickBooksEstimate? {
        let matches = QuickBooksEstimateLineage.matchingRemoteEstimates(for: estimate, in: remoteEstimates)
        guard matches.count <= 1 else {
            throw QuickBooksEstimatePublicationRecoveryError.ambiguousRemoteMarker
        }
        return matches.first
    }
}

enum PricebookReviewPublicationError: LocalizedError, Equatable {
    case ambiguousRemoteMatch(String)
    case missingLinkedRemoteItem(name: String, quickBooksID: String)
    case ambiguousLinkedRemoteItem(String)
    case conflictingRemoteMatch(String)

    var errorDescription: String? {
        switch self {
        case .ambiguousRemoteMatch(let name):
            return "More than one QuickBooks catalog item matches \(name). Link the correct item manually before publishing."
        case .missingLinkedRemoteItem(let name, let quickBooksID):
            return "QuickBooks did not return linked item \(quickBooksID) for \(name). No catalog write was sent; confirm the company realm and item before retrying."
        case .ambiguousLinkedRemoteItem(let quickBooksID):
            return "QuickBooks returned linked item \(quickBooksID) more than once. No catalog write was sent."
        case .conflictingRemoteMatch(let name):
            return "QuickBooks has a conflicting name, SKU or type for \(name). Review the existing catalog item before linking or creating another."
        }
    }
}

enum ApprovedPricebookLinkOutcome: Equatable {
    case synchronized
    case reconciliationRequired(differenceCount: Int)
}

enum CompanyPricebookSyncDisposition: Equatable {
    case synchronized
    case publicationPending
    case comparisonPending
    case needsAttention

    var title: String {
        switch self {
        case .synchronized:
            "Synced with QuickBooks"
        case .publicationPending:
            "QuickBooks publication pending"
        case .comparisonPending:
            "QuickBooks comparison pending"
        case .needsAttention:
            "QuickBooks needs attention"
        }
    }

    var systemImage: String {
        switch self {
        case .synchronized:
            "checkmark.circle.fill"
        case .publicationPending:
            "arrow.up.circle"
        case .comparisonPending:
            "arrow.triangle.2.circlepath"
        case .needsAttention:
            "exclamationmark.triangle.fill"
        }
    }
}

enum QuickBooksCatalogPublicationConfirmationIntent: String, Equatable {
    case approval
    case retry
}

/// Captures the exact local catalog values that an administrator reviews before
/// a workflow is allowed to create a new QuickBooks product or service. The
/// publication path still checks QuickBooks first and links one unique match.
struct QuickBooksCatalogPublicationConfirmation: Identifiable, Equatable {
    let itemID: UUID
    let itemName: String
    let itemType: CatalogItemType
    let sku: String?
    let unitPrice: Double
    let intent: QuickBooksCatalogPublicationConfirmationIntent
    let revision: QuickBooksCatalogItemRevision

    var id: String { "\(intent.rawValue)-\(itemID.uuidString)" }
    var title: String { "Publish to QuickBooks?" }
    var actionTitle: String { "Check & Publish to QuickBooks" }

    var message: String {
        let normalizedSKU = sku?.trimmingCharacters(in: .whitespacesAndNewlines)
        let skuLabel = normalizedSKU.flatMap { $0.isEmpty ? nil : $0 } ?? "No SKU"
        let price = unitPrice.formatted(.currency(code: "USD"))
        let inventory = itemType == .inventory
            ? " Opening quantity \(revision.values.QtyOnHand?.formatted() ?? "needs setup") as of \(revision.values.InvStartDate ?? "date needs setup") is used only for a new item. Linking keeps the existing QuickBooks balance; it does not apply opening stock."
            : ""
        return "\(itemName) • \(itemType.rawValue) • \(skuLabel) • \(price). QuickBooks is checked first for one exact name/SKU match. If found, GunnAire links to it. If none exists, this creates a new product or service in the connected QuickBooks company. No invoice is created." + inventory
    }

    static func make(
        for item: Item,
        intent: QuickBooksCatalogPublicationConfirmationIntent
    ) -> QuickBooksCatalogPublicationConfirmation {
        QuickBooksCatalogPublicationConfirmation(
            itemID: item.id,
            itemName: item.name,
            itemType: item.itemType,
            sku: item.sku,
            unitPrice: item.unitPrice,
            intent: intent,
            revision: QuickBooksCatalogItemRevision(item)
        )
    }

    func validate(_ item: Item) throws {
        guard item.id == itemID, QuickBooksCatalogItemRevision(item) == revision else {
            throw QuickBooksCatalogWorkflowError.itemChanged
        }
    }
}

private struct QuickBooksCatalogPublicationConfirmationModifier: ViewModifier {
    @Binding var confirmation: QuickBooksCatalogPublicationConfirmation?
    let onConfirm: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            confirmation?.title ?? "Publish to QuickBooks?",
            isPresented: Binding(
                get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(confirmation?.actionTitle ?? "Check & Publish to QuickBooks") {
                onConfirm()
            }
            .accessibilityIdentifier("ConfirmQuickBooksCatalogPublication")
            Button("Cancel", role: .cancel) {
                confirmation = nil
            }
            .accessibilityIdentifier("CancelQuickBooksCatalogPublication")
        } message: {
            if let confirmation {
                Text(confirmation.message)
            }
        }
    }
}

/// Keeps the operational GunnAire pricebook browseable even when the provider
/// is disconnected. Review drafts and archived records already have dedicated
/// compact queues; this list is the active catalog used for new field work.
enum CompanyPricebookPresentation {
    static func activeItems(from items: [Item], matching query: String) -> [Item] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items
            .filter { item in
                guard item.isAvailableForNewWork else { return false }
                guard !normalizedQuery.isEmpty else { return true }
                return [
                    item.name,
                    item.sku,
                    item.itemDescription,
                    item.preferredVendorName,
                    item.vendorPartNumber,
                    item.quickBooksID
                ]
                .compactMap { $0?.lowercased() }
                .joined(separator: " ")
                .contains(normalizedQuery)
            }
            .sorted { lhs, rhs in
                let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if nameOrder != .orderedSame {
                    return nameOrder == .orderedAscending
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
    }

    static func syncDisposition(for item: Item) -> CompanyPricebookSyncDisposition {
        switch item.quickBooksCatalogSyncState {
        case "synced":
            .synchronized
        case "pending":
            .publicationPending
        case "pending_update":
            .comparisonPending
        default:
            .needsAttention
        }
    }
}

enum CatalogItemLifecycleError: LocalizedError {
    case pendingDocuments(PricebookReviewDocumentImpact)
    case activeAssemblyDependencies([String])
    case activeAgreementDependencies([String])
    case archivedCannotPublish(String)

    var errorDescription: String? {
        switch self {
        case .pendingDocuments(let impact):
            return "Archive this item after its pending document work is resolved. \(impact.summary)"
        case .activeAssemblyDependencies(let names):
            return "Archive or revise the active service package\(names.count == 1 ? "" : "s") that still use this item: \(names.joined(separator: ", "))."
        case .activeAgreementDependencies(let names):
            return "Choose a replacement billing item for the active service agreement\(names.count == 1 ? "" : "s") before archiving: \(names.joined(separator: ", "))."
        case .archivedCannotPublish(let name):
            return "\(name) is archived and cannot be published as a new QuickBooks catalog item. Restore it first."
        }
    }
}

enum CatalogItemLifecyclePolicy {
    static func validateArchive(
        _ item: Item,
        catalogItems: [Item],
        estimates: [Estimate],
        invoices: [Invoice],
        agreements: [RecurringMaintenanceContract]
    ) throws {
        let impact = PricebookReviewQueue.documentImpact(
            for: item,
            estimates: estimates,
            invoices: invoices
        )
        guard impact.totalCount == 0 else {
            throw CatalogItemLifecycleError.pendingDocuments(impact)
        }

        let dependentPackages = catalogItems.filter { candidate in
            candidate.id != item.id &&
            candidate.isAvailableForNewWork &&
            candidate.assemblyDefinition?.components.contains(where: { $0.itemID == item.id }) == true
        }
        guard dependentPackages.isEmpty else {
            throw CatalogItemLifecycleError.activeAssemblyDependencies(
                dependentPackages.map(\.name).sorted()
            )
        }

        let dependentAgreements = agreements.filter { agreement in
            agreement.billingCatalogItemID == item.id &&
            agreement.active &&
            agreement.lifecycleStatus != .cancelled &&
            agreement.lifecycleStatus != .declined
        }
        guard dependentAgreements.isEmpty else {
            throw CatalogItemLifecycleError.activeAgreementDependencies(
                dependentAgreements.map { "\($0.customer?.name ?? "Customer unavailable") • \($0.displayName)" }.sorted()
            )
        }
    }
}

enum PricebookReviewPublication {
    static func matchingRemoteItem(
        for localItem: Item,
        in remoteItems: [QuickBooksItem]
    ) throws -> QuickBooksItem? {
        let normalizedName = normalize(localItem.name)
        let normalizedSKU = normalize(localItem.sku ?? "")
        let candidates = remoteItems.filter { remote in
            normalize(remote.Name) == normalizedName ||
                (!normalizedSKU.isEmpty && normalize(remote.Sku ?? "") == normalizedSKU)
        }
        guard candidates.count <= 1 else {
            throw PricebookReviewPublicationError.ambiguousRemoteMatch(localItem.name)
        }
        guard let match = candidates.first else { return nil }
        guard normalize(match.Name) == normalizedName,
              normalize(match.Sku ?? "") == normalizedSKU,
              normalize(match.ItemType ?? "") == normalize(localItem.itemType.rawValue) else {
            throw PricebookReviewPublicationError.conflictingRemoteMatch(localItem.name)
        }
        return match
    }

    static func linkedRemoteItem(
        for localItem: Item,
        in remoteItems: [QuickBooksItem]
    ) throws -> QuickBooksItem {
        let quickBooksID = localItem.quickBooksID?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let candidates = remoteItems.filter { normalize($0.Id) == normalize(quickBooksID) }
        guard candidates.count <= 1 else {
            throw PricebookReviewPublicationError.ambiguousLinkedRemoteItem(quickBooksID)
        }
        guard let linkedItem = candidates.first, !quickBooksID.isEmpty else {
            throw PricebookReviewPublicationError.missingLinkedRemoteItem(
                name: localItem.name,
                quickBooksID: quickBooksID.isEmpty ? "unassigned" : quickBooksID
            )
        }
        return linkedItem
    }

    @discardableResult
    static func linkApprovedItem(
        _ localItem: Item,
        to remoteItem: QuickBooksItem,
        at date: Date = Date()
    ) -> ApprovedPricebookLinkOutcome {
        localItem.quickBooksID = remoteItem.Id.trimmingCharacters(in: .whitespacesAndNewlines)
        localItem.quickBooksLastSyncedAt = date
        localItem.timestamp = date
        localItem.quickBooksCatalogDetailsJSON = QuickBooksCatalogJSON.encode(QuickBooksCatalogDetails(remoteItem))
        let differences = QuickBooksCatalogReconciliation.differences(
            localItem: localItem,
            remoteItem: remoteItem
        )
        guard !differences.isEmpty else {
            QuickBooksCatalogSnapshotApplication.apply(remoteItem, to: localItem, at: date)
            return .synchronized
        }
        localItem.quickBooksSyncStatus = "pending_update"
        localItem.quickBooksSyncDetail = "Pricebook approval is saved locally. Review \(differences.count) linked QuickBooks difference\(differences.count == 1 ? "" : "s") before choosing which version to publish."
        return .reconciliationRequired(differenceCount: differences.count)
    }

    private static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

struct PricebookReviewDocumentImpact: Equatable {
    let estimateCount: Int
    let invoiceCount: Int

    var totalCount: Int {
        estimateCount + invoiceCount
    }

    var summary: String {
        guard totalCount > 0 else {
            return "Not currently required by an estimate or invoice waiting for QuickBooks."
        }
        let estimateSummary = estimateCount == 0
            ? nil
            : "\(estimateCount) \(estimateCount == 1 ? "estimate" : "estimates")"
        let invoiceSummary = invoiceCount == 0
            ? nil
            : "\(invoiceCount) \(invoiceCount == 1 ? "invoice" : "invoices")"
        return "Required by \([estimateSummary, invoiceSummary].compactMap { $0 }.joined(separator: " and ")) waiting for QuickBooks."
    }

    var publicationNextStep: String? {
        guard totalCount > 0 else { return nil }
        let estimateSummary = estimateCount == 0
            ? nil
            : "\(estimateCount) \(estimateCount == 1 ? "estimate" : "estimates")"
        let invoiceSummary = invoiceCount == 0
            ? nil
            : "\(invoiceCount) \(invoiceCount == 1 ? "invoice" : "invoices")"
        return "Review \([estimateSummary, invoiceSummary].compactMap { $0 }.joined(separator: " and ")) waiting for QuickBooks."
    }
}

enum PricebookReviewQueue {
    static func queuedItems(
        from items: [Item],
        estimates: [Estimate],
        invoices: [Invoice]
    ) -> [Item] {
        items
            .filter(\.requiresPricebookReview)
            .sorted { lhs, rhs in
                let lhsImpact = documentImpact(for: lhs, estimates: estimates, invoices: invoices)
                let rhsImpact = documentImpact(for: rhs, estimates: estimates, invoices: invoices)
                if lhsImpact.totalCount != rhsImpact.totalCount {
                    return lhsImpact.totalCount > rhsImpact.totalCount
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    static func documentImpact(
        for item: Item,
        estimates: [Estimate],
        invoices: [Invoice]
    ) -> PricebookReviewDocumentImpact {
        let closedEstimateStatuses = Set(["rejected", "invoiced", "not-selected"])
        let estimateCount = estimates.filter { estimate in
            estimate.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false &&
            !closedEstimateStatuses.contains(estimate.status.lowercased()) &&
            references(item, snapshotJSON: estimate.catalogSnapshotJSON)
        }.count
        let invoiceCount = invoices.filter { invoice in
            invoice.quickBooksSyncState != "synced" &&
            references(item, snapshotJSON: invoice.catalogSnapshotJSON)
        }.count
        return PricebookReviewDocumentImpact(
            estimateCount: estimateCount,
            invoiceCount: invoiceCount
        )
    }

    private static func references(_ item: Item, snapshotJSON: String?) -> Bool {
        CatalogLineItemSnapshot.decoded(from: snapshotJSON)
            .contains { snapshot in
                snapshot.catalogItemID == item.id ||
                snapshot.soldLeaves.contains(where: { $0.catalogItemID == item.id }) ||
                snapshot.assembly?.components.contains(where: { $0.itemID == item.id }) == true
            }
    }
}

enum QuickBooksCatalogPublicationRecovery {
    static func queuedItems(from items: [Item]) -> [Item] {
        items
            .filter { item in
                !item.requiresPricebookReview &&
                !item.isCatalogArchived &&
                item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false &&
                item.quickBooksCatalogSyncState != "synced" &&
                !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            .sorted { lhs, rhs in
                if lhs.needsQuickBooksAttention != rhs.needsQuickBooksAttention {
                    return lhs.needsQuickBooksAttention
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }
}

struct QuickBooksCatalogFieldDifference: Identifiable, Equatable {
    let field: String
    let gunnAireValue: String
    let quickBooksValue: String

    var id: String { field }
}

struct QuickBooksCatalogReconciliationEntry: Identifiable {
    let localItem: Item
    let remoteItem: QuickBooksItem
    let differences: [QuickBooksCatalogFieldDifference]

    var id: UUID { localItem.id }
}

enum QuickBooksCatalogReconciliationError: LocalizedError, Equatable {
    case identifierMismatch
    case missingSyncToken
    case invalidName
    case invalidAmount
    case itemTypeConflict(local: String, quickBooks: String)
    case preferredVendorRemovalUnsupported

    var errorDescription: String? {
        switch self {
        case .identifierMismatch:
            "The GunnAire item is not linked to this QuickBooks catalog record. Refresh and review the mapping before publishing."
        case .missingSyncToken:
            "QuickBooks did not return the current catalog SyncToken. Refresh accounting data before publishing so a newer change is not overwritten."
        case .invalidName:
            "Enter a catalog name between 1 and 100 characters before publishing."
        case .invalidAmount:
            "Sales price and purchase cost must be finite values of zero or more."
        case .itemTypeConflict(let local, let quickBooks):
            "QuickBooks item type is \(quickBooks), while GunnAire is \(local). Use the QuickBooks version or create a new item instead of changing an accounting item type."
        case .preferredVendorRemovalUnsupported:
            "This change would remove the QuickBooks preferred vendor. Choose a replacement vendor or use the QuickBooks version."
        }
    }
}

enum QuickBooksCatalogReconciliation {
    static func entries(
        localItems: [Item],
        remoteItems: [QuickBooksItem]
    ) -> [QuickBooksCatalogReconciliationEntry] {
        let conflictedLocalItemIDs = Set(
            QuickBooksCatalogMappingIntegrity.conflicts(in: localItems)
                .flatMap(\.localItems)
                .map(\.id)
        )
        let remoteByID = Dictionary(
            remoteItems.map { (normalized($0.Id), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return localItems.compactMap { localItem in
            guard !conflictedLocalItemIDs.contains(localItem.id),
                  localItem.hasPendingQuickBooksCatalogUpdate,
                  let quickBooksID = localItem.quickBooksID,
                  let remoteItem = remoteByID[normalized(quickBooksID)] else { return nil }
            let itemDifferences = differences(localItem: localItem, remoteItem: remoteItem)
            guard !itemDifferences.isEmpty else { return nil }
            return QuickBooksCatalogReconciliationEntry(
                localItem: localItem,
                remoteItem: remoteItem,
                differences: itemDifferences
            )
        }
        .sorted { lhs, rhs in
            if lhs.localItem.needsQuickBooksAttention != rhs.localItem.needsQuickBooksAttention {
                return lhs.localItem.needsQuickBooksAttention
            }
            return lhs.localItem.name.localizedCaseInsensitiveCompare(rhs.localItem.name) == .orderedAscending
        }
    }

    static func differences(
        localItem: Item,
        remoteItem: QuickBooksItem
    ) -> [QuickBooksCatalogFieldDifference] {
        var result: [QuickBooksCatalogFieldDifference] = []
        appendTextDifference("Name", localItem.name, remoteItem.Name, to: &result)
        appendTextDifference("Type", localItem.itemType.rawValue, remoteItem.ItemType, to: &result)
        appendTextDifference("Description", localItem.itemDescription, remoteItem.Description, to: &result)
        appendTextDifference("SKU", localItem.sku, remoteItem.Sku, to: &result)
        appendMoneyDifference("Sales price", localItem.unitPrice, remoteItem.UnitPrice ?? 0, to: &result)
        appendMoneyDifference("Purchase cost", localItem.purchaseCost ?? 0, remoteItem.PurchaseCost ?? 0, to: &result)
        if localItem.isTaxable != (remoteItem.Taxable ?? false) {
            result.append(
                QuickBooksCatalogFieldDifference(
                    field: "Tax treatment",
                    gunnAireValue: localItem.isTaxable ? "Taxable" : "Non-taxable",
                    quickBooksValue: (remoteItem.Taxable ?? false) ? "Taxable" : "Non-taxable"
                )
            )
        }
        if localItem.isAvailableForNewWork != (remoteItem.Active ?? true) {
            result.append(
                QuickBooksCatalogFieldDifference(
                    field: "Availability",
                    gunnAireValue: localItem.isAvailableForNewWork ? "Active" : "Archived",
                    quickBooksValue: (remoteItem.Active ?? true) ? "Active" : "Inactive"
                )
            )
        }
        appendTextDifference("Purchase description", localItem.purchaseDescription, remoteItem.PurchaseDesc, to: &result)

        let localVendorID = normalized(localItem.preferredVendorQuickBooksID ?? "")
        let remoteVendorID = normalized(remoteItem.PrefVendorRef?.value ?? "")
        if localVendorID != remoteVendorID {
            result.append(
                QuickBooksCatalogFieldDifference(
                    field: "Preferred vendor",
                    gunnAireValue: display(localItem.preferredVendorName ?? localItem.preferredVendorQuickBooksID),
                    quickBooksValue: display(remoteItem.PrefVendorRef?.displayName ?? remoteItem.PrefVendorRef?.value)
                )
            )
        }
        return result
    }

    static func updatePayload(
        localItem: Item,
        currentRemoteItem: QuickBooksItem
    ) throws -> QuickBooksItemUpdate {
        guard localItem.itemType.isDirectSalesItem else { throw QuickBooksInventoryError.unsupportedType }
        if localItem.itemType == .inventory {
            try QuickBooksCatalogDetails(currentRemoteItem).validateInventory()
            guard localItem.isAvailableForNewWork == (currentRemoteItem.Active ?? true) else {
                throw QuickBooksInventoryError.lifecycleReview
            }
        }
        guard normalized(localItem.quickBooksID ?? "") == normalized(currentRemoteItem.Id) else {
            throw QuickBooksCatalogReconciliationError.identifierMismatch
        }
        guard let syncToken = currentRemoteItem.SyncToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !syncToken.isEmpty else {
            throw QuickBooksCatalogReconciliationError.missingSyncToken
        }
        let name = localItem.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100 else {
            throw QuickBooksCatalogReconciliationError.invalidName
        }
        let purchaseCost = localItem.purchaseCost ?? 0
        guard localItem.unitPrice.isFinite, localItem.unitPrice >= 0,
              purchaseCost.isFinite, purchaseCost >= 0 else {
            throw QuickBooksCatalogReconciliationError.invalidAmount
        }
        let remoteType = currentRemoteItem.ItemType ?? localItem.itemType.rawValue
        guard normalized(remoteType) == normalized(localItem.itemType.rawValue) else {
            throw QuickBooksCatalogReconciliationError.itemTypeConflict(
                local: localItem.itemType.rawValue,
                quickBooks: remoteType
            )
        }
        let localVendorID = localItem.preferredVendorQuickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if localVendorID?.isEmpty != false,
           currentRemoteItem.PrefVendorRef?.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            throw QuickBooksCatalogReconciliationError.preferredVendorRemovalUnsupported
        }
        return QuickBooksItemUpdate(
            Id: currentRemoteItem.Id,
            SyncToken: syncToken,
            Name: name,
            Description: trimmed(localItem.itemDescription),
            Sku: trimmed(localItem.sku),
            PurchaseDesc: trimmed(localItem.purchaseDescription),
            UnitPrice: localItem.unitPrice,
            PurchaseCost: purchaseCost,
            Taxable: localItem.isTaxable,
            PrefVendorRef: localVendorID.flatMap { id in
                id.isEmpty ? nil : QuickBooksReference(value: id, name: localItem.preferredVendorName)
            },
            Active: localItem.isAvailableForNewWork,
            ItemType: localItem.itemType.rawValue
        )
    }

    static func canPublish(localItem: Item, currentRemoteItem: QuickBooksItem) -> Bool {
        (try? updatePayload(localItem: localItem, currentRemoteItem: currentRemoteItem)) != nil
    }

    private static func appendTextDifference(
        _ field: String,
        _ local: String?,
        _ remote: String?,
        to result: inout [QuickBooksCatalogFieldDifference]
    ) {
        let localValue = trimmed(local)
        let remoteValue = trimmed(remote)
        guard localValue != remoteValue else { return }
        result.append(
            QuickBooksCatalogFieldDifference(
                field: field,
                gunnAireValue: display(localValue),
                quickBooksValue: display(remoteValue)
            )
        )
    }

    private static func appendMoneyDifference(
        _ field: String,
        _ local: Double,
        _ remote: Double,
        to result: inout [QuickBooksCatalogFieldDifference]
    ) {
        guard abs(local - remote) >= 0.005 else { return }
        result.append(
            QuickBooksCatalogFieldDifference(
                field: field,
                gunnAireValue: local.formatted(.currency(code: "USD")),
                quickBooksValue: remote.formatted(.currency(code: "USD"))
            )
        )
    }

    private static func trimmed(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func display(_ value: String?) -> String {
        let value = trimmed(value)
        return value.isEmpty ? "None" : value
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// The subset of a GunnAire pricebook item that is represented by the
/// QuickBooks Item API. GunnAire-only service-package metadata is deliberately
/// excluded so editing a package does not manufacture a pending accounting
/// change when every QuickBooks field is unchanged.
struct QuickBooksCatalogAccountingSnapshot: Equatable {
    let name: String
    let itemType: CatalogItemType
    let itemDescription: String
    let sku: String
    let unitPrice: Double
    let purchaseCost: Double
    let isTaxable: Bool
    let purchaseDescription: String
    let preferredVendorQuickBooksID: String
    let isActive: Bool

    init(item: Item) {
        self.init(
            name: item.name,
            itemType: item.itemType,
            itemDescription: item.itemDescription,
            sku: item.sku,
            unitPrice: item.unitPrice,
            purchaseCost: item.purchaseCost,
            isTaxable: item.isTaxable,
            purchaseDescription: item.purchaseDescription,
            preferredVendorQuickBooksID: item.preferredVendorQuickBooksID,
            isActive: item.isAvailableForNewWork
        )
    }

    init(
        name: String,
        itemType: CatalogItemType,
        itemDescription: String?,
        sku: String?,
        unitPrice: Double,
        purchaseCost: Double?,
        isTaxable: Bool,
        purchaseDescription: String?,
        preferredVendorQuickBooksID: String?,
        isActive: Bool = true
    ) {
        self.name = Self.trimmed(name)
        self.itemType = itemType
        self.itemDescription = Self.trimmed(itemDescription)
        self.sku = Self.trimmed(sku)
        self.unitPrice = unitPrice
        self.purchaseCost = purchaseCost ?? 0
        self.isTaxable = isTaxable
        self.purchaseDescription = Self.trimmed(purchaseDescription)
        self.preferredVendorQuickBooksID = Self.trimmed(preferredVendorQuickBooksID).lowercased()
        self.isActive = isActive
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name &&
        lhs.itemType == rhs.itemType &&
        lhs.itemDescription == rhs.itemDescription &&
        lhs.sku == rhs.sku &&
        abs(lhs.unitPrice - rhs.unitPrice) < 0.005 &&
        abs(lhs.purchaseCost - rhs.purchaseCost) < 0.005 &&
        lhs.isTaxable == rhs.isTaxable &&
        lhs.purchaseDescription == rhs.purchaseDescription &&
        lhs.preferredVendorQuickBooksID == rhs.preferredVendorQuickBooksID &&
        lhs.isActive == rhs.isActive
    }

    private static func trimmed(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

enum QuickBooksCatalogStagingPolicy {
    static func requiresQuickBooksStaging(
        current item: Item,
        proposed: QuickBooksCatalogAccountingSnapshot
    ) -> Bool {
        guard item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return true
        }
        return QuickBooksCatalogAccountingSnapshot(item: item) != proposed
    }
}

enum QuickBooksCatalogLocalCreationPolicy {
    static func makeItem(
        id: UUID = UUID(),
        name: String,
        itemType: CatalogItemType,
        sku: String?,
        unitPrice: Double,
        purchaseCost: Double?,
        isTaxable: Bool,
        itemDescription: String?,
        purchaseDescription: String?,
        preferredVendor: QuickBooksReference?,
        actorEmail: String?,
        createdAt: Date = Date()
    ) -> Item {
        Item(
            id: id,
            quickBooksSyncStatus: "pending",
            quickBooksSyncDetail: "Saved locally; QuickBooks catalog publication is pending.",
            pricebookReviewStatus: .approved,
            pricebookCreatedByEmail: actorEmail,
            pricebookReviewedByEmail: actorEmail,
            pricebookReviewedAt: createdAt,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            itemType: itemType,
            unitPrice: unitPrice,
            purchaseCost: purchaseCost,
            isTaxable: isTaxable,
            itemDescription: itemDescription,
            sku: sku,
            preferredVendorName: preferredVendor?.name,
            preferredVendorQuickBooksID: preferredVendor?.value,
            purchaseDescription: purchaseDescription,
            createdAt: createdAt
        )
    }
}

enum QuickBooksTrackedPaymentPolicy {
    static func linkedLocalInvoice(
        for quickBooksInvoice: QuickBooksInvoice,
        in localInvoices: [Invoice]
    ) -> Invoice? {
        let quickBooksID = QuickBooksBillingIdentity.identifier(quickBooksInvoice.Id)
        let matches = localInvoices.filter {
            quickBooksID != nil && QuickBooksBillingIdentity.identifier($0.quickBooksID) == quickBooksID
        }
        guard matches.count == 1, let invoice = matches.first,
              invoice.quickBooksIdentityReviewMessage == nil,
              QuickBooksBillingIdentity.customerMatches(invoice.customer, reference: quickBooksInvoice.CustomerRef) else { return nil }
        if let lineageID = QuickBooksInvoiceLineage.localInvoiceID(from: quickBooksInvoice.PrivateNote),
           lineageID != invoice.id { return nil }
        return invoice
    }
}

struct QuickBooksManagementView: View {
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var quickBooksDataAPI = QuickBooksDataAPI.shared
    @ObservedObject private var accountingConfigurationStore = QuickBooksAccountingConfigurationStore.shared
    @State private var estimateSyncGate = QuickBooksSelectedItemCaptureGate()
    @Query(sort: \ServiceCall.scheduledDate, order: .reverse) private var serviceCalls: [ServiceCall]
    @Query(sort: \Customer.name, order: .forward) private var localCustomers: [Customer]
    @Query(sort: \Vendor.name, order: .forward) private var localVendors: [Vendor]
    @Query(sort: \Item.name, order: .forward) private var localCatalogItems: [Item]
    @Query(sort: \Estimate.createdAt, order: .reverse) private var localEstimates: [Estimate]
    @Query(sort: \Invoice.createdAt, order: .reverse) private var localInvoices: [Invoice]
    @Query(sort: \Payment.date, order: .reverse) private var localPayments: [Payment]
    @Query(sort: \RecurringMaintenanceContract.nextDate, order: .forward) private var localMaintenanceAgreements: [RecurringMaintenanceContract]
    @Query(sort: \AppUser.email, order: .forward) private var users: [AppUser]
    private let liveAPI = QuickBooksAPI.shared

    @State private var customers: [QuickBooksCustomer] = []
    @State private var items: [QuickBooksItem] = []
    @State private var accounts: [QuickBooksAccount] = []
    @State private var estimates: [QuickBooksEstimate] = []
    @State private var invoices: [QuickBooksInvoice] = []
    @State private var bills: [QuickBooksBill] = []
    @State private var vendorCredits: [QuickBooksVendorCredit] = []
    @State private var purchases: [QuickBooksPurchase] = []
    @State private var vendors: [QuickBooksVendor] = []
    @State private var payments: [QuickBooksPayment] = []
    @State private var salesReceipts: [QuickBooksSalesReceipt] = []
    @State private var deposits: [QuickBooksDeposit] = []
    @State private var paymentMethods: [QuickBooksPaymentMethod] = []
    @State private var storedCards: [QuickBooksPaymentsCardRecord] = []
    @State private var paymentReceipts: [String: QuickBooksPaymentsPaymentReceipt] = [:]

    @State private var showingNewCustomerSheet = false
    @State private var showingNewCatalogItemSheet = false
    @State private var showingNewEstimateSheet = false
    @State private var showingNewInvoiceSheet = false
    @State private var showingNewSalesReceiptSheet = false
    @State private var showingNewBillSheet = false
    @State private var showingNewPurchaseSheet = false
    @State private var showingNewVendorSheet = false
    @State private var showingNewPaymentSheet = false
    @State private var showingProcessCardPaymentSheet = false
    @State private var showingRefundPaymentSheet = false
    @State private var showingStoreCardSheet = false
    @State private var showingAccountingMappingSheet = false
    @State private var newlyCreatedLocalVendors: [Vendor] = []

    @State private var isLoading = false
    @State private var syncLifecycle = QuickBooksSyncLifecycle()
    @State private var resourceSyncTask: Task<Void, Never>?
    @State private var statusMessage = "Connect QuickBooks in Settings to start live sync."
    @State private var actionMessage: String?
    @State private var syncResourceStatuses: [QuickBooksSyncResourceStatus] = Self.defaultSyncResourceStatuses
    /// True once this app session derived and saved the accounting mappings
    /// from QuickBooks usage, so the Overview can say where they came from.
    @State private var accountingDefaultsSetAutomatically = false
    @State private var lastChangeHistoryFailure: QuickBooksChangeHistoryFailure?
    @State private var lastSuccessfulSyncAt: Date?
    @State private var lastSyncStartedAt: Date?
    @State private var activeEmailEstimateID: String?
    @State private var activeEmailInvoiceID: String?
    @State private var activeLocalEstimatePublicationID: UUID?
    @State private var activeLocalInvoicePublicationID: UUID?
    @State private var billingPublicationLifecycles: [String: QuickBooksSyncLifecycle] = [:]
    @State private var activePricebookReviewID: UUID?
    @State private var activeCatalogPublicationID: UUID?
    @State private var activeCatalogReconciliationID: UUID?
    @State private var catalogLifecycle = QuickBooksSyncLifecycle()
    @State private var catalogTask: Task<Void, Never>?
    @State private var catalogConfirmationWorkflow: WorkspaceProviderOperation?
    @State private var catalogSnapshotWorkflow: QuickBooksDataAPI.CapturedWorkspaceWorkflow?
    @State private var catalogComparedItems: [QuickBooksItem] = []
    @State private var catalogVisit = UUID()
    @State private var catalogVisible = false
    @State private var catalogPublicationConfirmation: QuickBooksCatalogPublicationConfirmation?
    @State private var catalogMappingResolutionCandidateID: UUID?
    @State private var catalogItemBeingEdited: Item?
    @State private var catalogPublicationBeingReviewed: Item?
    @State private var paymentToRefund: Payment?
    @State private var quickBooksReconnectRequired = false
    @State private var showCustomersList = false
    @State private var showCompanyPricebook = false
    @State private var showCatalogList = false
    @State private var showEstimatePublicationQueue = false
    @State private var showInvoicePublicationQueue = false
    @State private var showCatalogPublicationQueue = false
    @State private var showCatalogReconciliationQueue = false
    @State private var showArchivedCatalogItems = false
    @State private var showEstimatesList = false
    @State private var showInvoicesList = false
    @State private var customerSearchText = ""
    @State private var companyPricebookSearchText = ""
    @State private var catalogSearchText = ""
    @State private var estimateSearchText = ""
    @State private var invoiceSearchText = ""
    @State private var selectedWorkspace: QuickBooksManagementWorkspace = .overview
    @State private var quickBooksWebhookEvents: [BackendQuickBooksWebhookEvent] = []
    @State private var isLoadingWebhookEvents = false
    @State private var webhookStatusMessage: String?
    @State private var showWebhookEventDetails = false

    private var isAuthenticated: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTestForceQuickBooksConnected") {
            return true
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTestForceQuickBooksDisconnected") {
            return false
        }
        #endif
        return quickBooksDataAPI.isAuthenticated
    }

    #if DEBUG
    private var linkedPricebookReviewFixtureRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestSeedLinkedPricebookReview")
    }

    private var catalogReconciliationFixtureRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestSeedCatalogReconciliation") ||
        ProcessInfo.processInfo.arguments.contains("-uiTestSeedCatalogMappingConflict") ||
        linkedPricebookReviewFixtureRequested
    }

    private var catalogComparisonUnavailableFixtureRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestCatalogComparisonUnavailable")
    }

    private var accountingMappingFixtureRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestSeedQBOAccountingMappings")
    }

    private static let accountingMappingFixtureRealmID = "9341455327810551"

    private static var accountingMappingFixtureItems: [QuickBooksItem] {
        let data = Data(#"[{"Id":"1","Name":"HVAC Service","Type":"Service","Active":true,"IncomeAccountRef":{"value":"79","name":"Service Income"}}]"#.utf8)
        return (try? JSONDecoder().decode([QuickBooksItem].self, from: data)) ?? []
    }

    private static var accountingMappingFixtureAccounts: [QuickBooksAccount] {
        let data = Data(#"[{"Id":"79","Name":"Service Income","FullyQualifiedName":"Service Income","AccountType":"Income","Active":true},{"Id":"80","Name":"HVAC Materials","FullyQualifiedName":"HVAC Materials","AccountType":"Cost of Goods Sold","Active":true},{"Id":"33","Name":"Accounts Payable","FullyQualifiedName":"Accounts Payable","AccountType":"Accounts Payable","Active":true},{"Id":"35","Name":"Operating Checking","FullyQualifiedName":"Operating Checking","AccountType":"Bank","Active":true},{"Id":"36","Name":"Company Card","FullyQualifiedName":"Company Card","AccountType":"Credit Card","Active":true}]"#.utf8)
        return (try? JSONDecoder().decode([QuickBooksAccount].self, from: data)) ?? []
    }

    private static var accountingMappingFixtureConfiguration: BackendQuickBooksAccountingConfiguration {
        BackendQuickBooksAccountingConfiguration(
            realmID: accountingMappingFixtureRealmID,
            environment: Config.QuickBooks.environment,
            defaultSalesItemRef: "1",
            defaultSalesItemName: "HVAC Service",
            defaultSalesItemType: "Service",
            defaultIncomeAccountRef: "79",
            defaultIncomeAccountName: "Service Income",
            defaultIncomeAccountType: "Income",
            defaultExpenseAccountRef: "80",
            defaultExpenseAccountName: "HVAC Materials",
            defaultExpenseAccountType: "Cost of Goods Sold",
            defaultAPAccountRef: "33",
            defaultAPAccountName: "Accounts Payable",
            defaultAPAccountType: "Accounts Payable",
            defaultBankAccountRef: "35",
            defaultBankAccountName: "Operating Checking",
            defaultBankAccountType: "Bank",
            defaultCreditCardAccountRef: "36",
            defaultCreditCardAccountName: "Company Card",
            defaultCreditCardAccountType: "Credit Card",
            updatedAt: "2026-08-28T00:00:00Z",
            updatedBy: "admin@gunnaire.com"
        )
    }

    private static var catalogReconciliationFixtureItems: [QuickBooksItem] {
        let data = Data(#"{"Id":"QBO-UI-CATALOG-RECONCILE","SyncToken":"12","Name":"HVAC Diagnostic Service","Type":"Service","Description":"Diagnostic visit and system evaluation","UnitPrice":189,"PurchaseCost":42,"Taxable":false,"Active":true}"#.utf8)
        return (try? JSONDecoder().decode(QuickBooksItem.self, from: data)).map { [$0] } ?? []
    }

    private static var linkedPricebookReviewFixtureItems: [QuickBooksItem] {
        let data = Data(#"{"Id":"QBO-UI-PRICEBOOK-REVIEW","SyncToken":"4","Name":"HVAC Diagnostic Service","Type":"Service","Description":"Diagnostic visit and system evaluation","UnitPrice":239,"PurchaseCost":42,"Taxable":false,"Active":true}"#.utf8)
        return (try? JSONDecoder().decode(QuickBooksItem.self, from: data)).map { [$0] } ?? []
    }
    #endif

    private var quickBooksPaymentsEnabled: Bool {
        quickBooksDataAPI.canUseQuickBooksPaymentsAPI
    }

    private var customersWithStoredPaymentMethods: [Customer] {
        localCustomers
            .filter { !$0.activeStoredPaymentMethods.isEmpty }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var linkedStoredPaymentMethodCount: Int {
        customersWithStoredPaymentMethods.reduce(0) { $0 + $1.activeStoredPaymentMethods.count }
    }

    private var quickBooksPaymentsUnavailableMessage: String {
        if let diagnostic = quickBooksDataAPI.paymentsAuthorizationDiagnostic {
            return diagnostic
        }
        return Config.QuickBooks.enablePaymentsScope
            ? "QuickBooks Payments is not authorized for this connection yet."
            : "Enable the QuickBooks Payments scope before using live payment endpoints."
    }

    private var quickBooksConfigReady: Bool {
        quickBooksDataAPI.canStartOAuthFlow
    }

    private var accountingConfigurationRealmID: String? {
        #if DEBUG
        if accountingMappingFixtureRequested { return Self.accountingMappingFixtureRealmID }
        #endif
        return quickBooksDataAPI.realmID
    }

    private var accountingConfiguration: BackendQuickBooksAccountingConfiguration? {
        guard let configuration = accountingConfigurationStore.configuration,
              configuration.matches(
                realmID: accountingConfigurationRealmID,
                environment: quickBooksDataAPI.currentEnvironment
              ) else { return nil }
        return configuration
    }

    /// Same role decision as the rest of the app: the verified server user
    /// and the local replica must agree on the Admin role.
    private var isAdminUser: Bool {
        AppAccess.activeRole(email: AppIdentity.currentEmail, users: users) == .admin
    }

    private var quickBooksConfigurationWarnings: [String] {
        var warnings = Config.QuickBooks.configurationWarnings
        if let diagnostic = quickBooksDataAPI.scopeReauthorizationDiagnostic {
            warnings.append(diagnostic)
        } else if Config.QuickBooks.enablePaymentsScope,
                  quickBooksDataAPI.isAuthenticated,
                  !quickBooksDataAPI.savedSessionIncludesPaymentsScope {
            warnings.append("QuickBooks Payments features are enabled. Reconnect QuickBooks so Intuit can authorize the \(Config.QuickBooks.paymentsScope) scope for this company.")
        }
        return warnings
    }

    private var totalInvoiceAmount: Double {
        invoices.reduce(0) { $0 + $1.TotalAmt }
    }

    private var totalEstimateAmount: Double {
        estimates.reduce(0) { $0 + $1.TotalAmt }
    }

    private var totalBillAmount: Double {
        bills.reduce(0) { $0 + $1.TotalAmt }
    }

    private var totalVendorCreditAmount: Double {
        vendorCredits.reduce(0) { $0 + $1.TotalAmt }
    }

    private var totalPurchaseAmount: Double {
        purchases.reduce(0) { $0 + $1.TotalAmt }
    }

    private var totalPaymentAmount: Double {
        payments.reduce(0) { $0 + $1.TotalAmt }
    }

    private var totalSalesReceiptAmount: Double {
        salesReceipts.reduce(0) { $0 + $1.TotalAmt }
    }

    private var totalDepositAmount: Double {
        deposits.reduce(0) { $0 + $1.TotalAmt }
    }

    private var hasQuickBooksCardMethod: Bool {
        paymentMethods.contains { $0.Name.caseInsensitiveCompare("QuickBooks Card") == .orderedSame }
    }

    private var hasQuickBooksACHMethod: Bool {
        paymentMethods.contains { $0.Name.caseInsensitiveCompare("QuickBooks ACH") == .orderedSame }
    }

    private var quickBooksChargePayments: [Payment] {
        localPayments.filter { $0.quickBooksChargeID?.isEmpty == false }
    }

    private var quickBooksChargeCount: Int {
        quickBooksChargePayments.lazy.filter { !$0.isRefund }.count
    }

    private var quickBooksRefundCount: Int {
        quickBooksChargePayments.lazy.filter(\.isRefund).count
    }

    private var collectibleQuickBooksInvoices: [QuickBooksInvoice] {
        invoices.filter { quickBooksInvoice in
            guard outstandingQuickBooksBalance(for: quickBooksInvoice) > 0,
                  let localInvoice = localInvoice(for: quickBooksInvoice) else {
                return false
            }
            return localOutstandingBalance(for: localInvoice) > 0
        }
    }

    private var collectibleLocalInvoices: [Invoice] {
        localInvoices.filter { localOutstandingBalance(for: $0) > 0 }
    }

    private var localInvoicePublicationQueue: [Invoice] {
        QuickBooksInvoicePublicationRecovery.queuedInvoices(from: localInvoices)
    }

    private var localEstimatePublicationQueue: [Estimate] {
        QuickBooksEstimatePublicationRecovery.queuedEstimates(from: localEstimates)
    }

    private var convertedEstimateReviewQueue: [Estimate] {
        QuickBooksEstimatePublicationRecovery.convertedEstimatesNeedingReview(from: localEstimates)
    }

    private var locallyKnownVendors: [Vendor] {
        let queriedIDs = Set(localVendors.map(\.id))
        let sameSessionVendors = newlyCreatedLocalVendors.filter { !queriedIDs.contains($0.id) }
        return localVendors + sameSessionVendors
    }

    private var localVendorPublicationQueue: [Vendor] {
        QuickBooksVendorPublicationRecovery.queuedVendors(from: locallyKnownVendors)
    }

    private var pendingPricebookReviewItems: [Item] {
        PricebookReviewQueue.queuedItems(
            from: localCatalogItems,
            estimates: localEstimates,
            invoices: localInvoices
        )
    }

    private var localCatalogPublicationQueue: [Item] {
        QuickBooksCatalogPublicationRecovery.queuedItems(from: localCatalogItems)
    }

    private var archivedCatalogItems: [Item] {
        localCatalogItems
            .filter(\.isCatalogArchived)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var activeCompanyPricebookItems: [Item] {
        CompanyPricebookPresentation.activeItems(from: localCatalogItems, matching: "")
    }

    private var filteredCompanyPricebookItems: [Item] {
        CompanyPricebookPresentation.activeItems(
            from: localCatalogItems,
            matching: companyPricebookSearchText
        )
    }

    private var catalogReconciliationEntries: [QuickBooksCatalogReconciliationEntry] {
        QuickBooksCatalogReconciliation.entries(
            localItems: localCatalogItems,
            remoteItems: catalogComparedItems
        )
    }

    private var stagedCatalogReconciliationItems: [Item] {
        localCatalogItems
            .filter(\.hasPendingQuickBooksCatalogUpdate)
            .sorted { lhs, rhs in
                if lhs.needsQuickBooksAttention != rhs.needsQuickBooksAttention {
                    return lhs.needsQuickBooksAttention
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    private var catalogItemsAwaitingLiveComparison: [Item] {
        let comparedItemIDs = Set(catalogReconciliationEntries.map { $0.localItem.id })
        return stagedCatalogReconciliationItems.filter { !comparedItemIDs.contains($0.id) }
    }

    private var catalogMappingConflicts: [QuickBooksCatalogMappingConflict] {
        QuickBooksCatalogMappingIntegrity.conflicts(in: localCatalogItems)
    }

    private var selectedCatalogMappingResolution: (conflict: QuickBooksCatalogMappingConflict, item: Item)? {
        guard let catalogMappingResolutionCandidateID else { return nil }
        for conflict in catalogMappingConflicts {
            if let item = conflict.localItems.first(where: { $0.id == catalogMappingResolutionCandidateID }) {
                return (conflict, item)
            }
        }
        return nil
    }

    private var filteredCustomers: [QuickBooksCustomer] {
        filtered(customers, query: customerSearchText) { customer in
            [
                customer.DisplayName,
                customer.PrimaryEmailAddr?.Address,
                customer.PrimaryPhone?.FreeFormNumber
            ]
        }
    }

    private var filteredItems: [QuickBooksItem] {
        filtered(items, query: catalogSearchText) { item in
            [
                item.Name,
                item.Description,
                item.Sku,
                item.PrefVendorRef?.displayName,
                item.ItemType
            ]
        }
    }

    private var filteredEstimates: [QuickBooksEstimate] {
        filtered(estimates, query: estimateSearchText) { estimate in
            [
                estimate.DocNumber,
                estimate.Id,
                estimate.CustomerRef.displayName,
                estimate.EmailStatus
            ]
        }
    }

    private var filteredInvoices: [QuickBooksInvoice] {
        filtered(invoices, query: invoiceSearchText) { invoice in
            [
                invoice.DocNumber,
                invoice.Id,
                invoice.CustomerRef.displayName,
                invoice.EmailStatus
            ]
        }
    }

    private var quickBooksCompanyURL: URL? {
        guard let realmID = quickBooksDataAPI.realmID else { return nil }
        return URL(string: "https://app.qbo.intuit.com/app/homepage?companyId=\(realmID)")
    }

    private var syncFailureCount: Int {
        syncResourceStatuses.filter { $0.state == .failed }.count
    }

    private var syncWarningCount: Int {
        syncResourceStatuses.filter { $0.state == .warning }.count
    }

    private var accountingStatuses: [QuickBooksSyncResourceStatus] {
        syncResourceStatuses.filter { $0.lane == "Accounting" }
    }

    private var paymentStatuses: [QuickBooksSyncResourceStatus] {
        syncResourceStatuses.filter { $0.lane == "Payments" }
    }

    var body: some View {
        ZStack {
            WatermarkBackground()
            NavigationStack {
                Form {
                    Section("QuickBooks Workspace") {
                        Picker("Workspace", selection: $selectedWorkspace) {
                            ForEach(QuickBooksManagementWorkspace.allCases) { workspace in
                                Text(workspace.label).tag(workspace)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("QuickBooksWorkspacePicker")

                        Label(selectedWorkspace.guidance, systemImage: selectedWorkspace.systemImage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if selectedWorkspace == .overview {
                    Section("Connection") {
                        connectionRow(
                            title: "Environment",
                            value: Config.QuickBooks.environment.capitalized
                        )
                        connectionRow(
                            title: "Company Realm",
                            value: quickBooksDataAPI.realmID ?? "Not connected"
                        )
                        connectionRow(
                            title: "Status",
                            value: isAuthenticated ? "Connected" : "Disconnected"
                        )

                        if let quickBooksCompanyURL {
                            Link("Open QuickBooks Online", destination: quickBooksCompanyURL)
                        }

                        if !isAuthenticated {
                            Text("Open Settings and connect QuickBooks before using live sync.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        if !quickBooksConfigReady {
                            Text(
                                isAuthenticated
                                ? "QuickBooks is connected with a saved session. Reconnecting or refreshing requires the configured backend OAuth bridge and `QB_CLIENT_ID` in this app."
                                : "QuickBooks is not ready. Configure `QB_CLIENT_ID`, the HTTPS redirect URI, and the backend OAuth bridge before connecting."
                            )
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }

                        ForEach(quickBooksConfigurationWarnings, id: \.self) { warning in
                            Label(warning, systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }

                        if isAuthenticated, QuickBooksRefreshTokenHealth.isStale() {
                            Label(
                                "This QuickBooks connection hasn't refreshed in a while and may be close to expiring. Reconnect soon to avoid an interruption.",
                                systemImage: "clock.badge.exclamationmark"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("QuickBooksRefreshTokenStaleWarning")
                        }
                    }

                    Section("Accounting Mappings") {
                        NavigationLink {
                            QuickBooksLinkReviewView(context: modelContext)
                        } label: {
                            Label("Review existing QuickBooks links", systemImage: "link")
                        }
                        .accessibilityIdentifier("ExistingQBOLinksLink")
                        Label(
                            accountingConfiguration == nil ? "Setup required" : "Ready for this company",
                            systemImage: accountingConfiguration == nil
                                ? "exclamationmark.triangle.fill"
                                : "checkmark.circle.fill"
                        )
                        .foregroundStyle(accountingConfiguration == nil ? Color.orange : Color.green)
                        .accessibilityIdentifier("QBOAccountingMappingStatus")

                        if accountingConfiguration != nil, accountingDefaultsSetAutomatically {
                            Text("Set automatically from QuickBooks usage - review anytime.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("QBOAccountingMappingAutomaticCaption")
                        }

                        if let accountingConfiguration {
                            LabeledContent(
                                "Sales",
                                value: "\(accountingConfiguration.defaultSalesItemName) → \(accountingConfiguration.defaultIncomeAccountName)"
                            )
                            LabeledContent("Costs", value: accountingConfiguration.defaultExpenseAccountName)
                            LabeledContent("Accounts Payable", value: accountingConfiguration.defaultAPAccountName)
                            LabeledContent(
                                "Purchases",
                                value: "\(accountingConfiguration.defaultBankAccountName) • \(accountingConfiguration.defaultCreditCardAccountName)"
                            )
                        } else {
                            Text("Choose verified QuickBooks defaults before publishing new pricebook items, bills, or purchases. The saved mapping is shared with approved field devices.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            showingAccountingMappingSheet = true
                        } label: {
                            Label(
                                accountingConfiguration == nil ? "Set Up Accounting Mappings" : "Review Accounting Mappings",
                                systemImage: "slider.horizontal.3"
                            )
                        }
                        .disabled(accountingConfigurationRealmID == nil || items.isEmpty || accounts.isEmpty)
                        .accessibilityIdentifier("QBOAccountingMappingsButton")

                        if items.isEmpty || accounts.isEmpty {
                            Text("Sync the QuickBooks catalog and chart of accounts to enable mapping choices.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if let statusMessage = accountingConfigurationStore.statusMessage {
                            Text(statusMessage)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("Sync Health") {
                        connectionRow(
                            title: "Last Successful Sync",
                            value: lastSuccessfulSyncAt?.formatted(date: .abbreviated, time: .shortened) ?? "Not yet"
                        )
                        QuickBooksAutomaticSyncStatusRow()
                        connectionRow(
                            title: "Token Expires",
                            value: quickBooksDataAPI.tokenExpiration?.formatted(date: .abbreviated, time: .shortened) ?? "No active token"
                        )
                        connectionRow(
                            title: "Sync Issues",
                            value: "\(syncFailureCount) failed • \(syncWarningCount) warnings"
                        )
                        connectionRow(
                            title: "QBO Changes",
                            value: isLoadingWebhookEvents
                                ? "Checking…"
                                : "\(quickBooksWebhookEvents.count) pending"
                        )
                        .accessibilityIdentifier("QuickBooksWebhookPendingCount")

                        if !quickBooksWebhookEvents.isEmpty {
                            Label(
                                "QuickBooks changed outside GunnAire. Run a full sync before relying on balances or catalog data.",
                                systemImage: "arrow.triangle.2.circlepath.circle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)

                            Button {
                                syncAllQuickBooksData()
                            } label: {
                                Label("Sync QBO Changes", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(isLoading || !isAuthenticated)
                            .accessibilityIdentifier("QuickBooksWebhookSyncButton")

                            DisclosureGroup("Pending change details", isExpanded: $showWebhookEventDetails) {
                                ForEach(quickBooksWebhookEvents.prefix(8)) { event in
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(event.summary)
                                        Spacer()
                                        Text("ID \(event.entityID)")
                                            .foregroundStyle(.secondary)
                                    }
                                    .font(.caption)
                                }
                                if quickBooksWebhookEvents.count > 8 {
                                    Text("\(quickBooksWebhookEvents.count - 8) additional changes will be included in the next sync.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else if let webhookStatusMessage {
                            Text(webhookStatusMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(quickBooksDataAPI.connectionDiagnosticSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let environmentMismatch = quickBooksDataAPI.environmentMismatchDiagnostic {
                            Label(environmentMismatch, systemImage: "arrow.triangle.2.circlepath.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }

                        if let scopeReauthorization = quickBooksDataAPI.scopeReauthorizationDiagnostic {
                            Label(scopeReauthorization, systemImage: "key.horizontal")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }

                        if let paymentsAuthorization = quickBooksDataAPI.paymentsAuthorizationDiagnostic {
                            Label(paymentsAuthorization, systemImage: "creditcard.trianglebadge.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }

                        if quickBooksReconnectRequired {
                            Label(
                                "Reconnect QuickBooks in Settings with a company admin, then retry sync.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)

                            if let reconnectDetail = quickBooksDataAPI.lastRefreshFailureDetail
                                ?? quickBooksDataAPI.lastAuthorizationFailureDetail {
                                Text(reconnectDetail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if let failure = lastChangeHistoryFailure {
                            Text("Last shared history failure (\(failure.entity ?? "Accounting"), \(failure.at.formatted(date: .omitted, time: .shortened))). \(failure.summary)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("QuickBooksChangeHistoryFailureDetail")
                        }

                        if syncResourceStatuses.contains(where: { $0.state != .idle }) {
                            ForEach(accountingStatuses) { status in
                                syncResourceRow(status)
                            }
                            ForEach(paymentStatuses) { status in
                                syncResourceRow(status)
                            }
                        }
                    }

                    Section("Summary") {
                        summaryRow(title: "Customers", count: customers.count)
                        summaryRow(title: "Catalog Items", count: items.count)
                        summaryRow(title: "Estimates", count: estimates.count, amount: totalEstimateAmount)
                        summaryRow(title: "Invoices", count: invoices.count, amount: totalInvoiceAmount)
                        summaryRow(title: "Bills", count: bills.count, amount: totalBillAmount)
                        summaryRow(title: "Vendor Credits", count: vendorCredits.count, amount: totalVendorCreditAmount)
                        summaryRow(title: "Purchases", count: purchases.count, amount: totalPurchaseAmount)
                        summaryRow(title: "Vendors", count: vendors.count)
                        summaryRow(title: "Payments", count: payments.count, amount: totalPaymentAmount)
                        summaryRow(title: "Sales Receipts", count: salesReceipts.count, amount: totalSalesReceiptAmount)
                        summaryRow(title: "Deposits", count: deposits.count, amount: totalDepositAmount)
                        summaryRow(title: "Payment Methods", count: paymentMethods.count)
                        summaryRow(title: "Stored Cards", count: storedCards.count)
                    }
                    }

                    if selectedWorkspace == .sales {
                    Section(header: Text("Local Estimate Publication").foregroundColor(Color.brandGold)) {
                        if localEstimatePublicationQueue.isEmpty {
                            Label("All open local estimates are linked to QuickBooks.", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Text("Recover or publish open estimates without creating a duplicate after an uncertain QuickBooks response.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            DisclosureGroup(isExpanded: $showEstimatePublicationQueue) {
                                ForEach(localEstimatePublicationQueue) { estimate in
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack(alignment: .firstTextBaseline) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(estimate.customer.name)
                                                    .font(.headline)
                                                Text(estimate.isProposalOption
                                                     ? estimate.proposalOptionDisplayDetail
                                                     : (estimate.lineItemSummary.isEmpty ? "Estimate \(estimate.id.uuidString.prefix(8))" : estimate.lineItemSummary))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(2)
                                            }
                                            Spacer()
                                            Text(estimate.amount, format: .currency(code: "USD"))
                                                .font(.subheadline.weight(.semibold))
                                        }

                                        HStack {
                                            Button(activeLocalEstimatePublicationID == estimate.id ? "Checking QuickBooks..." : "Recover or Publish") {
                                                retryLocalEstimatePublication(estimate)
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .tint(Color.brandGold)
                                            .foregroundStyle(Color.primaryBlack)
                                            // Same gate as the invoice control below: publication
                                            // needs the device's QuickBooks session as well as the
                                            // shared business login.
                                            .disabled(!isAuthenticated || activeLocalEstimatePublicationID != nil)

                                            BillingPublicationReviewLink(document: .estimate(estimate), context: modelContext, availableItems: localCatalogItems)

                                            if let call = localServiceCall(for: estimate) {
                                                Button("Open Job Billing") {
                                                    GunnAireAppIntentRouter.storeInvoiceBuilderRoute(call.id)
                                                }
                                                .buttonStyle(.bordered)
                                            } else {
                                                Button("Open Estimates") {
                                                    GunnAireAppIntentRouter.store(.estimates)
                                                }
                                                .buttonStyle(.bordered)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 3)
                                }
                            } label: {
                                Label(
                                    "Review \(localEstimatePublicationQueue.count) open \(localEstimatePublicationQueue.count == 1 ? "estimate" : "estimates")",
                                    systemImage: "doc.badge.arrow.up"
                                )
                            }
                        }
                    }
                    .accessibilityIdentifier("QuickBooksLocalEstimatePublicationQueue")

                    if !convertedEstimateReviewQueue.isEmpty {
                        Section(header: Text("Converted Estimate Review").foregroundColor(Color.brandGold)) {
                            Text("These estimates were invoiced before their QuickBooks link was confirmed. Review the original request and invoice before publishing or sending another proposal.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(convertedEstimateReviewQueue) { estimate in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(estimate.customer?.name ?? "Customer unavailable")
                                        .font(.headline)
                                    Text(estimate.lineItemSummary.isEmpty
                                         ? "Estimate \(estimate.id.uuidString.prefix(8))"
                                         : estimate.lineItemSummary)
                                        .font(.caption)
                                    BillingPublicationReviewLink(document: .estimate(estimate), context: modelContext, availableItems: localCatalogItems)
                                }
                            }
                        }
                        .accessibilityIdentifier("QuickBooksConvertedEstimateReviewQueue")
                    }

                    Section(header: Text("Local Invoice Publication").foregroundColor(Color.brandGold)) {
                        if localInvoicePublicationQueue.isEmpty {
                            Label("All local invoices are published to QuickBooks.", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Text("Review local invoices that are pending or need attention before relying on QuickBooks balances and reporting.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            DisclosureGroup(isExpanded: $showInvoicePublicationQueue) {
                                ForEach(localInvoicePublicationQueue) { invoice in
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack(alignment: .firstTextBaseline) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(invoice.customer.name)
                                                    .font(.headline)
                                                Text(invoice.lineItemSummary.isEmpty ? "Invoice \(invoice.id.uuidString.prefix(8))" : invoice.lineItemSummary)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(2)
                                            }
                                            Spacer()
                                            Text(invoice.amount, format: .currency(code: "USD"))
                                                .font(.subheadline.weight(.semibold))
                                        }

                                        Label(
                                            invoice.needsQuickBooksAttention ? "Needs attention" : "Publication pending",
                                            systemImage: invoice.needsQuickBooksAttention ? "exclamationmark.triangle.fill" : "arrow.triangle.2.circlepath"
                                        )
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(invoice.needsQuickBooksAttention ? Color.orange : Color.secondary)

                                        if let detail = invoice.quickBooksSyncDetail?.trimmingCharacters(in: .whitespacesAndNewlines),
                                           !detail.isEmpty {
                                            Text(detail)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }

                                        HStack {
                                            Button(activeLocalInvoicePublicationID == invoice.id ? "Retrying..." : "Retry Publication") {
                                                retryLocalInvoicePublication(invoice)
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .tint(Color.brandGold)
                                            .foregroundStyle(Color.primaryBlack)
                                            .disabled(!isAuthenticated || activeLocalInvoicePublicationID != nil)

                                            BillingPublicationReviewLink(document: .invoice(invoice), context: modelContext, availableItems: localCatalogItems)

                                            if let call = localServiceCall(for: invoice) {
                                                Button("Open Job Billing") {
                                                    GunnAireAppIntentRouter.storeInvoiceBuilderRoute(call.id)
                                                }
                                                .buttonStyle(.bordered)
                                            } else {
                                                Button("Open Invoices") {
                                                    GunnAireAppIntentRouter.store(.invoices)
                                                }
                                                .buttonStyle(.bordered)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 3)
                                }
                            } label: {
                                Label(
                                    "Review \(localInvoicePublicationQueue.count) pending \(localInvoicePublicationQueue.count == 1 ? "invoice" : "invoices")",
                                    systemImage: "doc.badge.arrow.up"
                                )
                            }
                            .accessibilityIdentifier("QuickBooksInvoicePublicationDisclosure")
                        }
                    }
                    .accessibilityIdentifier("QuickBooksLocalInvoicePublicationQueue")

                    Section(
                        header: Text("Catalog Publication")
                            .foregroundColor(Color.brandGold)
                            .accessibilityIdentifier("QuickBooksCatalogPublicationQueue")
                    ) {
                        if localCatalogPublicationQueue.isEmpty {
                            Label("All active approved local catalog items are linked to QuickBooks.", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Text("Retries first reconcile one unique QuickBooks name and SKU match. A new item is created only when no match exists.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            DisclosureGroup(isExpanded: $showCatalogPublicationQueue) {
                                ForEach(localCatalogPublicationQueue) { item in
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack(alignment: .firstTextBaseline) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(item.name)
                                                    .font(.headline)
                                                Text([
                                                    item.sku.map { "SKU \($0)" },
                                                    item.itemType.rawValue
                                                ].compactMap { $0 }.joined(separator: " • "))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Text(item.unitPrice, format: .currency(code: "USD"))
                                                .font(.subheadline.weight(.semibold))
                                        }

                                        Label(
                                            item.needsQuickBooksAttention ? "Needs attention" : "Publication pending",
                                            systemImage: item.needsQuickBooksAttention ? "exclamationmark.triangle.fill" : "arrow.triangle.2.circlepath"
                                        )
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(item.needsQuickBooksAttention ? Color.orange : Color.secondary)

                                        if let detail = item.quickBooksSyncDetail?.trimmingCharacters(in: .whitespacesAndNewlines),
                                           !detail.isEmpty {
                                            Text(detail)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }

                                        Button(activeCatalogPublicationID == item.id ? "Retrying..." : "Retry Catalog Publication") {
                                            requestCatalogPublicationRetry(item)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(Color.brandGold)
                                        .foregroundStyle(Color.primaryBlack)
                                        .disabled(
                                            !isAuthenticated ||
                                            activeCatalogPublicationID != nil ||
                                            activePricebookReviewID != nil
                                        )
                                        .accessibilityLabel(
                                            activeCatalogPublicationID == item.id
                                                ? "Retrying publication for \(item.name)"
                                                : "Retry publication for \(item.name)"
                                        )
                                        .accessibilityIdentifier("RetryCatalogPublication-\(item.id.uuidString)")
                                        catalogPublicationReviewButton(item)
                                    }
                                    .padding(.vertical, 3)
                                }
                            } label: {
                                Label(
                                    "Review \(localCatalogPublicationQueue.count) approved \(localCatalogPublicationQueue.count == 1 ? "item" : "items")",
                                    systemImage: "shippingbox.and.arrow.backward"
                                )
                                .accessibilityIdentifier("QuickBooksCatalogPublicationDisclosure")
                            }
                        }
                    }

                    if !catalogMappingConflicts.isEmpty {
                        Section(
                            header: Text("Catalog Mapping Conflicts")
                                .foregroundColor(Color.brandGold)
                                .accessibilityIdentifier("QuickBooksCatalogMappingConflictQueue")
                        ) {
                            Text("A QuickBooks product or service can belong to only one reusable GunnAire pricebook record. Choose the authoritative local record; the others stay local and return to the publication queue with no QuickBooks changes.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            ForEach(catalogMappingConflicts) { conflict in
                                VStack(alignment: .leading, spacing: 10) {
                                    Label("QBO \(conflict.quickBooksID)", systemImage: "link.badge.plus")
                                        .font(.headline)
                                    Text("Linked to \(conflict.localItems.count) GunnAire items")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)

                                    ForEach(conflict.localItems) { item in
                                        HStack(alignment: .center, spacing: 12) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.name)
                                                    .font(.subheadline.weight(.semibold))
                                                Text(item.unitPrice.formatted(.currency(code: "USD")))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Button("Keep This Mapping") {
                                                catalogMappingResolutionCandidateID = item.id
                                            }
                                            .buttonStyle(.bordered)
                                            .accessibilityIdentifier("KeepCatalogMapping-\(item.id.uuidString)")
                                        }
                                    }
                                }
                                .padding(.vertical, 5)
                            }
                        }
                    }

                    if !stagedCatalogReconciliationItems.isEmpty {
                        Section(
                            header: Text("Catalog Reconciliation")
                                .foregroundColor(Color.brandGold)
                                .accessibilityIdentifier("QuickBooksCatalogReconciliationQueue")
                        ) {
                            Text("Review the live QuickBooks version before choosing a direction. GunnAire never overwrites a linked accounting item silently.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            DisclosureGroup(isExpanded: $showCatalogReconciliationQueue) {
                                if !catalogItemsAwaitingLiveComparison.isEmpty {
                                    Label(
                                        "Waiting for a live QuickBooks comparison",
                                        systemImage: "icloud.and.arrow.down"
                                    )
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .accessibilityIdentifier("QuickBooksCatalogComparisonWaiting")

                                    Text("Your changes are saved. Check the business connection for this item before choosing a version.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)

                                    ForEach(catalogItemsAwaitingLiveComparison) { item in
                                        HStack(alignment: .firstTextBaseline) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.name)
                                                    .font(.subheadline.weight(.semibold))
                                                if let quickBooksID = item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines),
                                                   !quickBooksID.isEmpty {
                                                    Text("QBO \(quickBooksID) • Staged locally")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            Spacer()
                                            if item.needsQuickBooksAttention {
                                                Image(systemName: "exclamationmark.triangle.fill")
                                                    .foregroundStyle(.orange)
                                                    .accessibilityLabel("Needs attention")
                                            }
                                        }
                                        .accessibilityIdentifier("QuickBooksCatalogComparisonWaitingItem-\(item.id.uuidString)")
                                        Button("Check QuickBooks comparison") { refreshApprovedLinkedCatalogItem(item) }
                                            .disabled(catalogTask != nil)
                                            .accessibilityIdentifier("RefreshQuickBooksCatalogComparison-\(item.id.uuidString)")
                                        catalogPublicationReviewButton(item)
                                    }
                                }

                                ForEach(catalogReconciliationEntries) { entry in
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack(alignment: .firstTextBaseline) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(entry.localItem.name)
                                                    .font(.headline)
                                                Text("QBO \(entry.remoteItem.Id) • \(entry.differences.count) changed \(entry.differences.count == 1 ? "field" : "fields")")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            if entry.localItem.needsQuickBooksAttention {
                                                Label("Needs attention", systemImage: "exclamationmark.triangle.fill")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.orange)
                                            }
                                        }

                                        ForEach(entry.differences) { difference in
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(difference.field)
                                                    .font(.caption.weight(.semibold))
                                                HStack(alignment: .top, spacing: 12) {
                                                    reconciliationValue(
                                                        label: "GunnAire",
                                                        value: difference.gunnAireValue
                                                    )
                                                    reconciliationValue(
                                                        label: "QuickBooks",
                                                        value: difference.quickBooksValue
                                                    )
                                                }
                                            }
                                        }

                                        if !QuickBooksCatalogReconciliation.canPublish(
                                            localItem: entry.localItem,
                                            currentRemoteItem: entry.remoteItem
                                        ), let reason = catalogPublishBlockedReason(for: entry) {
                                            Label(reason, systemImage: "lock.trianglebadge.exclamationmark")
                                                .font(.caption)
                                                .foregroundStyle(.orange)
                                        }

                                        ViewThatFits(in: .horizontal) {
                                            HStack {
                                                catalogReconciliationButtons(for: entry)
                                            }
                                            VStack(alignment: .leading) {
                                                catalogReconciliationButtons(for: entry)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 5)
                                }
                            } label: {
                                Label(
                                    "Review \(stagedCatalogReconciliationItems.count) staged \(stagedCatalogReconciliationItems.count == 1 ? "item" : "items")",
                                    systemImage: "arrow.left.arrow.right.square"
                                )
                            }
                        }
                    }

                    Section(header: Text("Pricebook Review").foregroundColor(Color.brandGold)) {
                        if pendingPricebookReviewItems.isEmpty {
                            Label("No field-created catalog items need review.", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Text("Field-created items can remain on their originating job, but only an administrator can promote them to the reusable company catalog and QuickBooks.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            ForEach(pendingPricebookReviewItems) { item in
                                pricebookReviewRow(for: item)
                            }
                        }
                    }

                    Section(header: Text("Customers").foregroundColor(Color.brandGold)) {
                        DisclosureGroup("Customers (\(customers.count))", isExpanded: $showCustomersList) {
                            if customers.isEmpty {
                                emptyState("No QuickBooks customers loaded.")
                            } else {
                                TextField("Search customers", text: $customerSearchText)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                ForEach(filteredCustomers) { customer in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(customer.DisplayName)
                                            .font(.headline)
                                        if let email = customer.PrimaryEmailAddr?.Address, !email.isEmpty {
                                            Text(email)
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        if let phone = customer.PrimaryPhone?.FreeFormNumber, !phone.isEmpty {
                                            Text(phone)
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        if let linkedCustomer = localCustomer(for: customer) {
                                            HStack {
                                                Button("Open Customer") {
                                                    GunnAireAppIntentRouter.storeCustomerRoute(linkedCustomer.id)
                                                }
                                                .buttonStyle(.bordered)

                                                if let nextCall = serviceCalls
                                                    .filter({ $0.customer.id == linkedCustomer.id && $0.status != .completed && $0.status != .cancelled })
                                                    .sorted(by: { $0.scheduledDate < $1.scheduledDate })
                                                    .first {
                                                    Button("Open Job") {
                                                        GunnAireAppIntentRouter.storeDocumentationRoute(nextCall.id)
                                                    }
                                                    .buttonStyle(.bordered)
                                                }
                                            }
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }

                        Button("Add Customer") { showingNewCustomerSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brandGold)
                            .foregroundStyle(Color.primaryBlack)
                            .disabled(isLoading)
                    }

                    Section(
                        header: Text("Company Pricebook")
                            .foregroundColor(Color.brandGold)
                            .accessibilityIdentifier("CompanyPricebookSection")
                    ) {
                        Text("This local catalog is available to authorized field workflows even when QuickBooks is disconnected. Provider publication and comparison status stays visible on each item.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        DisclosureGroup(isExpanded: $showCompanyPricebook) {
                            if activeCompanyPricebookItems.isEmpty {
                                emptyState("No active GunnAire pricebook items are available.")
                            } else {
                                TextField("Search company pricebook", text: $companyPricebookSearchText)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .accessibilityIdentifier("CompanyPricebookSearch")

                                if filteredCompanyPricebookItems.isEmpty {
                                    Text("No active pricebook items match this search.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(filteredCompanyPricebookItems) { item in
                                        let disposition = CompanyPricebookPresentation.syncDisposition(for: item)
                                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(item.name)
                                                    .font(.headline)
                                                Text([
                                                    item.sku.map { "SKU \($0)" },
                                                    item.itemType.rawValue,
                                                    item.preferredVendorName
                                                ].compactMap { $0 }.joined(separator: " • "))
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                Label(disposition.title, systemImage: disposition.systemImage)
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(companyPricebookSyncTint(disposition))
                                                    .accessibilityIdentifier("CompanyPricebookSyncStatus-\(item.id.uuidString)")
                                            }
                                            Spacer()
                                            Text(item.unitPrice, format: .currency(code: "USD"))
                                                .font(.subheadline.weight(.semibold))
                                            Button {
                                                catalogItemBeingEdited = item
                                            } label: {
                                                Image(systemName: "pencil")
                                            }
                                            .buttonStyle(.bordered)
                                            .accessibilityLabel("Edit \(item.name)")
                                            .accessibilityHint("Edit the local pricebook item and stage any accounting changes for review.")
                                            .accessibilityIdentifier("EditCompanyPricebookItem-\(item.id.uuidString)")
                                        }
                                        .padding(.vertical, 3)
                                    }
                                }
                            }
                        } label: {
                            Label(
                                "Browse \(activeCompanyPricebookItems.count) active \(activeCompanyPricebookItems.count == 1 ? "item" : "items")",
                                systemImage: "books.vertical"
                            )
                            .accessibilityIdentifier("CompanyPricebookDisclosure")
                        }

                        Button("Add Catalog Item") { showingNewCatalogItemSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brandGold)
                            .foregroundStyle(Color.primaryBlack)
                            .disabled(activeCatalogPublicationID != nil)
                    }

                    Section(header: Text("QuickBooks Catalog").foregroundColor(Color.brandGold)) {
                        DisclosureGroup("QuickBooks Catalog (\(items.count))", isExpanded: $showCatalogList) {
                            if items.isEmpty {
                                emptyState(
                                    isAuthenticated
                                        ? "No QuickBooks products or services loaded. Refresh QuickBooks to compare the provider catalog."
                                        : "Connect QuickBooks to load the provider catalog. The GunnAire company pricebook remains available above."
                                )
                            } else {
                                TextField("Search catalog", text: $catalogSearchText)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                ForEach(filteredItems) { item in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.Name)
                                                .font(.headline)
                                            if let description = item.Description, !description.isEmpty {
                                                Text(description)
                                                    .font(.caption)
                                                    .foregroundColor(.secondary)
                                            }
                                            let meta = [
                                                item.Sku.map { "SKU \($0)" },
                                                item.PrefVendorRef?.displayName,
                                                item.PurchaseCost.map { "Cost \($0.formatted(.currency(code: "USD")))" }
                                            ]
                                            .compactMap { value in
                                                let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
                                                return trimmed?.isEmpty == false ? trimmed : nil
                                            }
                                            if !meta.isEmpty {
                                                Text(meta.joined(separator: " • "))
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }
                                            Text(item.ItemType ?? "Unknown")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                            if item.Active == false {
                                                Label("Inactive in QuickBooks", systemImage: "archivebox")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        if let price = item.UnitPrice {
                                            Text(price, format: .currency(code: "USD"))
                                                .font(.subheadline)
                                        }
                                        if let localItem = localCatalogItem(for: item) {
                                            Button {
                                                catalogItemBeingEdited = localItem
                                            } label: {
                                                Image(systemName: "pencil")
                                            }
                                            .buttonStyle(.bordered)
                                            .accessibilityLabel("Edit \(item.Name)")
                                            .accessibilityHint("Stages reviewed GunnAire pricebook changes before any QuickBooks update.")
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if !archivedCatalogItems.isEmpty {
                        Section(
                            header: Text("Archived Pricebook")
                                .foregroundColor(Color.brandGold)
                                .accessibilityIdentifier("ArchivedPricebookSection")
                        ) {
                            Text("Archived items stay in historical jobs, invoices, inventory, and purchasing records, but are unavailable for new work. Restore locally before reviewing any QuickBooks reactivation.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            DisclosureGroup(isExpanded: $showArchivedCatalogItems) {
                                ForEach(archivedCatalogItems) { item in
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.name)
                                                .font(.subheadline.weight(.semibold))
                                            Text([
                                                item.sku.map { "SKU \($0)" },
                                                item.quickBooksID.map { "QBO \($0)" },
                                                item.quickBooksCatalogSyncState == "pending_update" ? "QBO archive pending" : nil
                                            ].compactMap { $0 }.joined(separator: " • "))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("Restore") {
                                            restoreCatalogItem(item)
                                        }
                                        .buttonStyle(.bordered)
                                        .accessibilityIdentifier("RestoreArchivedCatalogItem-\(item.id.uuidString)")
                                    }
                                    .padding(.vertical, 3)
                                }
                            } label: {
                                Label(
                                    "Review \(archivedCatalogItems.count) archived \(archivedCatalogItems.count == 1 ? "item" : "items")",
                                    systemImage: "archivebox"
                                )
                            }
                        }
                    }

                    Section(header: Text("Estimates").foregroundColor(Color.brandGold)) {
                        DisclosureGroup("Estimates (\(estimates.count))", isExpanded: $showEstimatesList) {
                            if estimates.isEmpty {
                                emptyState("No QuickBooks estimates loaded.")
                            } else {
                                TextField("Search estimates", text: $estimateSearchText)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                ForEach(filteredEstimates) { estimate in
                                    VStack(alignment: .leading, spacing: 6) {
                                        transactionBlock(
                                            title: estimate.DocNumber ?? estimate.Id,
                                            name: estimate.CustomerRef.displayName,
                                            amount: estimate.TotalAmt,
                                            dateText: estimate.TxnDate
                                        )

                                        if let emailStatus = estimate.EmailStatus, !emailStatus.isEmpty {
                                            Text("Email: \(emailStatus)")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }

                                        Button(activeEmailEstimateID == estimate.Id ? "Sending..." : "Email Estimate") {
                                            sendEstimateEmail(estimate)
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(activeEmailEstimateID != nil || estimateEmailAddress(for: estimate) == nil)
                                    }
                                }
                            }
                        }

                        Button("Create Estimate") { showingNewEstimateSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brandGold)
                            .foregroundStyle(Color.primaryBlack)
                            .accessibilityIdentifier("ManagementCreateEstimate")
                    }

                    Section(header: Text("Invoices").foregroundColor(Color.brandGold)) {
                        DisclosureGroup("Invoices (\(invoices.count))", isExpanded: $showInvoicesList) {
                            if invoices.isEmpty {
                                emptyState("No QuickBooks invoices loaded.")
                            } else {
                                TextField("Search invoices", text: $invoiceSearchText)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                ForEach(filteredInvoices) { invoice in
                                    VStack(alignment: .leading, spacing: 6) {
                                        transactionBlock(
                                            title: invoice.DocNumber ?? invoice.Id,
                                            name: invoice.CustomerRef.displayName,
                                            amount: invoice.TotalAmt,
                                            dateText: invoice.TxnDate
                                        )

                                        Text("Balance due: \(outstandingQuickBooksBalance(for: invoice), format: .currency(code: "USD"))")
                                            .font(.caption)
                                            .foregroundColor(.secondary)

                                        if let dueDate = invoice.DueDate {
                                            Text("Due: \(dueDate)")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }

                                        if let emailStatus = invoice.EmailStatus, !emailStatus.isEmpty {
                                            Text("Email: \(emailStatus)")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }

                                        HStack {
                                            if let invoiceURL = liveInvoiceURL(for: invoice) {
                                                Link("Open in QuickBooks", destination: invoiceURL)
                                                    .font(.caption)
                                            }

                                            Button(activeEmailInvoiceID == invoice.Id ? "Sending..." : "Email Invoice") {
                                                sendInvoiceEmail(invoice)
                                            }
                                            .buttonStyle(.bordered)
                                            .disabled(activeEmailInvoiceID != nil || invoiceEmailAddress(for: invoice) == nil)

                                            if let localInvoice = localInvoice(for: invoice) {
                                                Button("Open Local Collections") {
                                                    GunnAireAppIntentRouter.storePaymentCollectionRoute(localInvoice.id)
                                                }
                                                .buttonStyle(.bordered)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Button("Create Invoice") { showingNewInvoiceSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brandGold)
                            .foregroundStyle(Color.primaryBlack)
                            .accessibilityIdentifier("ManagementCreateInvoice")
                    }

                    Section(header: Text("Sales Receipts").foregroundColor(Color.brandGold)) {
                        if salesReceipts.isEmpty {
                            emptyState("No QuickBooks sales receipts loaded.")
                        } else {
                            ForEach(salesReceipts) { salesReceipt in
                                VStack(alignment: .leading, spacing: 6) {
                                    transactionBlock(
                                        title: salesReceipt.DocNumber ?? salesReceipt.Id,
                                        name: salesReceipt.CustomerRef?.displayName ?? "Walk-in customer",
                                        amount: salesReceipt.TotalAmt,
                                        dateText: salesReceipt.TxnDate
                                    )

                                    if let paymentMethod = salesReceipt.PaymentMethodRef?.displayName,
                                       !paymentMethod.isEmpty {
                                        Text("Payment method: \(paymentMethod)")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }

                        Text("Use Sales Receipts only for walk-in or no-invoice sales. Invoice collections must use a QuickBooks Payment linked to the invoice.")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Button("Create Walk-In / No-Invoice Sale") { showingNewSalesReceiptSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brandGold)
                            .foregroundStyle(Color.primaryBlack)
                            .disabled(!isAuthenticated || customers.isEmpty)
                    }
                    }

                    if selectedWorkspace == .expenses {
                    Section(header: Text("Bills").foregroundColor(Color.brandGold)) {
                        if bills.isEmpty {
                            emptyState("No QuickBooks bills loaded.")
                        } else {
                            ForEach(bills) { bill in
                                transactionBlock(
                                    title: bill.DocNumber ?? bill.Id,
                                    name: bill.VendorRef.displayName,
                                    amount: bill.TotalAmt,
                                    dateText: bill.DueDate ?? bill.TxnDate
                                )
                            }
                        }

                        Button("Create Bill") { showingNewBillSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brandGold)
                            .foregroundStyle(Color.primaryBlack)
                            .disabled(!isAuthenticated || vendors.isEmpty)
                    }

                    Section(header: Text("Purchases").foregroundColor(Color.brandGold)) {
                        if purchases.isEmpty {
                            emptyState("No QuickBooks purchases loaded.")
                        } else {
                            ForEach(purchases) { purchase in
                                VStack(alignment: .leading, spacing: 6) {
                                    transactionBlock(
                                        title: purchase.Id,
                                        name: purchase.EntityRef?.displayName ?? "Expense purchase",
                                        amount: purchase.TotalAmt,
                                        dateText: purchase.TxnDate
                                    )
                                    if let paymentType = purchase.PaymentType, !paymentType.isEmpty {
                                        Text("Payment type: \(paymentType)")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }

                        Button("Create Purchase") { showingNewPurchaseSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brandGold)
                            .foregroundStyle(Color.primaryBlack)
                            .disabled(!isAuthenticated || vendors.isEmpty)
                    }

                    Section(header: Text("Vendor Credits").foregroundColor(Color.brandGold)) {
                        if vendorCredits.isEmpty {
                            emptyState("No QuickBooks vendor credits loaded.")
                        } else {
                            ForEach(vendorCredits) { vendorCredit in
                                transactionBlock(
                                    title: vendorCredit.DocNumber ?? vendorCredit.Id,
                                    name: vendorCredit.VendorRef.displayName,
                                    amount: vendorCredit.TotalAmt,
                                    dateText: vendorCredit.TxnDate
                                )
                            }
                        }

                        Text("Create supplier-return credits from Receipts & Bills → Purchasing after the received credit memo matches the return evidence. This list is read-only so ad hoc credits cannot bypass review.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section(header: Text("Vendors").foregroundColor(Color.brandGold)) {
                        Button("Add Vendor") { showingNewVendorSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brandGold)
                            .foregroundStyle(Color.primaryBlack)
                            .disabled(isLoading)

                        if !localVendorPublicationQueue.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Label(
                                    "\(localVendorPublicationQueue.count) local vendor\(localVendorPublicationQueue.count == 1 ? "" : "s") awaiting QuickBooks",
                                    systemImage: "arrow.triangle.2.circlepath"
                                )
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.orange)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("PendingQuickBooksVendorCount")

                                Text(localVendorPublicationQueue.prefix(4).map(\.name).joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                Button("Publish Pending Vendors") {
                                    publishPendingLocalVendors()
                                }
                                .buttonStyle(.bordered)
                                .disabled(!isAuthenticated || isLoading)
                                .accessibilityIdentifier("PublishPendingQuickBooksVendors")
                            }
                            .padding(.vertical, 2)
                        }

                        if vendors.isEmpty {
                            emptyState("No QuickBooks vendors loaded.")
                        } else {
                            ForEach(vendors) { vendor in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(vendor.DisplayName)
                                        .font(.headline)
                                    if let email = vendor.PrimaryEmailAddr?.Address, !email.isEmpty {
                                        Text(email)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    if let phone = vendor.PrimaryPhone?.FreeFormNumber, !phone.isEmpty {
                                        Text(phone)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }

                    }
                    }

                    if selectedWorkspace == .payments {
                    Section(header: Text("Payments").foregroundColor(Color.brandGold)) {
                        if payments.isEmpty {
                            emptyState("No QuickBooks payments loaded.")
                        } else {
                            ForEach(payments) { payment in
                                VStack(alignment: .leading, spacing: 6) {
                                    transactionBlock(
                                        title: payment.Id,
                                        name: payment.CustomerRef?.displayName ?? "Unapplied payment",
                                        amount: payment.TotalAmt,
                                        dateText: payment.TxnDate
                                    )

                                    if let paymentMethod = payment.PaymentMethodRef?.displayName,
                                       !paymentMethod.isEmpty {
                                        Text("Payment method: \(paymentMethod)")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }

                        Button("Record Payment") { showingNewPaymentSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brandGold)
                            .foregroundStyle(Color.primaryBlack)
                            .disabled(!isAuthenticated || collectibleQuickBooksInvoices.isEmpty)
                    }

                    Section(header: Text("Payment Methods").foregroundColor(Color.brandGold)) {
                        if paymentMethods.isEmpty {
                            emptyState("No QuickBooks payment methods loaded.")
                        } else {
                            ForEach(paymentMethods) { method in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(method.Name)
                                        .font(.headline)
                                    Text(method.methodType ?? "Unspecified")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    Text(method.Active == false ? "Inactive" : "Active")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 2)
                            }
                        }

                        Button("Ensure Card and ACH Methods") {
                            ensureStandardPaymentMethods()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.brandGold)
                        .foregroundStyle(Color.primaryBlack)
                        .disabled(!isAuthenticated || (hasQuickBooksCardMethod && hasQuickBooksACHMethod))
                    }

                    Section(header: Text("Deposits").foregroundColor(Color.brandGold)) {
                        if deposits.isEmpty {
                            emptyState("No QuickBooks deposits loaded.")
                        } else {
                            ForEach(deposits) { deposit in
                                VStack(alignment: .leading, spacing: 6) {
                                    transactionBlock(
                                        title: deposit.Id,
                                        name: deposit.DepositToAccountRef?.displayName ?? "Undeposited Funds",
                                        amount: deposit.TotalAmt,
                                        dateText: deposit.TxnDate
                                    )

                                    if let note = deposit.PrivateNote, !note.isEmpty {
                                        Text(note)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                    }

                    Section(header: Text("QuickBooks Payments API").foregroundColor(Color.brandGold)) {
                        HStack {
                            Text("Connected local charges")
                            Spacer()
                            Text("\(quickBooksChargeCount)")
                                .foregroundColor(.secondary)
                        }
                        HStack {
                            Text("Recorded refunds")
                            Spacer()
                            Text("\(quickBooksRefundCount)")
                                .foregroundColor(.secondary)
                        }
                        HStack {
                            Text("Linked payment methods")
                            Spacer()
                            Text("\(linkedStoredPaymentMethodCount)")
                                .foregroundColor(.secondary)
                        }

                        Button("Process Card Charge") {
                            showingProcessCardPaymentSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.brandGold)
                        .foregroundStyle(Color.primaryBlack)
                        .disabled(!quickBooksPaymentsEnabled || collectibleLocalInvoices.isEmpty)

                        Button("Store Card") {
                            showingStoreCardSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.brandGold)
                        .foregroundStyle(Color.primaryBlack)
                        .disabled(!quickBooksPaymentsEnabled || customers.isEmpty)

                        Text("QuickBooks holds the payment credentials. GunnAire stores only the customer link, card brand, last four digits, and expiration for operational readiness.")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        if !customersWithStoredPaymentMethods.isEmpty {
                            DisclosureGroup("Linked customer payment methods") {
                                ForEach(customersWithStoredPaymentMethods.prefix(10)) { customer in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(customer.name)
                                            .font(.headline)
                                        ForEach(customer.activeStoredPaymentMethods) { method in
                                            HStack {
                                                Text(method.displayLabel)
                                                Spacer()
                                                if let expirationLabel = method.expirationLabel {
                                                    Text(expirationLabel)
                                                        .foregroundColor(.secondary)
                                                }
                                            }
                                            .font(.caption)
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                            .accessibilityIdentifier("QuickBooksLinkedPaymentMethods")
                        }

                        if storedCards.isEmpty {
                            Text("No stored QuickBooks payment cards loaded.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(storedCards.prefix(10)) { card in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(card.safeDisplayLabel)
                                        .font(.headline)
                                    if let name = card.name, !name.isEmpty {
                                        Text(name)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }

                        if quickBooksChargePayments.isEmpty {
                            Text("No local QuickBooks Payments charges have been processed yet.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(quickBooksChargePayments.prefix(10)) { payment in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(payment.invoice.customer.name)
                                        .font(.headline)
                                    Text(payment.isRefund ? "Refund" : "Charge")
                                        .font(.caption)
                                        .foregroundColor(payment.isRefund ? .red : .secondary)
                                    Text(payment.amount, format: .currency(code: "USD"))
                                        .font(.subheadline)
                                    if let chargeID = payment.quickBooksChargeID, !chargeID.isEmpty {
                                        Text("Charge ID: \(chargeID)")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                    if let accountingID = payment.quickBooksID, !accountingID.isEmpty {
                                        Text("Accounting payment ID: \(accountingID)")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                    if let refundReceiptID = payment.quickBooksRefundReceiptID, !refundReceiptID.isEmpty {
                                        Text("Refund receipt ID: \(refundReceiptID)")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                    if let chargeID = payment.quickBooksChargeID,
                                       let receipt = paymentReceipts[chargeID] {
                                        if let amount = receipt.amount, !amount.isEmpty {
                                            Text("Receipt amount: \(amount)")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        if let link = receipt.links?.first(where: { ($0.rel ?? "").localizedCaseInsensitiveContains("receipt") || ($0.rel ?? "").localizedCaseInsensitiveContains("self") }),
                                           let href = link.href,
                                           let url = URL(string: href) {
                                            Link("Open Payment Receipt", destination: url)
                                                .font(.caption2)
                                        }
                                    } else if payment.quickBooksChargeID?.isEmpty == false {
                                        Button("Load Payment Receipt") {
                                            loadPaymentReceipt(for: payment)
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(!quickBooksPaymentsEnabled)
                                    }
                                    if payment.needsQuickBooksAttention,
                                       let detail = payment.quickBooksAccountingSyncDetail,
                                       !detail.isEmpty {
                                        Text("Needs follow-up: \(detail)")
                                            .font(.caption2)
                                            .foregroundColor(.orange)
                                    }
                                    if payment.needsQuickBooksAttention {
                                        Button("Retry QuickBooks Sync") {
                                            retryQuickBooksFollowUp(for: payment)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(Color.brandGold)
                                        .foregroundStyle(Color.primaryBlack)
                                    }
                                    if !payment.isRefund, payment.amount > 0 {
                                        Button("Refund This Payment") {
                                            paymentToRefund = payment
                                            showingRefundPaymentSheet = true
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(!quickBooksPaymentsEnabled)
                                    }
                                    HStack {
                                        Button("Open Customer") {
                                            GunnAireAppIntentRouter.storeCustomerRoute(payment.invoice.customer.id)
                                        }
                                        .buttonStyle(.bordered)

                                        if let linkedCall = localServiceCall(for: payment.invoice) {
                                            Button("Open Job") {
                                                GunnAireAppIntentRouter.storeDocumentationRoute(linkedCall.id)
                                            }
                                            .buttonStyle(.bordered)
                                        }

                                        Button("Open Collections") {
                                            GunnAireAppIntentRouter.storePaymentCollectionRoute(payment.invoice.id)
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    }

                    if selectedWorkspace == .overview {
                    Section(header: Text("Sync Status").foregroundColor(Color.brandGold)) {
                        if isLoading {
                            ProgressView()
                        }
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Button("Sync All QuickBooks Data") {
                            syncAllQuickBooksData()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.brandGold)
                        .foregroundStyle(Color.primaryBlack)
                        .disabled(isLoading || !isAuthenticated || !quickBooksConfigReady)
                    }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Color(uiColor: .systemGroupedBackground))
                .overlay(alignment: .bottom) {
                    if let actionMessage {
                        Text(actionMessage)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.leading)
                            .lineLimit(3)
                            .frame(maxWidth: 600, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                Color.primaryBlack.opacity(0.94),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color.brandGold.opacity(0.8), lineWidth: 1)
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 8)
                            .allowsHitTesting(false)
                            .accessibilityIdentifier("QuickBooksActionMessage")
                    }
                }
                .navigationTitle("QuickBooks Management")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            syncAllQuickBooksData()
                        } label: {
                            Label(isLoading ? "Syncing" : "Sync", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(isLoading || !isAuthenticated || !quickBooksConfigReady)
                        .accessibilityHint("Refreshes all supported QuickBooks resources for the connected company realm.")
                    }
                }
                .sheet(isPresented: $showingNewCustomerSheet) {
                    QuickBooksCustomerComposeView { name, email, phone in
                        createCustomer(name: name, email: email, phone: phone)
                    }
                    .tint(Color.brandGold)
                }
                .sheet(isPresented: $showingAccountingMappingSheet) {
                    if let realmID = accountingConfigurationRealmID {
                        QuickBooksAccountingMappingView(
                            realmID: realmID,
                            environment: quickBooksDataAPI.currentEnvironment,
                            items: items,
                            accounts: accounts,
                            existingConfiguration: accountingConfiguration
                        ) { candidate in
                            #if DEBUG
                            if accountingMappingFixtureRequested {
                                accountingConfigurationStore.installFixture(candidate)
                                return
                            }
                            #endif
                            _ = try await accountingConfigurationStore.save(
                                candidate,
                                realmID: realmID,
                                environment: quickBooksDataAPI.currentEnvironment
                            )
                        }
                    } else {
                        ContentUnavailableView(
                            "Connect QuickBooks",
                            systemImage: "link.badge.plus",
                            description: Text("Connect the approved QuickBooks company before choosing accounting mappings.")
                        )
                    }
                }
                .sheet(isPresented: $showingNewCatalogItemSheet) {
                    QuickBooksCatalogItemComposeView(vendors: vendors, accounts: accounts,
                        inventoryScope: inventorySetupScope) { draft in
                        createCatalogItem(draft)
                    }
                    .tint(Color.brandGold)
                }
                .sheet(item: $catalogItemBeingEdited) { item in
                    QuickBooksLocalCatalogItemEditView(
                        item: item,
                        catalogItems: localCatalogItems,
                        vendors: vendors,
                        accounts: accounts,
                        inventoryScope: inventorySetupScope,
                        onSetArchived: { shouldArchive in
                            try setCatalogItem(item, archived: shouldArchive)
                        }
                    ) {
                        do {
                            try modelContext.save()
                            if item.requiresPricebookReview {
                                actionMessage = "Updated \(item.name). Review the final details, then approve it for the company pricebook and QuickBooks."
                            } else if item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                                actionMessage = "Updated \(item.name). QuickBooks publication remains pending."
                                showCatalogPublicationQueue = true
                            } else {
                                actionMessage = "Staged \(item.name) for QuickBooks catalog review. Choose a direction in Catalog Reconciliation."
                                showCatalogReconciliationQueue = true
                            }
                        } catch {
                            actionMessage = "Could not stage \(item.name): \(error.localizedDescription)"
                        }
                    }
                    .tint(Color.brandGold)
                    .presentationDetents([.large])
                    .presentationSizing(.page)
                }
                .sheet(item: $catalogPublicationBeingReviewed) { item in
                    CatalogPublicationReviewSheet(item: item, context: modelContext,
                        connectionClient: catalogBusinessClient(), fixtureCompanyID: catalogFixtureCompanyID,
                        client: catalogReviewClient()) { identifier in
                        startCatalogWorkflow(item, mode: .recover(identifier))
                    }
                }
                .sheet(isPresented: $showingNewEstimateSheet) {
                    BillingDocumentsView(workspaceMode: .estimates, showsDismissButton: true,
                                         dismissButtonTitle: "Close", startsNewDocument: true)
                    .tint(Color.brandGold)
                }
                .sheet(isPresented: $showingNewInvoiceSheet) {
                    BillingDocumentsView(workspaceMode: .invoices, showsDismissButton: true,
                                         dismissButtonTitle: "Close", startsNewDocument: true)
                    .tint(Color.brandGold)
                }
                .sheet(isPresented: $showingNewSalesReceiptSheet) {
                    QuickBooksDocumentComposeView(
                        title: "Create Walk-In / No-Invoice Sale",
                        customerRefs: customers.map(\.reference)
                    ) { customerRef, amount, note in
                        createSalesReceipt(customerRef: customerRef, amount: amount, note: note)
                    }
                    .tint(Color.brandGold)
                }
                .sheet(isPresented: $showingNewBillSheet) {
                    QuickBooksBillComposeView(
                        vendorRefs: vendors.map(\.reference)
                    ) { vendorRef, amount, note in
                        createBill(vendorRef: vendorRef, amount: amount, note: note)
                    }
                    .tint(Color.brandGold)
                }
                .sheet(isPresented: $showingNewPurchaseSheet) {
                    QuickBooksPurchaseComposeView(vendorRefs: vendors.map(\.reference)) { vendorRef, amount, note, paymentType in
                        createPurchase(vendorRef: vendorRef, amount: amount, note: note, paymentType: paymentType)
                    }
                    .tint(Color.brandGold)
                }
                .sheet(isPresented: $showingNewVendorSheet) {
                    QuickBooksVendorComposeView { name, email, phone in
                        createVendor(name: name, email: email, phone: phone)
                    }
                    .tint(Color.brandGold)
                }
                .sheet(isPresented: $showingNewPaymentSheet) {
                    QuickBooksPaymentComposeView(
                        invoices: collectibleQuickBooksInvoices,
                        paymentMethods: paymentMethods
                    ) { invoice, amount, note, paymentMethodRef in
                        createPayment(for: invoice, amount: amount, note: note, paymentMethodRef: paymentMethodRef)
                    }
                    .tint(Color.brandGold)
                }
                .sheet(isPresented: $showingProcessCardPaymentSheet) {
                    QuickBooksCardChargeComposeView(
                        invoices: collectibleLocalInvoices,
                        payments: localPayments
                    ) { invoice, amount, cardInput, note in
                        processCardCharge(for: invoice, amount: amount, cardInput: cardInput, note: note)
                    }
                    .tint(Color.brandGold)
                }
                .sheet(isPresented: $showingRefundPaymentSheet, onDismiss: {
                    paymentToRefund = nil
                }) {
                    if let paymentToRefund {
                        QuickBooksRefundComposeView(payment: paymentToRefund) { amount, note in
                            refundPayment(paymentToRefund, amount: amount, note: note)
                        }
                        .tint(Color.brandGold)
                    }
                }
                .sheet(isPresented: $showingStoreCardSheet) {
                    QuickBooksStoreCardComposeView(customers: customers) { customer, input in
                        storeCard(input, for: customer)
                    }
                    .tint(Color.brandGold)
                }
                .confirmationDialog(
                    "Keep this QuickBooks mapping?",
                    isPresented: Binding(
                        get: { selectedCatalogMappingResolution != nil },
                        set: { if !$0 { catalogMappingResolutionCandidateID = nil } }
                    ),
                    titleVisibility: .visible
                ) {
                    Button("Keep QBO Link") {
                        if let selectedCatalogMappingResolution {
                            resolveCatalogMappingConflict(
                                selectedCatalogMappingResolution.conflict,
                                keeping: selectedCatalogMappingResolution.item
                            )
                        }
                    }
                    Button("Cancel", role: .cancel) {
                        catalogMappingResolutionCandidateID = nil
                    }
                } message: {
                    if let selectedCatalogMappingResolution {
                        Text("\(selectedCatalogMappingResolution.item.name) will remain linked to QBO \(selectedCatalogMappingResolution.conflict.quickBooksID). The other GunnAire records keep their prices and descriptions but must be reviewed before separate QuickBooks publication.")
                    }
                }
                .modifier(
                    QuickBooksCatalogPublicationConfirmationModifier(
                        confirmation: $catalogPublicationConfirmation,
                        onConfirm: confirmCatalogPublication
                    )
                )
                .modifier(QuickBooksAutomaticSyncPrecedenceModifier(isWorking: isUsingQuickBooks) {
                    lastSuccessfulSyncAt = $0
                })
                .onAppear {
                    catalogVisit = UUID()
                    catalogVisible = true
                    if let pendingWorkspace = GunnAireAppIntentRouter.consumePendingQuickBooksWorkspace() {
                        selectedWorkspace = pendingWorkspace
                    }
                    #if DEBUG
                    if catalogReconciliationFixtureRequested {
                        catalogSnapshotWorkflow = try? catalogFixtureSnapshot()
                        if catalogComparisonUnavailableFixtureRequested {
                            items = []
                        } else if linkedPricebookReviewFixtureRequested {
                            items = Self.linkedPricebookReviewFixtureItems
                        } else {
                            items = Self.catalogReconciliationFixtureItems
                        }
                        catalogComparedItems = items
                        showCatalogReconciliationQueue = true
                    }
                    if accountingMappingFixtureRequested {
                        items = Self.accountingMappingFixtureItems
                        accounts = Self.accountingMappingFixtureAccounts
                        accountingConfigurationStore.installFixture(Self.accountingMappingFixtureConfiguration)
                    }
                    #endif
                    #if DEBUG
                    if catalogReconciliationFixtureRequested || accountingMappingFixtureRequested {
                        statusMessage = accountingMappingFixtureRequested
                            ? "Accounting mapping preview loaded."
                            : (catalogComparisonUnavailableFixtureRequested
                                ? "Catalog comparison unavailable preview loaded."
                                : "Catalog reconciliation preview loaded.")
                        return
                    }
                    #endif
                    let visit = catalogVisit
                    Task {
                        await QuickBooksDataAPI.shared.restoreStoredSession()
                        guard catalogVisible, catalogVisit == visit else { return }
                        if isAuthenticated {
                            syncAllQuickBooksData()
                        } else if !quickBooksConfigReady {
                            statusMessage = "QuickBooks client credentials are missing on this Mac. Add them in Config/Local.xcconfig, then reconnect QuickBooks."
                        } else {
                            statusMessage = "QuickBooks is not connected. Open Settings to authenticate."
                        }
                    }
                }
                .onDisappear {
                    catalogVisible = false
                    catalogVisit = UUID()
                    for owner in billingPublicationLifecycles.values { owner.cancel() }
                    billingPublicationLifecycles.removeAll()
                    activeLocalInvoicePublicationID = nil
                    activeLocalEstimatePublicationID = nil
                    catalogLifecycle.cancel()
                    catalogTask?.cancel()
                    catalogTask = nil
                    catalogConfirmationWorkflow = nil
                    catalogSnapshotWorkflow = nil
                    catalogComparedItems = []
                    catalogPublicationConfirmation = nil
                    activePricebookReviewID = nil
                    activeCatalogPublicationID = nil
                    activeCatalogReconciliationID = nil
                    syncLifecycle.cancel()
                    resourceSyncTask?.cancel()
                    resourceSyncTask = nil
                    isLoading = false
                }
            }
        }
    }

    /// Automatic sync waits while this screen reads from or writes to QuickBooks.
    private var isUsingQuickBooks: Bool {
        isLoading || activeEmailEstimateID != nil || activeEmailInvoiceID != nil ||
            activeLocalEstimatePublicationID != nil || activeLocalInvoicePublicationID != nil ||
            activePricebookReviewID != nil || activeCatalogPublicationID != nil ||
            activeCatalogReconciliationID != nil
    }

    private func syncAllQuickBooksData() {
        guard catalogLifecycle.activeID == nil, catalogTask == nil else {
            statusMessage = "Finish the current catalog action before refreshing QuickBooks."
            return
        }
        guard isAuthenticated else {
            statusMessage = "QuickBooks is not connected. Open Settings to authenticate."
            return
        }

        let context = modelContext
        let syncRun: QuickBooksSyncRun
        do {
            // Capture before the Task can be scheduled in a different session.
            // Fixture runs use injected provider responses, never a live server.
            var historyRequest: QuickBooksChangeHistoryClient.Request?
            if GunnAireBackendService.isConfigured && !GunnAireCloudKit.usesTestDatabase {
                historyRequest = { path, method, body in
                    try await GunnAireBackendService.quickBooksChangeHistoryRequest(path: path, method: method, body: body)
                }
            }
            syncRun = try syncLifecycle.begin(api: quickBooksDataAPI, sharedHistoryRequest: historyRequest) {
                try QuickBooksSyncAccessPolicy.validate(context: context)
            }
        } catch {
            statusMessage = "QuickBooks sync is unavailable. \(error.localizedDescription)"
            return
        }
        resourceSyncTask?.cancel()
        clearQuickBooksSyncSnapshot()
        // General device imports are not business-session comparison evidence.
        catalogSnapshotWorkflow = nil
        catalogComparedItems = []
        lastSuccessfulSyncAt = syncRun.workflow.successfulSyncDateKey.flatMap {
            UserDefaults.standard.object(forKey: $0) as? Date
        }
        isLoading = true
        actionMessage = nil
        quickBooksReconnectRequired = false
        lastSyncStartedAt = Date()
        resetSyncStatusesForRun()
        QuickBooksChangeHistoryDiagnostics.reset()
        lastChangeHistoryFailure = nil
        statusMessage = "Refreshing QuickBooks…"

        resourceSyncTask = Task { @MainActor in
            defer {
                if syncLifecycle.finish(syncRun) {
                    isLoading = false
                    resourceSyncTask = nil
                }
            }
            do {
                await QuickBooksAutomaticSync.shared.yieldToForegroundWork()
                try await syncRun.perform {
                    let tokenReady = await quickBooksDataAPI.refreshSessionIfPossible()
                    try syncRun.check()
                    guard tokenReady else {
                        quickBooksReconnectRequired = true
                        throw QuickBooksDataAPI.QBError.unauthorized
                    }
                    let alerts = try await loadQuickBooksWebhookEvents(syncRun)
                    try await runQuickBooksResourceSync(syncRun, context: context,
                                                       webhookEventIDs: alerts.events.map(\.id),
                                                       alertsUnavailable: alerts.unavailable)
                }
            } catch {
                guard syncLifecycle.isCurrent(syncRun) else { return }
                clearQuickBooksSyncSnapshot()
                let message = error is CancellationError
                    ? "QuickBooks sync stopped. Saved work has been retained."
                    : error.localizedDescription + changeHistoryFailureSuffix(for: error)
                markSyncStatusesAfterRunFailure(message)
                statusMessage = "QuickBooks sync stopped. \(message)"
            }
        }
    }

    private func clearQuickBooksSyncSnapshot() {
        customers = []; items = []; accounts = []; estimates = []; invoices = []
        bills = []; vendorCredits = []; purchases = []; vendors = []; payments = []
        salesReceipts = []; deposits = []; paymentMethods = []; storedCards = []
        paymentReceipts = [:]; quickBooksWebhookEvents = []
        isLoadingWebhookEvents = false
        lastSuccessfulSyncAt = nil
    }

    private func runQuickBooksResourceSync(_ syncRun: QuickBooksSyncRun, context: ModelContext,
                                            webhookEventIDs: [String],
                                            alertsUnavailable: String?) async throws {
        var failures: [String] = []
        // Every resource this pass intends to attempt, in run order. Sales
        // receipts and deposits sit at the end, so they are the ones an early
        // stop used to cost silently; the orchestrator records which of them
        // ran and decides, from each error, whether the pass may continue.
        let orchestrator = QuickBooksResourceSyncOrchestrator(
            order: QuickBooksManagementView.syncResourceOrder,
            checkAccess: { try syncRun.check() },
            describe: { error in
                self.userFacingQuickBooksMessage(for: error) + self.changeHistoryFailureSuffix(for: error)
            },
            emit: { change in
                self.applySyncStatusChange(change)
                if case let .failed(id, message) = change {
                    let prefix = self.syncResourceStatuses.first(where: { $0.id == id })?.name ?? id
                    failures.append("\(prefix): \(message)")
                }
            }
        )

        @MainActor
        func run<T: Decodable>(
            id: String,
            fetch: (@escaping (Result<[T], Error>) -> Void) -> Void,
            apply: @escaping ([T]) -> Void
        ) async throws -> Bool {
            guard !quickBooksReconnectRequired else { return false }
            // The orchestrator owns the sequencing: it records the attempt,
            // classifies any error, and stops the pass when continuing would
            // be unsafe or futile. An ordinary provider failure is recorded and
            // the pass continues, so the resources that run last are still
            // attempted; a partial ledger is still refused downstream by
            // `prepareLocalImport`, and nothing here falls back to another
            // source, because a change-tracked resource is only read from the
            // ledger.
            let mayContinue = try await orchestrator.perform(id: id) {
                let records = try await syncRun.receiveResource(id: id, fetch: fetch)
                try syncRun.commit { apply(records) }
                try syncRun.markSucceeded(id)
                return records.count
            }
            if orchestrator.halt == .reconnectRequired { quickBooksReconnectRequired = true }
            return mayContinue
        }

        guard try await run(id: "customers", fetch: liveAPI.fetchCustomers, apply: { records in
            customers = records.sorted { $0.DisplayName.localizedCaseInsensitiveCompare($1.DisplayName) == .orderedAscending }
        }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }

        guard try await run(id: "catalog", fetch: liveAPI.fetchItems, apply: { records in
            items = records.sorted { $0.Name.localizedCaseInsensitiveCompare($1.Name) == .orderedAscending }
        }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }

        guard try await run(id: "accounts", fetch: { completion in
            quickBooksDataAPI.fetchAccounts(completion: completion)
        }, apply: { records in
            accounts = records.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }

        await accountingConfigurationStore.refresh(
            realmID: syncRun.workflow.realmID,
            environment: syncRun.workflow.environment,
            force: true,
            validate: { try syncRun.check() }
        )
        try syncRun.check()
        if accountingConfiguration != nil {
            updateSyncStatus(
                id: "mappings",
                state: .success,
                detail: "Loaded realm-specific accounting defaults.",
                count: 6
            )
        } else {
            updateSyncStatus(
                id: "mappings",
                state: .warning,
                detail: accountingConfigurationStore.statusMessage
                    ?? "An administrator must choose accounting defaults for this company.",
                count: 0
            )
        }

        guard try await run(id: "estimates", fetch: liveAPI.fetchEstimates, apply: { records in estimates = records }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }
        guard try await run(id: "bills", fetch: liveAPI.fetchBills, apply: { records in bills = records }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }
        guard try await run(id: "vendorCredits", fetch: liveAPI.fetchVendorCredits, apply: { records in vendorCredits = records }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }
        guard try await run(id: "purchases", fetch: liveAPI.fetchPurchases, apply: { records in purchases = records }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }

        guard try await run(id: "vendors", fetch: liveAPI.fetchVendors, apply: { records in
            vendors = records.sorted { $0.DisplayName.localizedCaseInsensitiveCompare($1.DisplayName) == .orderedAscending }
        }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }

        guard try await run(id: "payments", fetch: liveAPI.fetchPayments, apply: { records in payments = records }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }
        // Read balances after payment activity, rather than replacing them
        // with arithmetic over an earlier or incomplete payment response.
        guard try await run(id: "invoices", fetch: liveAPI.fetchInvoices, apply: { records in invoices = records }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }

        guard try await run(id: "paymentMethods", fetch: liveAPI.fetchPaymentMethods, apply: { records in
            paymentMethods = records.sorted { $0.Name.localizedCaseInsensitiveCompare($1.Name) == .orderedAscending }
        }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }

        if !syncRun.successfulResourceIDs.contains("customers") {
            storedCards = []
            orchestrator.skip(id: "storedCards",
                message: "Refresh customers before loading their stored payment methods.")
        } else if quickBooksDataAPI.canUseQuickBooksPaymentsAPI {
            guard try await run(id: "storedCards", fetch: { completion in
                liveAPI.fetchCards(forCustomerIDs: customers.map(\.Id), completion: completion)
            }, apply: { records in
                storedCards = records
            }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }
        } else if Config.QuickBooks.enablePaymentsScope {
            storedCards = []
            orchestrator.skip(id: "storedCards",
                message: "Skipped because this QuickBooks token is not authorized for \(Config.QuickBooks.paymentsScope). Accounting sync remains active.")
        } else {
            storedCards = []
            orchestrator.skip(id: "storedCards",
                message: "Skipped because QB_ENABLE_PAYMENTS_SCOPE is off for Accounting-only login.")
        }

        guard try await run(id: "salesReceipts", fetch: liveAPI.fetchSalesReceipts, apply: { records in salesReceipts = records }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }
        guard try await run(id: "deposits", fetch: liveAPI.fetchDeposits, apply: { records in deposits = records }) else { try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable); return }

        // Every resource the derivation reads has now run in this sync.
        try await setAccountingDefaultsAutomaticallyIfNeeded(syncRun)

        try await finishQuickBooksResourceSync(syncRun, context: context, webhookEventIDs: webhookEventIDs, with: failures, pass: orchestrator.pass, alertsUnavailable: alertsUnavailable)
    }

    /// Resources whose records `QuickBooksAccountingDefaults.propose` reads.
    private static let accountingDefaultsSourceResourceIDs: Set<String> = [
        "catalog", "accounts", "invoices", "salesReceipts", "payments", "deposits", "bills", "purchases"
    ]

    /// Every resource one sync pass attempts, in the order it runs them. Kept
    /// beside the sequence below so a resource added there is also accounted
    /// for when a pass stops early; `QuickBooksSyncPassTests` pins that the two
    /// agree on the trailing financial resources.
    static let syncResourceOrder: [String] = [
        "customers", "catalog", "accounts", "estimates", "bills", "vendorCredits",
        "purchases", "vendors", "payments", "invoices", "paymentMethods",
        "storedCards", "salesReceipts", "deposits"
    ]

    /// Derives the six accounting mappings from what this sync received and
    /// saves them through the store's normal path, so the server validates
    /// the payload and enforces the Admin session. Runs only when no mapping
    /// exists for this company and environment; a saved mapping is never
    /// overwritten here, and a rejected save is reported, never retried.
    private func setAccountingDefaultsAutomaticallyIfNeeded(_ syncRun: QuickBooksSyncRun) async throws {
        try syncRun.check()
        guard accountingConfiguration == nil, isAdminUser else { return }
        #if DEBUG
        if accountingMappingFixtureRequested { return }
        #endif
        guard GunnAireBackendService.isConfigured else { return }
        guard let realmID = syncRun.workflow.realmID else { return }
        let environment = syncRun.workflow.environment
        // Only an explicit "no mapping" answer from this run's refresh may
        // lead to a save; a failed fetch must not be mistaken for absence.
        guard accountingConfigurationStore.hasConfirmedNoConfiguration(
            realmID: realmID, environment: environment
        ) else { return }

        let sources = Self.accountingDefaultsSourceResourceIDs
        guard sources.isSubset(of: syncRun.successfulResourceIDs) else {
            let pending = syncResourceStatuses
                .filter { sources.contains($0.id) && !syncRun.successfulResourceIDs.contains($0.id) }
                .map(\.name)
            updateSyncStatus(
                id: "mappings",
                state: .warning,
                detail: "Accounting defaults were not derived because these resources did not sync: \(pending.joined(separator: ", ")).",
                count: 0
            )
            return
        }

        guard let proposal = QuickBooksAccountingDefaults.propose(
            items: items,
            accounts: accounts,
            invoices: invoices,
            salesReceipts: salesReceipts,
            payments: payments,
            deposits: deposits,
            bills: bills,
            purchases: purchases,
            realmID: realmID,
            environment: environment
        ) else {
            updateSyncStatus(
                id: "mappings",
                state: .warning,
                detail: "QuickBooks returned no catalog items or accounts, so accounting defaults could not be derived.",
                count: 0
            )
            return
        }

        switch proposal {
        case .incomplete(let missing):
            updateSyncStatus(
                id: "mappings",
                state: .warning,
                detail: QuickBooksAccountingDefaults.incompleteMessage(missing),
                count: 0
            )
        case .complete(let candidate):
            try syncRun.check()
            // Absence was confirmed several fetches ago and the server's save is
            // an unconditional upsert, so ask again immediately before saving: a
            // mapping an administrator saved elsewhere meanwhile must win. The
            // contract has no create-only semantics, so a sub-second race remains.
            await accountingConfigurationStore.refresh(
                realmID: realmID,
                environment: environment,
                force: true,
                validate: { try syncRun.check() }
            )
            try syncRun.check()
            if accountingConfiguration != nil {
                updateSyncStatus(
                    id: "mappings",
                    state: .success,
                    detail: "Loaded accounting defaults saved on the server during this sync.",
                    count: 6
                )
                return
            }
            guard accountingConfigurationStore.hasConfirmedNoConfiguration(realmID: realmID, environment: environment) else {
                updateSyncStatus(
                    id: "mappings",
                    state: .warning,
                    detail: "The server could not reconfirm that no accounting mapping exists; nothing was changed.",
                    count: 0
                )
                return
            }
            do {
                let successMessage = "Accounting defaults set automatically from this company's QuickBooks usage."
                _ = try await accountingConfigurationStore.save(
                    candidate,
                    realmID: realmID,
                    environment: environment,
                    statusMessage: successMessage
                )
                try syncRun.check()
                accountingDefaultsSetAutomatically = true
                updateSyncStatus(id: "mappings", state: .success, detail: successMessage, count: 6)
            } catch {
                try syncRun.check()
                updateSyncStatus(
                    id: "mappings",
                    state: .warning,
                    detail: "Automatic accounting defaults were not saved. \(error.localizedDescription)",
                    count: 0
                )
            }
        }
    }

    private func createCustomer(name: String, email: String?, phone: String?) {
        let localCustomer = Customer(name: name, phone: phone, email: email)
        modelContext.insert(localCustomer)
        do {
            try modelContext.save()
        } catch {
            modelContext.delete(localCustomer)
            actionMessage = "Could not save the customer locally: \(error.localizedDescription)"
            return
        }

        guard isAuthenticated else {
            actionMessage = "Saved \(localCustomer.name) locally. Connect QuickBooks or use Customers → Sync to publish it."
            return
        }

        performAction(message: "Reconciling customer with QuickBooks...") {
            liveAPI.recoverOrCreateCustomer(
                QuickBooksCustomerCreateOperation.draft(for: localCustomer)
            ) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let customer):
                        localCustomer.quickBooksID = customer.Id
                        do {
                            try modelContext.save()
                            actionMessage = "Customer linked: \(customer.DisplayName)"
                        } catch {
                            actionMessage = "QuickBooks linked \(customer.DisplayName), but the local confirmation could not be saved: \(error.localizedDescription)"
                        }
                        syncAllQuickBooksData()
                    case .failure(let error):
                        actionMessage = "Saved \(localCustomer.name) locally. QuickBooks reconciliation needs attention; retry will read QuickBooks before any create: \(error.localizedDescription)"
                        isLoading = false
                    }
                }
            }
        }
    }

    private var inventorySetupScope: QuickBooksChangeHistoryScope? {
        guard let workflow = try? quickBooksDataAPI.captureWorkspaceWorkflow(),
              let companyID = workflow.companyID, let realmID = workflow.realmID else { return nil }
        return .init(companyID: companyID, realmID: realmID, environment: workflow.environment)
    }

    private func createCatalogItem(_ draft: QuickBooksCatalogItemDraft) {
        guard catalogLifecycle.activeID == nil, catalogTask == nil else { actionMessage = QuickBooksCatalogWorkflowError.busy.localizedDescription; return }
        do { try QuickBooksSyncAccessPolicy.validate(context: modelContext) }
        catch { actionMessage = error.localizedDescription; return }
        let localItem = QuickBooksCatalogLocalCreationPolicy.makeItem(
            name: draft.name,
            itemType: draft.itemType,
            sku: draft.sku,
            unitPrice: draft.price,
            purchaseCost: draft.purchaseCost,
            isTaxable: draft.isTaxable,
            itemDescription: draft.description,
            purchaseDescription: draft.purchaseDescription,
            preferredVendor: draft.vendorRef,
            actorEmail: AppIdentity.currentEmail
        )
        localItem.inventorySetup = draft.inventorySetup
        modelContext.insert(localItem)
        activeCatalogPublicationID = localItem.id
        showCatalogPublicationQueue = true
        do {
            try modelContext.save()
        } catch {
            activeCatalogPublicationID = nil
            modelContext.delete(localItem)
            actionMessage = "Could not save the catalog item locally: \(error.localizedDescription)"
            return
        }

        guard isAuthenticated else {
            activeCatalogPublicationID = nil
            actionMessage = "Saved \(localItem.name) locally. Connect QuickBooks to publish it."
            return
        }
        publishApprovedCatalogItem(localItem)
    }

    private func setCatalogItem(_ item: Item, archived: Bool) throws {
        if item.itemType == .inventory, item.quickBooksID?.isEmpty == false {
            throw QuickBooksInventoryError.lifecycleReview
        }
        let priorReviewStatus = item.pricebookReviewStatus
        let priorReviewer = item.pricebookReviewedByEmail
        let priorReviewedAt = item.pricebookReviewedAt
        let priorSyncStatus = item.quickBooksSyncStatus
        let priorSyncDetail = item.quickBooksSyncDetail
        let priorTimestamp = item.timestamp

        if archived {
            try CatalogItemLifecyclePolicy.validateArchive(
                item,
                catalogItems: localCatalogItems,
                estimates: localEstimates,
                invoices: localInvoices,
                agreements: localMaintenanceAgreements
            )
            item.archiveFromPricebook(by: AppIdentity.currentEmail)
        } else {
            item.restoreToPricebook(by: AppIdentity.currentEmail)
        }

        do {
            try modelContext.save()
        } catch {
            item.pricebookReviewStatus = priorReviewStatus
            item.pricebookReviewedByEmail = priorReviewer
            item.pricebookReviewedAt = priorReviewedAt
            item.quickBooksSyncStatus = priorSyncStatus
            item.quickBooksSyncDetail = priorSyncDetail
            item.timestamp = priorTimestamp
            throw error
        }

        if archived {
            showArchivedCatalogItems = true
            if item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                showCatalogReconciliationQueue = true
                actionMessage = "Archived \(item.name) from new work. Review its staged QuickBooks deactivation in Catalog Reconciliation."
            } else {
                actionMessage = "Archived \(item.name) from new work. Historical documents and inventory evidence remain available."
            }
        } else if item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            showCatalogReconciliationQueue = true
            actionMessage = "Restored \(item.name) for new work. Review its staged QuickBooks reactivation in Catalog Reconciliation."
        } else {
            showCatalogPublicationQueue = true
            actionMessage = "Restored \(item.name) for new work. QuickBooks publication is pending."
        }
    }

    private func restoreCatalogItem(_ item: Item) {
        do {
            try setCatalogItem(item, archived: false)
        } catch {
            actionMessage = "Could not restore \(item.name): \(error.localizedDescription)"
        }
    }

    private func approvePricebookItem(_ item: Item) {
        guard catalogLifecycle.activeID == nil, catalogTask == nil else { actionMessage = QuickBooksCatalogWorkflowError.busy.localizedDescription; return }
        do { try QuickBooksSyncAccessPolicy.validate(context: modelContext) }
        catch { actionMessage = error.localizedDescription; return }
        let previous = QuickBooksCatalogItemRevision(item)
        let reviewerEmail = AppIdentity.currentEmail
        let hasLinkedQuickBooksItem = item.quickBooksID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false
        item.approveForPricebook(by: reviewerEmail)
        activePricebookReviewID = item.id
        do {
            try modelContext.save()
        } catch {
            previous.restore(item)
            activePricebookReviewID = nil
            actionMessage = "Could not save the pricebook approval: \(error.localizedDescription)"
            return
        }

        if hasLinkedQuickBooksItem {
            showCatalogReconciliationQueue = true
            guard isAuthenticated else {
                activePricebookReviewID = nil
                actionMessage = "\(item.name) is approved for the company pricebook. Connect QuickBooks to load its linked comparison; no QuickBooks change was sent."
                return
            }
            refreshApprovedLinkedCatalogItem(item)
            return
        }

        guard isAuthenticated else {
            activePricebookReviewID = nil
            actionMessage = "\(item.name) is approved for the company pricebook. Connect QuickBooks to publish it."
            return
        }

        publishApprovedCatalogItem(item)
    }

    private func requestPricebookApproval(_ item: Item) {
        let isUnlinked = item.quickBooksID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty != false
        guard isUnlinked else {
            approvePricebookItem(item)
            return
        }
        requestCatalogConfirmation(item, intent: .approval)
    }

    private func requestCatalogPublicationRetry(_ item: Item) {
        requestCatalogConfirmation(item, intent: .retry)
    }

    private func requestCatalogConfirmation(_ item: Item, intent: QuickBooksCatalogPublicationConfirmationIntent) {
        do {
            try QuickBooksSyncAccessPolicy.validate(context: modelContext)
            let visit = catalogVisit
            catalogConfirmationWorkflow = try WorkspaceProviderOperation.capture {
                catalogVisible && catalogVisit == visit
            }
            catalogPublicationConfirmation = .make(for: item, intent: intent)
        } catch { actionMessage = error.localizedDescription }
    }

    private func confirmCatalogPublication() {
        guard let confirmation = catalogPublicationConfirmation else { return }
        catalogPublicationConfirmation = nil
        guard let item = localCatalogItems.first(where: { $0.id == confirmation.itemID }) else {
            actionMessage = "That catalog item is no longer available. Refresh before publishing to QuickBooks."
            return
        }
        do {
            guard let workflow = catalogConfirmationWorkflow else { throw WorkspaceProviderAccessError.unavailable }
            try workflow.check()
            try QuickBooksSyncAccessPolicy.validate(context: modelContext)
            let matches = try modelContext.fetch(FetchDescriptor<Item>()).filter { $0.id == confirmation.itemID }
            guard matches.count == 1, matches.first === item else { throw QuickBooksCatalogWorkflowError.itemChanged }
            try confirmation.validate(item)
        } catch {
            catalogConfirmationWorkflow = nil
            actionMessage = error.localizedDescription
            return
        }
        catalogConfirmationWorkflow = nil
        switch confirmation.intent {
        case .approval:
            approvePricebookItem(item)
        case .retry:
            retryCatalogPublication(item)
        }
    }

    private func refreshApprovedLinkedCatalogItem(_ item: Item) {
        startCatalogWorkflow(item, mode: .compare)
    }

    private func retryCatalogPublication(_ item: Item) {
        guard !item.requiresPricebookReview, !item.isCatalogArchived,
              item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { return }
        startCatalogWorkflow(item, mode: .publish)
    }

    private func publishApprovedCatalogItem(_ item: Item) {
        startCatalogWorkflow(item, mode: .publish)
    }

    private var catalogFixtureCompanyID: UUID? {
        #if DEBUG
        if GunnAireCloudKit.usesTestDatabase {
            return UUID(uuidString: "10000000-0000-4000-8000-000000000001")!
        }
        #endif
        return nil
    }

    private func catalogBusinessClient() -> SharedCatalogClient {
        #if DEBUG
        if GunnAireCloudKit.usesTestDatabase {
            let fixtures = linkedPricebookReviewFixtureRequested ? Self.linkedPricebookReviewFixtureItems : Self.catalogReconciliationFixtureItems
            return .init { path, method, body in
                guard method == "GET", body == nil, catalogReconciliationFixtureRequested,
                      !ProcessInfo.processInfo.arguments.contains("-uiTestSharedCatalogOffline") else {
                    throw URLError(.notConnectedToInternet)
                }
                let pairs = URLComponents(string: path)?.queryItems ?? []
                var values: [String: Any] = Dictionary(uniqueKeysWithValues: pairs.map { ($0.name, $0.value ?? "") })
                values.merge(["realmID": "catalog-ui-fixture", "environment": Config.QuickBooks.environment,
                              "protocolVersion": 1, "connectionRevision": String(repeating: "a", count: 64)]) { _, new in new }
                if let remote = fixtures.first {
                    values["item"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(remote))
                }
                return try JSONSerialization.data(withJSONObject: values)
            }
        }
        #endif
        return .live
    }

    #if DEBUG
    private func catalogFixtureSnapshot() throws -> QuickBooksDataAPI.CapturedWorkspaceWorkflow {
        let visit = catalogVisit
        let operation = try WorkspaceProviderOperation.capture { catalogVisible && catalogVisit == visit }
        return try QuickBooksDataAPI(sharedCompanyID: catalogFixtureCompanyID!, realmID: "catalog-ui-fixture",
            environment: Config.QuickBooks.environment, connectionRevision: String(repeating: "a", count: 64),
            operation: operation, billingPublisher: .init { _, _, _ in throw BillingPublicationError.accessRequired })
            .captureWorkspaceWorkflow()
    }
    #endif

    private func catalogReviewClient() -> CatalogPublicationReviewClient {
        #if DEBUG
        if GunnAireCloudKit.usesTestDatabase && ProcessInfo.processInfo.arguments.contains("-uiTestCatalogPublicationReview") {
            return .fixture(environment: Config.QuickBooks.environment)
        }
        #endif
        return .live
    }

    private func startCatalogWorkflow(_ item: Item, mode: QuickBooksCatalogWorkflow.Mode) {
        guard catalogLifecycle.activeID == nil, catalogTask == nil else { actionMessage = QuickBooksCatalogWorkflowError.busy.localizedDescription; return }
        let preparation: SharedCatalogPreparation
        let previousOwner = catalogSnapshotWorkflow
        let visit = catalogVisit
        do {
            switch mode {
            case .update, .useProvider:
                guard let owner = catalogSnapshotWorkflow else { throw WorkspaceProviderAccessError.unavailable }
                try owner.check()
            default: break
            }
            preparation = try SharedCatalogPreparation(item: item, context: modelContext,
                isCurrent: { catalogVisible && catalogVisit == visit },
                client: catalogBusinessClient(), fixtureCompanyID: catalogFixtureCompanyID)
        } catch {
            activePricebookReviewID = nil
            activeCatalogPublicationID = nil
            actionMessage = error.localizedDescription
            return
        }
        // Do not let a simultaneous general import race the reviewed proposal.
        QuickBooksAutomaticSync.shared.stopCurrentRun()
        let wasRefreshing = isLoading
        syncLifecycle.cancel()
        resourceSyncTask?.cancel()
        resourceSyncTask = nil
        isLoading = false
        if wasRefreshing {
            markAllSyncStatusesFailed("Refresh paused for catalog review.")
            statusMessage = "Refresh paused while this catalog action finishes."
        }
        do {
            guard let owner = catalogSnapshotWorkflow else { throw WorkspaceProviderAccessError.unavailable }
            try owner.check()
        } catch {
            catalogComparedItems = []
            catalogSnapshotWorkflow = nil
        }
        switch mode {
        case .publish, .recover: activeCatalogPublicationID = item.id
        case .compare: activePricebookReviewID = item.id
        case .update, .useProvider: activeCatalogReconciliationID = item.id
        }
        actionMessage = "Checking \(item.name) in QuickBooks…"
        catalogTask = Task { @MainActor in
            var workflow: QuickBooksCatalogWorkflow?
            defer {
                if let workflow { _ = catalogLifecycle.finish(workflow.run) }
                if catalogVisible && catalogVisit == visit {
                    activePricebookReviewID = nil
                    activeCatalogPublicationID = nil
                    activeCatalogReconciliationID = nil
                    catalogTask = nil
                }
            }
            do {
                let flow = try await preparation.makeWorkflow(lifecycle: catalogLifecycle, mode: mode)
                workflow = flow
                let currentScope = SharedCatalogComparisonScope(flow.snapshotOwner)
                let sameScope = currentScope != nil && currentScope == SharedCatalogComparisonScope(previousOwner)
                if !sameScope { catalogComparedItems = []; catalogSnapshotWorkflow = nil }
                switch mode {
                case .update, .useProvider:
                    guard sameScope, let previousOwner else {
                        throw QuickBooksCatalogWorkflowError.reviewChanged
                    }
                    try previousOwner.check()
                default: break
                }
                let outcome = try await flow.execute()
                try flow.run.check()
                if let index = items.firstIndex(where: { $0.Id == outcome.remote.Id }) {
                    items[index] = outcome.remote
                } else {
                    items.append(outcome.remote)
                }
                catalogComparedItems.removeAll { $0.Id == outcome.remote.Id }
                catalogComparedItems.append(outcome.remote)
                catalogSnapshotWorkflow = flow.snapshotOwner
                var message: String
                switch outcome.link {
                case .reconciliationRequired(let count):
                    showCatalogReconciliationQueue = true
                    message = "Approved and linked \(item.name). Review \(count) linked QuickBooks difference\(count == 1 ? "" : "s") before choosing which version to publish."
                case .synchronized:
                    switch mode {
                    case .useProvider: message = "Applied the reviewed QuickBooks version of \(item.name) to GunnAire."
                    case .update: message = "Published and reconciled \(item.name) with QuickBooks."
                    case .compare: message = "Approved and linked \(item.name). Its QuickBooks catalog values already match."
                    case .recover: message = "Recovered the original QuickBooks link for \(item.name). No new item was sent."
                    case .publish: message = outcome.created
                        ? "Approved and published \(item.name) to QuickBooks."
                        : "Approved and linked \(item.name). Its QuickBooks catalog values already match."
                    }
                }
                if item.itemType == .inventory {
                    message += " QuickBooks quantity on hand: \(outcome.remote.QtyOnHand?.formatted() ?? "needs refresh")."
                    if !outcome.created { message += " No opening stock was applied by this link or price review." }
                }
                let impact = PricebookReviewQueue.documentImpact(for: item,
                    estimates: localEstimates, invoices: localInvoices)
                if impact.estimateCount > 0 { showEstimatePublicationQueue = true }
                if impact.invoiceCount > 0 { showInvoicePublicationQueue = true }
                actionMessage = impact.publicationNextStep.map { "\(message) Next, \($0.lowercased())" } ?? message
            } catch {
                guard catalogVisible && catalogVisit == visit, !Task.isCancelled else { return }
                // A revoked context or a changed item is deliberately not saved.
                if let workflow, catalogLifecycle.isCurrent(workflow.run) {
                    do { try workflow.recordFailure(error) } catch { /* retained for explicit review */ }
                    switch mode {
                    case .publish, .recover: showCatalogPublicationQueue = true
                    case .compare, .update, .useProvider: showCatalogReconciliationQueue = true
                    }
                }
                // A failed connection check has not started a publication.
                // Keep the current disclosure state instead of expanding every
                // queue and pushing the approval result off the iPad screen.
                actionMessage = workflow?.failureMessage(error) ?? error.localizedDescription
            }
        }
    }

    private func createSalesReceipt(customerRef: QuickBooksReference, amount: Double, note: String?) {
        guard let salesItemRef = QuickBooksItemAccountResolver.defaultSalesItemRef(
            configuration: accountingConfiguration
        ) else {
            actionMessage = "Open Overview → Accounting Mappings and choose a default sales item before creating sales receipts."
            return
        }

        let payload = QuickBooksSalesReceiptCreate(
            CustomerRef: customerRef,
            Line: [salesLineItem(amount: amount, note: note, itemRef: salesItemRef)],
            PrivateNote: [note, "GunnAire no-invoice sale. Do not use this path for invoice collections."].compactMap { $0 }.joined(separator: "\n"),
            PaymentMethodRef: nil,
            CreditCardPayment: nil
        )

        performAction(message: "Creating sales receipt in QuickBooks...") {
            liveAPI.createSalesReceipt(payload) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let salesReceipt):
                        actionMessage = "Sales receipt created: \(salesReceipt.DocNumber ?? salesReceipt.Id)"
                        syncAllQuickBooksData()
                    case .failure(let error):
                        actionMessage = "Sales receipt creation failed: \(error.localizedDescription)"
                        isLoading = false
                    }
                }
            }
        }
    }

    private func createBill(vendorRef: QuickBooksReference, amount: Double, note: String?) {
        guard let expenseAccount = QuickBooksItemAccountResolver.configuredExpenseAccountRef(
            configuration: accountingConfiguration
        ) else {
            actionMessage = "Open Overview → Accounting Mappings and choose the expense and Accounts Payable accounts before creating bills."
            return
        }
        guard let accountsPayable = accountingConfiguration?.accountsPayableReference,
              !accountsPayable.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            actionMessage = "Open Overview → Accounting Mappings and choose Accounts Payable before creating bills."
            return
        }
        let payload = QuickBooksBillCreate(
            VendorRef: vendorRef,
            APAccountRef: accountsPayable,
            Line: [QuickBooksBillLine(amount: amount, description: note, accountRef: expenseAccount)],
            TxnDate: QuickBooksDateOnly.string(from: Date()),
            DocNumber: nil,
            PrivateNote: note
        )

        performAction(message: "Creating bill in QuickBooks...") {
            liveAPI.createBill(payload) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let bill):
                        actionMessage = "Bill created: \(bill.Id)"
                        syncAllQuickBooksData()
                    case .failure(let error):
                        actionMessage = "Bill creation failed: \(error.localizedDescription)"
                        isLoading = false
                    }
                }
            }
        }
    }

    private func createPurchase(vendorRef: QuickBooksReference, amount: Double, note: String?, paymentType: String) {
        guard let expenseAccount = QuickBooksItemAccountResolver.configuredExpenseAccountRef(
            configuration: accountingConfiguration
        ) else {
            actionMessage = "Open Overview → Accounting Mappings and choose an expense account before creating purchases."
            return
        }
        guard let paymentAccount = QuickBooksItemAccountResolver.paymentAccountRef(
            for: paymentType,
            configuration: accountingConfiguration
        ) else {
            actionMessage = "Open Overview → Accounting Mappings and choose the matching bank and credit-card accounts before creating purchases."
            return
        }
        let payload = QuickBooksPurchaseCreate(
            AccountRef: paymentAccount,
            EntityRef: vendorRef,
            Line: [QuickBooksBillLine(amount: amount, description: note, accountRef: expenseAccount)],
            PaymentType: paymentType,
            PrivateNote: note
        )

        performAction(message: "Creating purchase in QuickBooks...") {
            liveAPI.createPurchase(payload) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let purchase):
                        actionMessage = "Purchase created: \(purchase.Id)"
                        syncAllQuickBooksData()
                    case .failure(let error):
                        actionMessage = "Purchase creation failed: \(error.localizedDescription)"
                        isLoading = false
                    }
                }
            }
        }
    }

    private func createVendor(name: String, email: String?, phone: String?) {
        let normalizedName = name
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
        if let existing = locallyKnownVendors.first(where: {
            $0.name.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() == normalizedName
        }) {
            actionMessage = existing.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? "\(existing.name) is already linked to QuickBooks."
                : "\(existing.name) is already saved locally. Review it in the pending vendor queue before publishing."
            return
        }

        let localVendor = Vendor(
            name: name,
            contactInfo: QuickBooksVendorCreateOperation.storedContactInfo(
                email: email,
                phone: phone
            )
        )
        modelContext.insert(localVendor)
        do {
            try modelContext.save()
            newlyCreatedLocalVendors.append(localVendor)
        } catch {
            modelContext.delete(localVendor)
            actionMessage = "Could not save the vendor locally: \(error.localizedDescription)"
            return
        }

        guard isAuthenticated else {
            actionMessage = "Saved \(localVendor.name) locally. Connect QuickBooks, then publish it from the pending vendor queue."
            return
        }

        performAction(message: "Reconciling vendor with QuickBooks...") {
            liveAPI.recoverOrCreateVendor(
                QuickBooksVendorCreateOperation.draft(for: localVendor)
            ) { result in
                DispatchQueue.main.async {
                    isLoading = false
                    switch result {
                    case .success(let vendor):
                        applyQuickBooksVendor(vendor, to: localVendor)
                        do {
                            try modelContext.save()
                            if !vendors.contains(where: { $0.Id == vendor.Id }) {
                                vendors.append(vendor)
                                vendors.sort { $0.DisplayName.localizedCaseInsensitiveCompare($1.DisplayName) == .orderedAscending }
                            }
                            actionMessage = "Vendor linked: \(vendor.DisplayName)"
                        } catch {
                            actionMessage = "QuickBooks linked \(vendor.DisplayName), but the local confirmation could not be saved: \(error.localizedDescription)"
                        }
                    case .failure(let error):
                        actionMessage = "Saved \(localVendor.name) locally. QuickBooks reconciliation needs attention; retry will read QuickBooks before any create: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func publishPendingLocalVendors() {
        guard isAuthenticated else {
            actionMessage = "Connect QuickBooks before publishing pending vendors."
            return
        }
        let pending = localVendorPublicationQueue
        guard !pending.isEmpty else {
            actionMessage = "Every local vendor already has a QuickBooks link."
            return
        }

        performAction(message: "Reconciling \(pending.count) local vendor\(pending.count == 1 ? "" : "s") with QuickBooks...") {
            liveAPI.fetchVendors { result in
                DispatchQueue.main.async {
                    switch result {
                    case .failure(let error):
                        isLoading = false
                        actionMessage = "Vendor publication stopped before creating anything because QuickBooks reconciliation failed: \(error.localizedDescription)"
                    case .success(let remoteVendors):
                        publishLocalVendorBatch(
                            pending,
                            remoteVendors: remoteVendors,
                            linked: 0,
                            failed: 0
                        )
                    }
                }
            }
        }
    }

    private func publishLocalVendorBatch(
        _ pending: [Vendor],
        remoteVendors: [QuickBooksVendor],
        linked: Int,
        failed: Int
    ) {
        guard isAuthenticated else {
            isLoading = false
            actionMessage = "Vendor publication stopped because QuickBooks is no longer connected."
            return
        }
        guard let localVendor = pending.first else {
            isLoading = false
            do {
                try modelContext.save()
                vendors = remoteVendors.sorted {
                    $0.DisplayName.localizedCaseInsensitiveCompare($1.DisplayName) == .orderedAscending
                }
                actionMessage = "Vendor publication complete: \(linked) linked, \(failed) need attention."
            } catch {
                actionMessage = "QuickBooks vendor publication completed, but the local link confirmations could not be saved: \(error.localizedDescription)"
            }
            return
        }

        liveAPI.recoverOrCreateVendor(
            QuickBooksVendorCreateOperation.draft(for: localVendor),
            remoteVendors: remoteVendors
        ) { result in
            DispatchQueue.main.async {
                var nextRemoteVendors = remoteVendors
                var linkedCount = linked
                var failedCount = failed
                switch result {
                case .success(let quickBooksVendor):
                    applyQuickBooksVendor(quickBooksVendor, to: localVendor)
                    if !nextRemoteVendors.contains(where: { $0.Id == quickBooksVendor.Id }) {
                        nextRemoteVendors.append(quickBooksVendor)
                    }
                    linkedCount += 1
                case .failure:
                    failedCount += 1
                }
                publishLocalVendorBatch(
                    Array(pending.dropFirst()),
                    remoteVendors: nextRemoteVendors,
                    linked: linkedCount,
                    failed: failedCount
                )
            }
        }
    }

    private func applyQuickBooksVendor(_ quickBooksVendor: QuickBooksVendor, to localVendor: Vendor) {
        let draft = QuickBooksVendorCreateOperation.draft(for: localVendor)
        localVendor.quickBooksID = quickBooksVendor.Id
        localVendor.name = quickBooksVendor.DisplayName
        localVendor.contactInfo = QuickBooksVendorCreateOperation.storedContactInfo(
            email: quickBooksVendor.PrimaryEmailAddr?.Address ?? draft.email,
            phone: quickBooksVendor.PrimaryPhone?.FreeFormNumber ?? draft.phone
        )
    }

    private func createPayment(for invoice: QuickBooksInvoice, amount: Double, note: String?, paymentMethodRef: QuickBooksReference?) {
        guard let localInvoice = localInvoice(for: invoice) else {
            actionMessage = "This QuickBooks invoice is not linked to a GunnAire invoice. Open it in QuickBooks instead of creating an untracked payment here."
            return
        }
        guard localInvoice.isReadyForPaymentCollection else {
            actionMessage = localInvoice.paymentCollectionBlockedMessage ?? "This invoice is not ready for payment collection."
            return
        }
        let availableBalance = min(
            outstandingQuickBooksBalance(for: invoice),
            localOutstandingBalance(for: localInvoice)
        )
        guard amount > 0, amount <= availableBalance + 0.005 else {
            let balanceLabel = availableBalance.formatted(.currency(code: "USD"))
            actionMessage = "Enter a payment no greater than the open balance of \(balanceLabel)."
            return
        }

        let methodName = paymentMethodRef?.displayName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let recordedMethod = methodName?.isEmpty == false ? methodName : nil
        let previousBalance = localInvoice.quickBooksBalanceDue
        let previousStatus = localInvoice.status
        let localPayment = Payment(
            invoice: localInvoice,
            quickBooksAccountingSyncStatus: "pending",
            quickBooksAccountingSyncDetail: "Saved locally; QuickBooks accounting publication is pending.",
            processorSyncStatus: "recorded",
            amount: amount,
            method: recordedMethod ?? "manual payment",
            notes: note
        )
        modelContext.insert(localPayment)
        localInvoice.applyLocalPaymentAmount(amount)
        localInvoice.status = availableBalance - amount <= 0.005 ? "paid" : "partial"
        do {
            try modelContext.save()
        } catch {
            modelContext.delete(localPayment)
            localInvoice.quickBooksBalanceDue = previousBalance
            localInvoice.status = previousStatus
            actionMessage = "The payment could not be saved locally, so no QuickBooks request was sent: \(error.localizedDescription)"
            return
        }

        performAction(message: "Payment saved locally. Publishing it to QuickBooks...") {
            Task {
                do {
                    guard try await AutomaticPaymentSync.shared.recordRealmProof(
                        for: localPayment, context: modelContext) else {
                        throw AutomaticPaymentSync.SyncError.unverifiedRealm
                    }
                    let result = try await AutomaticPaymentSync.shared
                        .perform(localPayment, context: modelContext, manual: true)
                    try await MainActor.run {
                        try result.validateWorkspace()
                        actionMessage = result.accountingReviewMessage ?? "Payment saved locally and linked to QuickBooks: \(result.value)."
                        syncAllQuickBooksData()
                    }
                } catch {
                    await MainActor.run {
                        isLoading = false
                        actionMessage = "Payment is saved locally, but QuickBooks publication needs attention: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func ensureStandardPaymentMethods() {
        performAction(message: "Ensuring QuickBooks payment methods...") {
            let group = DispatchGroup()
            var failures: [String] = []

            if !hasQuickBooksCardMethod {
                group.enter()
                liveAPI.createPaymentMethod(
                    QuickBooksPaymentMethodCreate(Name: "QuickBooks Card", methodType: "CREDIT_CARD")
                ) { result in
                    DispatchQueue.main.async {
                        if case .failure(let error) = result {
                            failures.append("Card method: \(error.localizedDescription)")
                        }
                        group.leave()
                    }
                }
            }

            if !hasQuickBooksACHMethod {
                group.enter()
                liveAPI.createPaymentMethod(
                    QuickBooksPaymentMethodCreate(Name: "QuickBooks ACH", methodType: "NON_CREDIT_CARD")
                ) { result in
                    DispatchQueue.main.async {
                        if case .failure(let error) = result {
                            failures.append("ACH method: \(error.localizedDescription)")
                        }
                        group.leave()
                    }
                }
            }

            group.notify(queue: .main) {
                if failures.isEmpty {
                    actionMessage = "QuickBooks payment methods are ready."
                } else {
                    actionMessage = failures.joined(separator: "\n")
                }
                syncAllQuickBooksData()
            }
        }
    }

    private func processCardCharge(for invoice: Invoice, amount: Double, cardInput: QuickBooksPaymentsCardInput, note: String?) {
        guard quickBooksPaymentsEnabled else {
            actionMessage = quickBooksPaymentsUnavailableMessage
            return
        }

        performAction(message: "Processing QuickBooks card charge...") {
            Task {
                do {
                    let localPaymentID = UUID()
                    let result = try await QuickBooksPaymentsService.shared.processCardPayment(
                        localPaymentID: localPaymentID,
                        invoice: invoice,
                        amount: amount,
                        cardInput: cardInput,
                        note: note,
                        catalogItems: localCatalogItems
                    )
                    let resolvedCardLast4 = result.charge.card?.number.flatMap { String($0.suffix(4)) }
                    try await MainActor.run {
                        try result.validateWorkspace()
                        modelContext.insert(
                            Payment(
                                id: localPaymentID,
                                invoice: invoice,
                                quickBooksID: result.accountingPayment?.Id,
                                quickBooksChargeID: result.charge.id,
                                quickBooksClientTransID: result.clientTransactionID,
                                collectionAttemptID: localPaymentID,
                                providerPaymentStatus: result.charge.status,
                                quickBooksAccountingSyncStatus: result.accountingError == nil ? "synced" : "needs_attention",
                                quickBooksAccountingSyncDetail: result.accountingError,
                                processorSyncStatus: "captured",
                                processorSyncDetail: nil,
                                amount: amount,
                                method: "card",
                                cardLast4: resolvedCardLast4,
                                authorizationReference: result.charge.authCode,
                                notes: note,
                                processor: OnsitePaymentProcessor.quickBooksPayments.rawValue
                            )
                        )
                        invoice.applyLocalPaymentAmount(amount)
                        let localBalance = localOutstandingBalance(for: invoice)
                        invoice.status = localBalance == 0 ? "paid" : "partial"
                        if let accountingError = result.accountingError {
                            actionMessage = "Charge captured, but accounting sync still needs attention: \(accountingError)"
                        } else {
                            actionMessage = "Card charge captured in QuickBooks Payments."
                        }
                        syncAllQuickBooksData()
                    }
                } catch {
                    await MainActor.run {
                        actionMessage = "QuickBooks card charge needs review: \(error.localizedDescription)"
                        isLoading = false
                    }
                }
            }
        }
    }

    private func storeCard(_ input: QuickBooksPaymentsCardInput, for customer: QuickBooksCustomer) {
        guard quickBooksPaymentsEnabled else {
            actionMessage = quickBooksPaymentsUnavailableMessage
            return
        }

        performAction(message: "Storing QuickBooks card for \(customer.DisplayName)...") {
            Task {
                do {
                    let result = try await QuickBooksPaymentsService.shared.storeCard(input, for: customer)
                    try await MainActor.run {
                        try result.validateWorkspace()
                        let customerScopedCard = result.value.associated(withCustomerID: customer.Id)
                        if let localCustomer = unambiguousLocalCustomer(for: customer),
                           let reference = customerScopedCard.storedPaymentMethodReference() {
                            guard GunnAireCloudKit.usesTestDatabase ||
                                    localCustomer.modelContext?.container === CompanyWorkspaceAccessController.shared.authorizedContainer else {
                                throw WorkspaceProviderAccessError.unavailable
                            }
                            localCustomer.upsertStoredPaymentMethod(reference)
                            do {
                                try modelContext.save()
                                actionMessage = "Stored and linked \(reference.displayLabel) for \(localCustomer.name). Full card details were not saved in GunnAire."
                            } catch {
                                actionMessage = "The card was stored in QuickBooks, but its safe GunnAire customer link could not be saved. Sync and link the customer before recurring billing setup."
                            }
                        } else {
                            actionMessage = "The card was stored in QuickBooks, but no unique local customer mapping was available. Sync or link the customer before recurring billing setup."
                        }
                        syncAllQuickBooksData()
                    }
                } catch {
                    await MainActor.run {
                        actionMessage = "Store card failed: \(error.localizedDescription)"
                        isLoading = false
                    }
                }
            }
        }
    }

    private func refundPayment(_ payment: Payment, amount: Double, note: String?) {
        guard quickBooksPaymentsEnabled else {
            actionMessage = quickBooksPaymentsUnavailableMessage
            return
        }

        performAction(message: "Refunding QuickBooks payment...") {
            Task {
                do {
                    let result = try await QuickBooksPaymentsService.shared.refundPayment(
                        payment: payment,
                        amount: amount,
                        note: note
                    )
                    try await MainActor.run {
                        try result.validateWorkspace()
                        modelContext.insert(
                            Payment(
                                id: result.localPaymentID,
                                invoice: payment.invoice,
                                quickBooksChargeID: result.refund.id,
                                quickBooksClientTransID: result.clientTransactionID,
                                collectionAttemptID: result.localPaymentID,
                                providerPaymentStatus: result.refund.status,
                                quickBooksRefundReceiptID: result.refundReceipt?.Id,
                                quickBooksAccountingSyncStatus: result.accountingError == nil ? "synced" : "needs_attention",
                                quickBooksAccountingSyncDetail: result.accountingError,
                                amount: -amount,
                                method: payment.method,
                                cardLast4: payment.cardLast4,
                                authorizationReference: result.refund.id,
                                notes: note,
                                processor: OnsitePaymentProcessor.quickBooksPayments.rawValue,
                                isRefund: true,
                                refundedPaymentID: payment.id
                            )
                        )
                        payment.invoice.applyLocalPaymentAmount(amount, isRefund: true)
                        let localBalance = localOutstandingBalance(for: payment.invoice)
                        payment.invoice.status = localBalance == 0 ? "paid" : "partial"
                        if let accountingError = result.accountingError {
                            actionMessage = "Refund issued, but refund receipt sync still needs attention: \(accountingError)"
                        } else {
                            actionMessage = "QuickBooks refund completed."
                        }
                        syncAllQuickBooksData()
                    }
                } catch {
                    await MainActor.run {
                        actionMessage = "QuickBooks refund needs review: \(error.localizedDescription)"
                        isLoading = false
                    }
                }
            }
        }
    }

    private func retryQuickBooksFollowUp(for payment: Payment) {
        performAction(message: "Retrying QuickBooks follow-up...") {
            Task {
                do {
                    let result = try await AutomaticPaymentSync.shared
                        .perform(payment, context: modelContext, manual: false)
                    try await MainActor.run {
                        try result.validateWorkspace()
                        actionMessage = result.accountingReviewMessage ?? "QuickBooks accounting follow-up completed."
                        syncAllQuickBooksData()
                    }
                } catch {
                    await MainActor.run {
                        actionMessage = "QuickBooks follow-up needs attention: \(error.localizedDescription)"
                        isLoading = false
                    }
                }
            }
        }
    }

    private func loadPaymentReceipt(for payment: Payment) {
        guard let chargeID = payment.quickBooksChargeID?.trimmingCharacters(in: .whitespacesAndNewlines), !chargeID.isEmpty else {
            actionMessage = "This payment does not have a QuickBooks charge ID."
            return
        }
        guard quickBooksPaymentsEnabled else {
            actionMessage = quickBooksPaymentsUnavailableMessage
            return
        }

        performAction(message: "Loading QuickBooks payment receipt...") {
            liveAPI.fetchPaymentReceipt(id: chargeID) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let receipt):
                        paymentReceipts[chargeID] = receipt
                        actionMessage = "Payment receipt loaded."
                    case .failure(let error):
                        actionMessage = "Payment receipt lookup failed: \(error.localizedDescription)"
                    }
                    isLoading = false
                }
            }
        }
    }

    private func salesLineItem(
        amount: Double,
        note: String?,
        itemRef: QuickBooksReference
    ) -> QuickBooksLineItem {
        QuickBooksLineItem(
            Amount: amount,
            DetailType: "SalesItemLineDetail",
            Description: note,
            SalesItemLineDetail: QuickBooksSalesItemLineDetail(
                ItemRef: itemRef
            )
        )
    }

    private func performAction(message: String, work: @escaping () -> Void) {
        guard isAuthenticated else {
            actionMessage = "QuickBooks is not connected."
            return
        }
        isLoading = true
        actionMessage = nil
        statusMessage = message
        work()
    }

    private func outstandingQuickBooksBalance(for invoice: QuickBooksInvoice) -> Double {
        max(invoice.Balance ?? invoice.TotalAmt, 0)
    }

    private func localOutstandingBalance(for invoice: Invoice) -> Double {
        Invoice.outstandingBalance(for: invoice, payments: localPayments)
    }

    private func localCustomer(for quickBooksCustomer: QuickBooksCustomer) -> Customer? {
        localCustomers.first {
            ($0.quickBooksID == quickBooksCustomer.Id) ||
            $0.name.caseInsensitiveCompare(quickBooksCustomer.DisplayName) == .orderedSame
        }
    }

    private func localCatalogItem(for quickBooksItem: QuickBooksItem) -> Item? {
        let quickBooksID = quickBooksItem.Id.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = QuickBooksCatalogMappingIntegrity.linkedItems(to: quickBooksID, in: localCatalogItems)
        return matches.count == 1 ? matches[0] : nil
    }

    private func resolveCatalogMappingConflict(
        _ conflict: QuickBooksCatalogMappingConflict,
        keeping canonicalItem: Item
    ) {
        catalogMappingResolutionCandidateID = nil
        do {
            let unlinkedItems = try QuickBooksCatalogMappingIntegrity.resolve(
                conflict,
                keeping: canonicalItem
            )
            try modelContext.save()
            showCatalogReconciliationQueue = true
            showCatalogPublicationQueue = true
            let unlinkedNames = unlinkedItems.map(\.name).joined(separator: ", ")
            actionMessage = "Kept \(canonicalItem.name) as the only GunnAire link to QBO \(conflict.quickBooksID). Unlinked for separate review: \(unlinkedNames)."
        } catch {
            actionMessage = "Could not resolve the catalog mapping: \(error.localizedDescription)"
        }
    }

    private func reconciliationValue(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func pricebookReviewRow(for item: Item) -> some View {
        let documentImpact = PricebookReviewQueue.documentImpact(
            for: item,
            estimates: localEstimates,
            invoices: localInvoices
        )
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.headline)
                    if let description = item.itemDescription, !description.isEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(item.unitPrice, format: .currency(code: "USD"))
                    .font(.subheadline.weight(.semibold))
            }

            Text(pricebookReviewDetails(for: item).joined(separator: " • "))
                .font(.caption2)
                .foregroundStyle(.secondary)

            Label(
                documentImpact.summary,
                systemImage: documentImpact.totalCount == 0
                    ? "doc.badge.ellipsis"
                    : "doc.badge.clock"
            )
            .font(.caption)
            .foregroundStyle(documentImpact.totalCount == 0 ? Color.secondary : Color.orange)
            .accessibilityIdentifier("PricebookReviewImpact-\(item.id.uuidString)")

            ViewThatFits(in: .horizontal) {
                HStack {
                    pricebookReviewButtons(for: item)
                }
                VStack(alignment: .leading) {
                    pricebookReviewButtons(for: item)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func pricebookReviewDetails(for item: Item) -> [String] {
        let details: [String?] = [
            item.itemType.rawValue,
            item.sku.map { "SKU \($0)" },
            item.purchaseCost.map { "Cost \($0.formatted(.currency(code: "USD")))" },
            item.isTaxable ? "Taxable" : "Non-taxable",
            item.pricebookCreatedByEmail.map { "Created by \($0)" }
        ]
        return details.compactMap { $0 }
    }

    @ViewBuilder
    private func pricebookReviewButtons(for item: Item) -> some View {
        Button("Review & Edit") {
            catalogItemBeingEdited = item
        }
        .buttonStyle(.bordered)
        .disabled(activePricebookReviewID != nil || activeCatalogPublicationID != nil)
        .accessibilityIdentifier("ReviewPricebookItem-\(item.id.uuidString)")

        Button(
            activePricebookReviewID == item.id
                ? "Approving..."
                : pricebookApprovalButtonTitle(for: item)
        ) {
            requestPricebookApproval(item)
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.brandGold)
        .foregroundStyle(Color.primaryBlack)
        .disabled(activePricebookReviewID != nil || activeCatalogPublicationID != nil)
        .accessibilityIdentifier("ApprovePricebookItem-\(item.id.uuidString)")
    }

    private func pricebookApprovalButtonTitle(for item: Item) -> String {
        guard isAuthenticated else { return "Approve for Pricebook" }
        return item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? "Approve & Compare"
            : "Approve & Publish"
    }

    private func companyPricebookSyncTint(_ disposition: CompanyPricebookSyncDisposition) -> Color {
        switch disposition {
        case .synchronized:
            .green
        case .publicationPending:
            .secondary
        case .comparisonPending, .needsAttention:
            .orange
        }
    }

    @ViewBuilder
    private func catalogReconciliationButtons(for entry: QuickBooksCatalogReconciliationEntry) -> some View {
        catalogPublicationReviewButton(entry.localItem)
        Button("Edit Staged Changes") {
            catalogItemBeingEdited = entry.localItem
        }
        .buttonStyle(.bordered)

        Button("Use QuickBooks Version") {
            useQuickBooksCatalogVersion(entry)
        }
        .buttonStyle(.bordered)
        .disabled(catalogTask != nil || catalogLifecycle.activeID != nil)
        .accessibilityIdentifier("UseQuickBooksCatalogVersion-\(entry.localItem.id.uuidString)")

        Button(activeCatalogReconciliationID == entry.localItem.id ? "Publishing..." : "Publish GunnAire Version") {
            publishGunnAireCatalogVersion(entry)
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.brandGold)
        .foregroundStyle(Color.primaryBlack)
        .disabled(
            catalogTask != nil ||
            catalogLifecycle.activeID != nil ||
            !QuickBooksCatalogReconciliation.canPublish(
                localItem: entry.localItem,
                currentRemoteItem: entry.remoteItem
            )
        )
        .accessibilityIdentifier("PublishGunnAireCatalogVersion-\(entry.localItem.id.uuidString)")
    }

    private func catalogPublicationReviewButton(_ item: Item) -> some View {
        Button("Catalog publication review") { catalogPublicationBeingReviewed = item }
            .buttonStyle(.bordered)
            .disabled(catalogTask != nil || catalogLifecycle.activeID != nil)
            .accessibilityIdentifier("ReviewCatalogPublications-\(item.id.uuidString)")
    }

    private func catalogPublishBlockedReason(for entry: QuickBooksCatalogReconciliationEntry) -> String? {
        do {
            _ = try QuickBooksCatalogReconciliation.updatePayload(
                localItem: entry.localItem,
                currentRemoteItem: entry.remoteItem
            )
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func useQuickBooksCatalogVersion(_ entry: QuickBooksCatalogReconciliationEntry) {
        startCatalogWorkflow(entry.localItem, mode: .useProvider(entry.remoteItem))
    }

    private func publishGunnAireCatalogVersion(_ entry: QuickBooksCatalogReconciliationEntry) {
        startCatalogWorkflow(entry.localItem, mode: .update(entry.remoteItem))
    }

    private func unambiguousLocalCustomer(for quickBooksCustomer: QuickBooksCustomer) -> Customer? {
        if let exact = localCustomers.first(where: { $0.quickBooksID == quickBooksCustomer.Id }) {
            return exact
        }
        let nameMatches = localCustomers.filter {
            $0.name.caseInsensitiveCompare(quickBooksCustomer.DisplayName) == .orderedSame
        }
        return nameMatches.count == 1 ? nameMatches[0] : nil
    }

    private func reconcileStoredPaymentMethodReferences(_ cards: [QuickBooksPaymentsCardRecord], context: ModelContext) throws {
        let reconciledAt = Date()
        let referencesByCustomerID = Dictionary(
            grouping: cards.compactMap { $0.storedPaymentMethodReference(updatedAt: reconciledAt) },
            by: \.providerCustomerID
        )
        let savedCustomers = try context.fetch(FetchDescriptor<Customer>())
        for quickBooksCustomer in customers {
            let matches = savedCustomers.filter { $0.quickBooksID == quickBooksCustomer.Id }
            guard matches.count == 1, let localCustomer = matches.first else { continue }
            localCustomer.reconcileQuickBooksStoredPaymentMethods(
                referencesByCustomerID[quickBooksCustomer.Id] ?? [],
                providerCustomerID: quickBooksCustomer.Id,
                reconciledAt: reconciledAt
            )
        }
        try context.save()
    }

    private func localInvoice(for quickBooksInvoice: QuickBooksInvoice) -> Invoice? {
        QuickBooksTrackedPaymentPolicy.linkedLocalInvoice(
            for: quickBooksInvoice,
            in: localInvoices
        )
    }

    private func retryLocalEstimatePublication(_ estimate: Estimate) {
        guard activeLocalEstimatePublicationID == nil else { return }
        retryBillingPublication(.estimate(estimate))
    }

    private func retryLocalInvoicePublication(_ invoice: Invoice) {
        guard activeLocalInvoicePublicationID == nil else { return }
        retryBillingPublication(.invoice(invoice))
    }

    private func retryBillingPublication(_ document: QuickBooksBillingDocument) {
        let owner = QuickBooksSyncLifecycle()
        let key = "\(document.label)-\(document.id)"
        guard billingPublicationLifecycles[key] == nil else { return }
        billingPublicationLifecycles[key] = owner
        do {
            let selectedItemCapture: QuickBooksSelectedItemCapture?
            if case .estimate = document {
                let selected = Set(CatalogLineItemSnapshot.decoded(from: document.snapshotJSON)
                    .flatMap { [$0.catalogItemID] + $0.soldLeaves.map(\.catalogItemID) })
                guard !selected.isEmpty, selected.count <= 20 else { throw QuickBooksBillingWorkflowError.changed }
                guard let ready = try estimateSyncGate.takeOrPrepare(document: document,
                    context: modelContext, prepare: {
                        try QuickBooksSelectedItemCapture(document: document,
                            items: localCatalogItems.filter { selected.contains($0.id) }, context: modelContext)
                    }) else {
                    billingPublicationLifecycles.removeValue(forKey: key)
                    actionMessage = "Selected estimate items are prepared. Tap Sync Saved Estimate again to send this unchanged draft to QuickBooks."
                    return
                }
                selectedItemCapture = ready
            } else { selectedItemCapture = nil }
            let preparation = try SharedBillingPreparation(document: document, context: modelContext,
                isCurrent: { billingPublicationLifecycles[key] === owner },
                requiresAdministrator: true, selectedItemCapture: selectedItemCapture)
            switch document {
            case .invoice: activeLocalInvoicePublicationID = document.id
            case .estimate: activeLocalEstimatePublicationID = document.id
            }
            actionMessage = "Checking the saved document in QuickBooks..."
            Task { @MainActor in
                var workflow: QuickBooksBillingWorkflow?
                defer {
                    owner.cancel()
                    if billingPublicationLifecycles[key] === owner {
                        billingPublicationLifecycles.removeValue(forKey: key)
                        switch document {
                        case .invoice: activeLocalInvoicePublicationID = nil
                        case .estimate: activeLocalEstimatePublicationID = nil
                        }
                    }
                }
                do {
                    let prepared = try await preparation.makeWorkflow(lifecycle: owner)
                    // The operator's retry is an explicit review: bind or verify
                    // the original company before any provider write. A wrong
                    // company stops here and leaves the document unchanged.
                    try await AutomaticOutboundSync.bindExplicitlyReviewed(prepared)
                    workflow = prepared
                    let workflow = prepared
                    try await workflow.run.perform {
                        await accountingConfigurationStore.refresh(realmID: workflow.run.workflow.realmID,
                            environment: workflow.run.workflow.environment, validate: workflow.check)
                    }
                    let outcome = try await workflow.execute(configuration: accountingConfigurationStore.configuration(
                        for: workflow.run.workflow.realmID, environment: workflow.run.workflow.environment))
                    try workflow.check()
                    if let remote = outcome.invoice {
                        if let index = invoices.firstIndex(where: { $0.Id == remote.Id }) { invoices[index] = remote }
                        else { invoices.insert(remote, at: 0) }
                    }
                    if let remote = outcome.estimate {
                        if let index = estimates.firstIndex(where: { $0.Id == remote.Id }) { estimates[index] = remote }
                        else { estimates.insert(remote, at: 0) }
                    }
                    actionMessage = outcome.message
                    if !outcome.queued {
                        do { try await workflow.uploadLinkedAttachments() }
                        catch { actionMessage = outcome.message + " Supporting files remain pending: " + error.localizedDescription }
                    }
                } catch {
                    guard billingPublicationLifecycles[key] === owner else { return }
                    guard let workflow else { actionMessage = error.localizedDescription; return }
                    do { try workflow.recordFailure(error) }
                    catch QuickBooksBillingWorkflowError.saveFailed {
                        actionMessage = QuickBooksBillingWorkflowError.saveFailed.localizedDescription
                        return
                    } catch { /* Do not stamp changed models with a late failure. */ }
                    actionMessage = workflow.failureMessage(error)
                }
            }
        } catch {
            if billingPublicationLifecycles[key] === owner { billingPublicationLifecycles.removeValue(forKey: key) }
            actionMessage = error.localizedDescription
        }
    }

    private func quickBooksCustomer(for estimate: QuickBooksEstimate) -> QuickBooksCustomer? {
        customers.first { $0.Id == estimate.CustomerRef.value }
    }

    private func estimateEmailAddress(for estimate: QuickBooksEstimate) -> String? {
        let candidates = [
            estimate.BillEmail?.Address,
            quickBooksCustomer(for: estimate)?.PrimaryEmailAddr?.Address
        ]
        return candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private func sendEstimateEmail(_ estimate: QuickBooksEstimate) {
        guard let emailAddress = estimateEmailAddress(for: estimate) else {
            actionMessage = "Add an email address to this QuickBooks customer before sending the estimate."
            return
        }
        activeEmailEstimateID = estimate.Id
        actionMessage = "Sending estimate \(estimate.DocNumber ?? estimate.Id) to \(emailAddress)..."
        sendCreatedEstimateEmail(estimate, to: emailAddress)
    }

    private func sendCreatedEstimateEmail(_ estimate: QuickBooksEstimate, to emailAddress: String?) {
        Task { @MainActor in
            do {
                let matches = localEstimates.filter { $0.quickBooksID == estimate.Id }
                guard matches.count == 1, let local = matches.first,
                      local.customer?.quickBooksID == estimate.CustomerRef.value else {
                    throw QuickBooksBillingWorkflowError.customerConflict
                }
                let workflow = try await QuickBooksCustomerEmailWorkflow.authorized(context: modelContext,
                    document: .estimate(local), recipient: emailAddress)
                try workflow.prepare()
                try await workflow.validateAuthorization()
                liveAPI.sendEstimateAuthorized(id: estimate.Id, to: workflow.recipient,
                    expectedCustomerID: workflow.quickBooksCustomerID,
                    validateCurrent: { try workflow.validateSend() },
                    validateSendAsync: { try await workflow.validateSendAsync() }) { result in
                    Task { @MainActor in
                        actionMessage = await workflow.finishAuthorized(result.map { _ in () })
                        isLoading = false
                        activeEmailEstimateID = nil
                    }
                }
            } catch {
                actionMessage = error.localizedDescription
                isLoading = false
                activeEmailEstimateID = nil
            }
        }
    }

    private func quickBooksCustomer(for invoice: QuickBooksInvoice) -> QuickBooksCustomer? {
        customers.first { $0.Id == invoice.CustomerRef.value }
    }

    private func invoiceEmailAddress(for invoice: QuickBooksInvoice) -> String? {
        let candidates = [
            invoice.BillEmail?.Address,
            quickBooksCustomer(for: invoice)?.PrimaryEmailAddr?.Address
        ]
        return candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private func sendInvoiceEmail(_ invoice: QuickBooksInvoice) {
        guard let emailAddress = invoiceEmailAddress(for: invoice) else {
            actionMessage = "Add an email address to this QuickBooks customer before sending the invoice."
            return
        }
        activeEmailInvoiceID = invoice.Id
        actionMessage = "Sending invoice \(invoice.DocNumber ?? invoice.Id) to \(emailAddress)..."
        sendCreatedInvoiceEmail(invoice, to: emailAddress)
    }

    private func sendCreatedInvoiceEmail(_ invoice: QuickBooksInvoice, to emailAddress: String?) {
        Task { @MainActor in
            do {
                let matches = localInvoices.filter { $0.quickBooksID == invoice.Id }
                guard matches.count == 1, let local = matches.first,
                      local.customer?.quickBooksID == invoice.CustomerRef.value else {
                    throw QuickBooksBillingWorkflowError.customerConflict
                }
                let workflow = try await QuickBooksCustomerEmailWorkflow.authorized(context: modelContext,
                    document: .invoice(local), recipient: emailAddress)
                try workflow.prepare()
                try await workflow.validateAuthorization()
                liveAPI.sendInvoiceAuthorized(id: invoice.Id, to: workflow.recipient,
                    expectedCustomerID: workflow.quickBooksCustomerID,
                    validateCurrent: { try workflow.validateSend() },
                    validateSendAsync: { try await workflow.validateSendAsync() }) { result in
                    Task { @MainActor in
                        actionMessage = await workflow.finishAuthorized(result.map { _ in () })
                        isLoading = false
                        activeEmailInvoiceID = nil
                    }
                }
            } catch {
                actionMessage = error.localizedDescription
                isLoading = false
                activeEmailInvoiceID = nil
            }
        }
    }

    private func localServiceCall(for invoice: Invoice) -> ServiceCall? {
        guard let serviceCallID = invoice.serviceCallID else { return nil }
        return serviceCalls.first(where: { $0.id == serviceCallID })
    }

    private func localServiceCall(for estimate: Estimate) -> ServiceCall? {
        guard let serviceCallID = estimate.serviceCallID else { return nil }
        return serviceCalls.first(where: { $0.id == serviceCallID })
    }

    private func liveInvoiceURL(for invoice: QuickBooksInvoice) -> URL? {
        guard let realmID = QuickBooksDataAPI.shared.realmID else { return nil }
        return URL(string: "https://app.qbo.intuit.com/app/invoice?txnId=\(invoice.Id)&txnType=Invoice&companyId=\(realmID)")
    }

    @ViewBuilder
    private func transactionBlock(title: String, name: String, amount: Double, dateText: String?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(name)
                    .font(.subheadline)
                if let dateText, !dateText.isEmpty {
                    Text(dateText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            Text(amount, format: .currency(code: "USD"))
                .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func emptyState(_ text: String) -> some View {
        Text(text)
            .foregroundColor(.secondary)
            .italic()
    }

    private func filtered<T>(_ values: [T], query: String, text: (T) -> [String?]) -> [T] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedQuery.isEmpty else { return values }
        return values.filter { value in
            text(value)
                .compactMap { $0?.lowercased() }
                .contains { $0.contains(trimmedQuery) }
        }
    }

    private static var defaultSyncResourceStatuses: [QuickBooksSyncResourceStatus] {
        [
            QuickBooksSyncResourceStatus(id: "customers", name: "Customers", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "catalog", name: "Catalog", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "accounts", name: "Chart of Accounts", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "mappings", name: "Accounting Mappings", lane: "Accounting", required: false, state: .idle, detail: "Not checked this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "estimates", name: "Estimates", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "invoices", name: "Invoices", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "vendors", name: "Vendors", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "payments", name: "Payments", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "salesReceipts", name: "Sales Receipts", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "deposits", name: "Deposits", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "bills", name: "Bills", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "vendorCredits", name: "Vendor Credits", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "purchases", name: "Purchases", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "paymentMethods", name: "Payment Methods", lane: "Accounting", required: true, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil),
            QuickBooksSyncResourceStatus(id: "storedCards", name: "Stored Cards", lane: "Payments", required: false, state: .idle, detail: "Not synced this session.", count: nil, updatedAt: nil)
        ]
    }

    private func resetSyncStatusesForRun() {
        let now = Date()
        syncResourceStatuses = Self.defaultSyncResourceStatuses.map { status in
            QuickBooksSyncResourceStatus(
                id: status.id,
                name: status.name,
                lane: status.lane,
                required: status.required,
                // Waiting, not loading. Only the resource actually being
                // fetched is `.syncing`, so a pass that stops early can tell a
                // resource it interrupted from one it never reached.
                state: .idle,
                detail: "Waiting for QuickBooks...",
                count: nil,
                updatedAt: now
            )
        }
    }

    private func markAllSyncStatusesFailed(_ detail: String) {
        let now = Date()
        syncResourceStatuses = syncResourceStatuses.map { status in
            QuickBooksSyncResourceStatus(
                id: status.id,
                name: status.name,
                lane: status.lane,
                required: status.required,
                state: status.required ? .failed : .warning,
                detail: detail,
                count: nil,
                updatedAt: now
            )
        }
    }

    /// A run that stops part-way used to rewrite every row, including the
    /// ones that had already synced, with the same sentence, so the owner saw
    /// "almost done, then everything red" with no indication of where it
    /// stopped. Finished rows keep their result and counts; the row that was
    /// in progress carries the failure; rows never reached say so. The local
    /// import gate is unchanged and still requires every required resource.
    private func markSyncStatusesAfterRunFailure(_ detail: String) {
        let now = Date()
        let stoppedAt = syncResourceStatuses.first { $0.state == .syncing }?.name
        let stoppedSuffix = stoppedAt.map { " at \($0)" } ?? ""
        syncResourceStatuses = syncResourceStatuses.map { status in
            var status = status
            switch status.state {
            case .success:
                status.detail = "Synced before the run stopped\(stoppedSuffix)."
            case .syncing:
                status.state = status.required ? .failed : .warning
                status.detail = detail
                status.count = nil
            case .idle:
                // Never reached, so it read nothing and proves nothing. It is
                // reported as not attempted rather than failed, which used to
                // send the owner hunting a provider fault that did not exist.
                // This covers the derived Accounting Mappings phase too: it is
                // computed from resources this run never finished reading, so
                // it was likewise never attempted.
                status.state = .notAttempted
                status.detail = "Not reached: the run stopped\(stoppedSuffix)."
                status.count = nil
            case .warning, .failed, .notAttempted:
                break // keeps its own, more specific message
            }
            status.updatedAt = now
            return status
        }
    }

    /// Applies one orchestrator status transition to the display rows.
    ///
    /// This is where a required resource becomes a failure and an optional one
    /// a warning, so that distinction stays exactly where it was. A resource
    /// the pass never reached is `.notAttempted` instead: it read nothing, and
    /// calling that a failure sent the owner hunting a provider fault that did
    /// not exist. Sales receipts and deposits run last, so they were the rows
    /// most often mislabelled.
    private func applySyncStatusChange(_ change: QuickBooksResourceSyncOrchestrator.StatusChange) {
        switch change {
        case let .loading(id):
            updateSyncStatus(id: id, state: .syncing, detail: "Loading...", count: nil)
        case let .loaded(id, count):
            updateSyncStatus(id: id, state: .success, detail: "Loaded \(count) records.", count: count)
        case let .failed(id, message):
            let required = syncResourceStatuses.first(where: { $0.id == id })?.required ?? true
            updateSyncStatus(id: id, state: required ? .failed : .warning, detail: message, count: nil)
        case let .skipped(id, message):
            updateSyncStatus(id: id, state: .warning, detail: message, count: 0)
        case let .notAttempted(id, message):
            updateSyncStatus(id: id, state: .notAttempted, detail: message, count: nil)
        }
    }

    private func updateSyncStatus(id: String, state: QuickBooksSyncState, detail: String, count: Int?) {
        guard let index = syncResourceStatuses.firstIndex(where: { $0.id == id }) else { return }
        syncResourceStatuses[index].state = state
        syncResourceStatuses[index].detail = detail
        syncResourceStatuses[index].count = count
        syncResourceStatuses[index].updatedAt = Date()
    }

    private func finishQuickBooksResourceSync(_ syncRun: QuickBooksSyncRun, context: ModelContext,
                                              webhookEventIDs: [String], with failures: [String],
                                              pass: QuickBooksSyncPass,
                                              alertsUnavailable: String?) async throws {
        try syncRun.check()
        guard !quickBooksReconnectRequired else {
            statusMessage = "Reconnect QuickBooks in Settings before syncing again."
            actionMessage = failures.first
            return
        }

        var completedFailures = failures
        let successfulResources = syncRun.successfulResourceIDs
        let receivedCustomers = QuickBooksSnapshotImportPolicy.records(customers, resource: "customers",
            successfulResourceIDs: successfulResources)
        var customerSelection: QuickBooksCustomerAgreement.Selection?
        do {
            let catalogHistory = try await syncRun.prepareLocalImport()
            try syncRun.commit {
                let selection = try QuickBooksAutomaticSync.shared.customerSelection(receivedCustomers, context: context)
                customerSelection = selection
                try QuickBooksLocalSync.importSnapshot(
                    customers: selection.importable,
                    items: QuickBooksSnapshotImportPolicy.records(items, resource: "catalog", successfulResourceIDs: successfulResources),
                    estimates: QuickBooksSnapshotImportPolicy.records(estimates, resource: "estimates", successfulResourceIDs: successfulResources),
                    invoices: QuickBooksSnapshotImportPolicy.records(invoices, resource: "invoices", successfulResourceIDs: successfulResources),
                    payments: QuickBooksSnapshotImportPolicy.records(payments, resource: "payments", successfulResourceIDs: successfulResources),
                    vendors: QuickBooksSnapshotImportPolicy.records(vendors, resource: "vendors", successfulResourceIDs: successfulResources),
                    into: context,
                    catalogHistory: catalogHistory
                )
                if successfulResources.contains("storedCards") {
                    try reconcileStoredPaymentMethodReferences(storedCards, context: context)
                }
            }
        } catch {
            try syncRun.check()
            completedFailures.append("Local app sync: \(error.localizedDescription)")
        }
        if let customerSelection {
            completedFailures += try await QuickBooksAutomaticSync.shared.finishRequestedImport(
                receivedCustomers, selection: customerSelection, run: syncRun, context: context)
        }

        // Bulk Invoice/Payment pages cannot replace a scoped saved observation.
        // Reread after local import, including a committed import with warnings.
        let importedInvoices = QuickBooksSnapshotImportPolicy.records(invoices, resource: "invoices",
            successfulResourceIDs: successfulResources)
        let importedPayments = QuickBooksSnapshotImportPolicy.records(payments, resource: "payments",
            successfulResourceIDs: successfulResources)
        let affectedIDs = Set(importedInvoices.map(\.Id)).union(importedPayments.flatMap {
            QuickBooksPaymentAllocation.amountsByInvoiceID(for: $0).keys
        })
        let pendingChecks = try await FieldPaymentReceiptRefresh.afterImport(context: context,
            invoiceIDs: affectedIDs, check: { try syncRun.check() })
        if pendingChecks > 0 {
            completedFailures.append("\(pendingChecks) saved invoice accounting check(s) still need review. In Invoices, expand Saved accounting check and choose Refresh accounting check.")
        }

        try syncRun.check()
        // Name what never ran. A resource the pass did not reach read nothing,
        // so it must be reported separately from one that failed; sales
        // receipts and deposits run last and were the usual casualties.
        let resourceNames = Dictionary(syncResourceStatuses.map { ($0.id, $0.name) },
                                       uniquingKeysWith: { first, _ in first })
        // The ledger gate lives in `syncRun.prepareLocalImport()`, which refuses
        // unless every change entity succeeded, and per-resource filtering
        // handles the case with no shared history. Both are keyed on the change
        // entities alone, so stored cards being skipped never withholds the
        // accounting snapshot from an accounting-only company.
        let completion = QuickBooksSyncPass.completion(
            failures: completedFailures,
            notAttemptedSummary: pass.notAttemptedSummary(names: resourceNames),
            alertsUnavailable: alertsUnavailable,
            hasPendingAlerts: !webhookEventIDs.isEmpty
        )
        statusMessage = completion.statusMessage
        if let note = completion.alertRetentionNote { webhookStatusMessage = note }
        if completion.recordsSuccessfulSyncDate {
            let now = Date()
            lastSuccessfulSyncAt = now
            if let key = syncRun.workflow.successfulSyncDateKey {
                UserDefaults.standard.set(now, forKey: key)
            }
        }
    }

    /// The outcome of reading the shared server's change alerts.
    ///
    /// An unreadable alert list is carried forward rather than swallowed: it
    /// does not stop the resource reads, which are independent of it, but it
    /// does make the run incomplete, so it can no longer look like a clean
    /// sync that simply had no alerts.
    private struct QuickBooksWebhookRead {
        var events: [BackendQuickBooksWebhookEvent] = []
        var unavailable: String?
    }

    @MainActor
    private func loadQuickBooksWebhookEvents(_ syncRun: QuickBooksSyncRun) async throws -> QuickBooksWebhookRead {
        try syncRun.check()
        guard GunnAireBackendService.isConfigured else {
            webhookStatusMessage = "Shared-server change alerts are not configured."
            return QuickBooksWebhookRead()
        }
        isLoadingWebhookEvents = true
        defer {
            if syncLifecycle.isCurrent(syncRun) { isLoadingWebhookEvents = false }
        }
        do {
            let events = try await syncRun.perform {
                try await GunnAireBackendService.fetchQuickBooksWebhookEvents()
            }
            try syncRun.commit { quickBooksWebhookEvents = events }
            webhookStatusMessage = events.isEmpty
                ? "No pending QuickBooks changes reported by the server." : nil
            return QuickBooksWebhookRead(events: events)
        } catch {
            try syncRun.check()
            // A refused administrator or a moved connection stops the whole run
            // rather than becoming one more warning; nothing further is read.
            if QuickBooksSyncPass.haltReason(for: error) != nil { throw error }
            webhookStatusMessage = "QuickBooks change alerts need attention in Shared Server Readiness."
            return QuickBooksWebhookRead(
                unavailable: "Change alerts: " + userFacingQuickBooksMessage(for: error))
        }
    }

    private func userFacingQuickBooksMessage(for error: Error) -> String {
        if let qbError = error as? QuickBooksDataAPI.QBError {
            return qbError.localizedDescription
        }
        return error.localizedDescription
    }

    /// For a shared accounting history failure, the server's own status,
    /// code and staff message (or the device transport error) recorded by the
    /// change-history client during this run. Empty for every other error.
    private func changeHistoryFailureSuffix(for error: Error) -> String {
        // Only a failure recorded during this run: the diagnostics are shared
        // with the billing catalog refresh, which must not be attributed here.
        guard error is QuickBooksChangeHistoryError,
              let failure = QuickBooksChangeHistoryDiagnostics.lastFailure,
              failure.at >= (lastSyncStartedAt ?? .distantPast) else { return "" }
        lastChangeHistoryFailure = failure
        return failure.detailSuffix
    }

    @ViewBuilder
    private func syncResourceRow(_ status: QuickBooksSyncResourceStatus) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: status.state.icon)
                .foregroundStyle(status.state.tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(status.name)
                        .font(.subheadline)
                    Spacer()
                    if let count = status.count {
                        Text("\(count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(status.detail)
                    .font(.caption)
                    .foregroundStyle(status.state == .failed ? .red : .secondary)
                    .lineLimit(3)
            }
        }
    }

    @ViewBuilder
    private func summaryRow(title: String, count: Int, amount: Double? = nil) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let amount {
                Text("\(count) | \(amount.formatted(.currency(code: "USD")))")
                    .foregroundColor(.secondary)
            } else {
                Text("\(count)")
                    .foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private func connectionRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

enum QuickBooksManagementWorkspace: String, CaseIterable, Identifiable {
    case overview
    case sales
    case expenses
    case payments

    var id: String { rawValue }

    var label: String {
        switch self {
        case .overview: "Overview"
        case .sales: "Sales"
        case .expenses: "Expenses"
        case .payments: "Payments"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .sales: "doc.text"
        case .expenses: "cart"
        case .payments: "creditcard"
        }
    }

    var guidance: String {
        switch self {
        case .overview:
            "Review the company realm, authorization health, resource status, and latest sync."
        case .sales:
            "Work with customers, catalog items, estimates, invoices, and walk-in sales."
        case .expenses:
            "Review vendors, bills, and purchases without mixing them into sales activity."
        case .payments:
            "Review invoice payments, methods, deposits, stored cards, charges, and refunds."
        }
    }
}

#Preview {
    QuickBooksManagementView()
}

private struct QuickBooksDocumentComposeView: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let customerRefs: [QuickBooksReference]
    let onCreate: (QuickBooksReference, Double, String?) -> Void

    @State private var selectedCustomerID: String?
    @State private var amountText = ""
    @State private var note = ""

    private var customerOptions: [SearchableDropdownOption] {
        customerRefs.map { SearchableDropdownOption(id: $0.value, title: $0.displayName, subtitle: $0.value) }
    }

    private var selectedCustomer: QuickBooksReference? {
        if let selectedCustomerID, let match = customerRefs.first(where: { $0.value == selectedCustomerID }) {
            return match
        }
        return customerRefs.first
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(title) {
                    if customerRefs.isEmpty {
                        Text("Sync QuickBooks customers first.")
                            .foregroundColor(.secondary)
                    } else {
                        SearchableDropdownPicker(
                            title: "Customer",
                            options: customerOptions,
                            selectedID: $selectedCustomerID,
                            placeholder: "Choose customer"
                        )
                    }

                    TextField("Amount", text: $amountText)
                        .keyboardType(.decimalPad)
                    TextField("Notes", text: $note)
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        guard let selectedCustomer, let amount = Double(amountText), amount > 0 else { return }
                        onCreate(selectedCustomer, amount, note.isEmpty ? nil : note)
                        dismiss()
                    }
                    .disabled(selectedCustomer == nil || Double(amountText) == nil)
                }
            }
            .onAppear {
                selectedCustomerID = selectedCustomerID ?? customerRefs.first?.value
            }
        }
    }
}

private struct QuickBooksBillComposeView: View {
    @Environment(\.dismiss) private var dismiss

    let vendorRefs: [QuickBooksReference]
    let onCreate: (QuickBooksReference, Double, String?) -> Void

    @State private var selectedVendorID: String?
    @State private var amountText = ""
    @State private var note = ""
    @State private var showingCreateConfirmation = false

    private var vendorOptions: [SearchableDropdownOption] {
        vendorRefs.map { SearchableDropdownOption(id: $0.value, title: $0.displayName, subtitle: $0.value) }
    }

    private var selectedVendor: QuickBooksReference? {
        if let selectedVendorID, let match = vendorRefs.first(where: { $0.value == selectedVendorID }) {
            return match
        }
        return vendorRefs.first
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Create Bill") {
                    Text("Use this only for an ad hoc expense that has no GunnAire purchase order. For supplier invoices tied to received material, use Receipts & Bills → Purchasing so three-way review and duplicate recovery are preserved.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    if vendorRefs.isEmpty {
                        Text("Sync QuickBooks vendors first.")
                            .foregroundColor(.secondary)
                    } else {
                        SearchableDropdownPicker(
                            title: "Vendor",
                            options: vendorOptions,
                            selectedID: $selectedVendorID,
                            placeholder: "Choose vendor"
                        )
                    }

                    TextField("Amount", text: $amountText)
                        .keyboardType(.decimalPad)
                    TextField("Notes", text: $note)
                }
            }
            .navigationTitle("Create Bill")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Review") {
                        showingCreateConfirmation = true
                    }
                    .disabled(selectedVendor == nil || (Double(amountText) ?? 0) <= 0)
                }
            }
            .onAppear {
                selectedVendorID = selectedVendorID ?? vendorRefs.first?.value
            }
            .confirmationDialog(
                "Create ad hoc QuickBooks Bill?",
                isPresented: $showingCreateConfirmation,
                titleVisibility: .visible
            ) {
                Button("Create Bill") {
                    guard let selectedVendor, let amount = Double(amountText), amount > 0 else { return }
                    onCreate(selectedVendor, amount, note.isEmpty ? nil : note)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Vendor: \(selectedVendor?.displayName ?? "Not selected")\nAmount: \((Double(amountText) ?? 0).formatted(.currency(code: "USD")))\n\nThis creates an unpaid bill directly in QuickBooks and is not linked to a GunnAire purchase order.")
            }
        }
    }
}

private struct QuickBooksPurchaseComposeView: View {
    @Environment(\.dismiss) private var dismiss

    let vendorRefs: [QuickBooksReference]
    let onCreate: (QuickBooksReference, Double, String?, String) -> Void

    @State private var selectedVendorID: String?
    @State private var amountText = ""
    @State private var note = ""
    @State private var paymentType = "Cash"

    private var vendorOptions: [SearchableDropdownOption] {
        vendorRefs.map { SearchableDropdownOption(id: $0.value, title: $0.displayName, subtitle: $0.value) }
    }

    private var selectedVendor: QuickBooksReference? {
        if let selectedVendorID, let match = vendorRefs.first(where: { $0.value == selectedVendorID }) {
            return match
        }
        return vendorRefs.first
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Create Purchase") {
                    if vendorRefs.isEmpty {
                        Text("Sync QuickBooks vendors first.")
                            .foregroundColor(.secondary)
                    } else {
                        SearchableDropdownPicker(
                            title: "Vendor",
                            options: vendorOptions,
                            selectedID: $selectedVendorID,
                            placeholder: "Choose vendor"
                        )
                    }

                    Menu {
                        Button("Cash") { paymentType = "Cash" }
                        Button("Check") { paymentType = "Check" }
                        Button("Credit Card") { paymentType = "CreditCard" }
                    } label: {
                        HStack {
                            Text("Payment Type")
                            Spacer()
                            Text(paymentType == "CreditCard" ? "Credit Card" : paymentType)
                                .foregroundColor(.secondary)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                        }
                    }

                    TextField("Amount", text: $amountText)
                        .keyboardType(.decimalPad)
                    TextField("Notes", text: $note)
                }
            }
            .navigationTitle("Create Purchase")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        guard let selectedVendor, let amount = Double(amountText), amount > 0 else { return }
                        onCreate(selectedVendor, amount, note.isEmpty ? nil : note, paymentType)
                        dismiss()
                    }
                    .disabled(selectedVendor == nil || Double(amountText) == nil)
                }
            }
            .onAppear {
                selectedVendorID = selectedVendorID ?? vendorRefs.first?.value
            }
        }
    }
}

private struct QuickBooksPaymentComposeView: View {
    @Environment(\.dismiss) private var dismiss

    let invoices: [QuickBooksInvoice]
    let paymentMethods: [QuickBooksPaymentMethod]
    let onAdd: (QuickBooksInvoice, Double, String?, QuickBooksReference?) -> Void

    @State private var selectedInvoiceID: String?
    @State private var selectedPaymentMethodID: String?
    @State private var amountText = ""
    @State private var note = ""

    private var invoiceOptions: [SearchableDropdownOption] {
        invoices.map { invoice in
            let title = "\(invoice.DocNumber ?? invoice.Id) · \(invoice.CustomerRef.displayName)"
            let balance = invoice.Balance ?? invoice.TotalAmt
            return SearchableDropdownOption(
                id: invoice.Id,
                title: title,
                subtitle: balance.formatted(.currency(code: "USD"))
            )
        }
    }

    private var paymentMethodOptions: [SearchableDropdownOption] {
        paymentMethods.map { SearchableDropdownOption(id: $0.Id, title: $0.Name) }
    }

    private var selectedInvoice: QuickBooksInvoice? {
        if let selectedInvoiceID, let match = invoices.first(where: { $0.Id == selectedInvoiceID }) {
            return match
        }
        return invoices.first
    }

    private var enteredAmount: Double? {
        Double(amountText)
    }

    private var selectedInvoiceBalance: Double {
        max(selectedInvoice?.Balance ?? selectedInvoice?.TotalAmt ?? 0, 0)
    }

    private var canCreate: Bool {
        guard selectedInvoice != nil,
              let enteredAmount,
              enteredAmount > 0 else { return false }
        return enteredAmount <= selectedInvoiceBalance + 0.005
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Record Payment") {
                    if invoices.isEmpty {
                        Text("Sync QuickBooks invoices first.")
                            .foregroundColor(.secondary)
                    } else {
                        SearchableDropdownPicker(
                            title: "Invoice",
                            options: invoiceOptions,
                            selectedID: $selectedInvoiceID,
                            placeholder: "Choose invoice"
                        )

                        SearchableDropdownPicker(
                            title: "Payment Method",
                            options: paymentMethodOptions,
                            selectedID: $selectedPaymentMethodID,
                            placeholder: "None",
                            showsClearButton: true
                        )
                    }

                    TextField("Amount", text: $amountText)
                        .keyboardType(.decimalPad)
                    if let enteredAmount, enteredAmount > selectedInvoiceBalance + 0.005 {
                        Text("Amount exceeds the open invoice balance of \(selectedInvoiceBalance.formatted(.currency(code: "USD"))).")
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                    TextField("Notes", text: $note)
                }
            }
            .navigationTitle("Record Payment")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        guard let selectedInvoice, let amount = Double(amountText), amount > 0 else { return }
                        let paymentMethodRef = paymentMethods.first(where: { $0.Id == selectedPaymentMethodID })?.reference
                        onAdd(selectedInvoice, amount, note.isEmpty ? nil : note, paymentMethodRef)
                        dismiss()
                    }
                    .disabled(!canCreate)
                }
            }
            .onAppear {
                selectedInvoiceID = selectedInvoiceID ?? invoices.first?.Id
                if let selectedInvoice, amountText.isEmpty {
                    amountText = String(format: "%.2f", max(selectedInvoice.Balance ?? selectedInvoice.TotalAmt, 0))
                }
                if selectedPaymentMethodID == nil {
                    selectedPaymentMethodID = paymentMethods.first(where: { $0.Name.caseInsensitiveCompare("QuickBooks Card") == .orderedSame })?.Id
                        ?? paymentMethods.first?.Id
                }
            }
            .onChange(of: selectedInvoiceID) { _, _ in
                guard let invoice = selectedInvoice else { return }
                amountText = String(format: "%.2f", max(invoice.Balance ?? invoice.TotalAmt, 0))
            }
        }
    }
}

private struct QuickBooksStoreCardComposeView: View {
    @Environment(\.dismiss) private var dismiss

    let customers: [QuickBooksCustomer]
    let onStore: (QuickBooksCustomer, QuickBooksPaymentsCardInput) -> Void

    @State private var selectedCustomerID: String?
    @State private var cardholderName = ""
    @State private var cardNumber = ""
    @State private var expirationMonth = ""
    @State private var expirationYear = ""
    @State private var cvc = ""
    @State private var streetAddress = ""
    @State private var city = ""
    @State private var region = ""
    @State private var postalCode = ""

    private var selectedCustomer: QuickBooksCustomer? {
        if let selectedCustomerID, let match = customers.first(where: { $0.Id == selectedCustomerID }) {
            return match
        }
        return customers.first
    }

    private var customerOptions: [SearchableDropdownOption] {
        customers.map { customer in
            SearchableDropdownOption(
                id: customer.Id,
                title: customer.DisplayName,
                subtitle: customer.PrimaryEmailAddr?.Address ?? customer.PrimaryPhone?.FreeFormNumber
            )
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Customer") {
                    if customers.isEmpty {
                        Text("Sync QuickBooks customers before storing a card.")
                            .foregroundColor(.secondary)
                    } else {
                        SearchableDropdownPicker(
                            title: "QuickBooks Customer",
                            options: customerOptions,
                            selectedID: $selectedCustomerID,
                            placeholder: "Choose customer"
                        )
                    }
                }

                Section("Store Card") {
                    TextField("Cardholder name", text: $cardholderName)
                    SecureField("Card number", text: $cardNumber)
                        .keyboardType(.numberPad)
                        .privacySensitive()
                    TextField("Exp MM", text: $expirationMonth)
                        .keyboardType(.numberPad)
                    TextField("Exp YYYY", text: $expirationYear)
                        .keyboardType(.numberPad)
                    SecureField("CVC", text: $cvc)
                        .keyboardType(.numberPad)
                        .privacySensitive()
                    TextField("Street Address", text: $streetAddress)
                    TextField("City", text: $city)
                    TextField("State", text: $region)
                    TextField("Postal Code", text: $postalCode)
                        .keyboardType(.numbersAndPunctuation)
                    Text("QuickBooks requires stored cards to be attached to a customer. Card number and CVC are only used to create a Payments token and are not saved locally.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Store Card")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Store") {
                        guard let selectedCustomer else { return }
                        onStore(
                            selectedCustomer,
                            QuickBooksPaymentsCardInput(
                                cardholderName: cardholderName,
                                cardNumber: cardNumber.filter(\.isNumber),
                                expMonth: expirationMonth.filter(\.isNumber),
                                expYear: expirationYear.filter(\.isNumber),
                                cvc: cvc.filter(\.isNumber),
                                postalCode: postalCode.nilIfBlank,
                                addressLine: streetAddress.nilIfBlank,
                                city: city.nilIfBlank,
                                region: region.nilIfBlank,
                                country: "US"
                            )
                        )
                        dismiss()
                    }
                    .disabled(
                        selectedCustomer == nil ||
                        cardholderName.isEmpty ||
                        cardNumber.filter(\.isNumber).count < 12 ||
                        expirationMonth.filter(\.isNumber).isEmpty ||
                        expirationYear.filter(\.isNumber).count != 4 ||
                        cvc.filter(\.isNumber).count < 3
                    )
                }
            }
            .onAppear {
                selectedCustomerID = selectedCustomerID ?? customers.first?.Id
                if let selectedCustomer, cardholderName.isEmpty {
                    cardholderName = selectedCustomer.DisplayName
                }
            }
            .onChange(of: selectedCustomerID) { _, _ in
                if let selectedCustomer, cardholderName.isEmpty {
                    cardholderName = selectedCustomer.DisplayName
                }
            }
        }
    }
}

private struct QuickBooksCardChargeComposeView: View {
    @Environment(\.dismiss) private var dismiss

    let invoices: [Invoice]
    let payments: [Payment]
    let onProcess: (Invoice, Double, QuickBooksPaymentsCardInput, String?) -> Void

    @State private var selectedInvoiceID: String?
    @State private var amountText = ""
    @State private var note = ""
    @State private var cardholderName = ""
    @State private var cardNumber = ""
    @State private var expirationMonth = ""
    @State private var expirationYear = ""
    @State private var cvc = ""
    @State private var postalCode = ""

    private var selectedInvoice: Invoice? {
        if let selectedInvoiceID, let match = invoices.first(where: { $0.id.uuidString == selectedInvoiceID }) {
            return match
        }
        return invoices.first
    }

    private var invoiceOptions: [SearchableDropdownOption] {
        invoices.map { invoice in
            SearchableDropdownOption(
                id: invoice.id.uuidString,
                title: "\(invoice.customer.name) · \(invoice.amount.formatted(.currency(code: "USD")))",
                subtitle: invoice.quickBooksID.map { "QBO \($0)" }
            )
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Process Card Charge") {
                    if invoices.isEmpty {
                        Text("Create and sync an invoice first.")
                            .foregroundColor(.secondary)
                    } else {
                        SearchableDropdownPicker(
                            title: "Invoice",
                            options: invoiceOptions,
                            selectedID: $selectedInvoiceID,
                            placeholder: "Choose invoice"
                        )
                    }

                    TextField("Amount", text: $amountText)
                        .keyboardType(.decimalPad)
                    TextField("Notes", text: $note)
                    TextField("Cardholder name", text: $cardholderName)
                    SecureField("Card number", text: $cardNumber)
                        .keyboardType(.numberPad)
                        .privacySensitive()
                    HStack {
                        TextField("Exp MM", text: $expirationMonth)
                            .keyboardType(.numberPad)
                        TextField("Exp YYYY", text: $expirationYear)
                            .keyboardType(.numberPad)
                        SecureField("CVC", text: $cvc)
                            .keyboardType(.numberPad)
                            .privacySensitive()
                    }
                    TextField("Billing ZIP", text: $postalCode)
                        .keyboardType(.numbersAndPunctuation)
                    Text("Card details are only used to create a QuickBooks Payments token for this transaction and are not saved locally.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Card Charge")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Process") {
                        guard let invoice = selectedInvoice, let amount = Double(amountText), amount > 0 else { return }
                        let input = QuickBooksPaymentsCardInput(
                            cardholderName: cardholderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? invoice.customer.name : cardholderName.trimmingCharacters(in: .whitespacesAndNewlines),
                            cardNumber: cardNumber.filter(\.isNumber),
                            expMonth: expirationMonth.filter(\.isNumber),
                            expYear: expirationYear.filter(\.isNumber),
                            cvc: cvc.filter(\.isNumber),
                            postalCode: postalCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : postalCode.trimmingCharacters(in: .whitespacesAndNewlines),
                            addressLine: invoice.customer.address,
                            city: nil,
                            region: nil,
                            country: "US"
                        )
                        onProcess(invoice, amount, input, note.nilIfBlank)
                        dismiss()
                    }
                    .disabled(
                        selectedInvoice == nil ||
                        Double(amountText) == nil ||
                        cardNumber.filter(\.isNumber).count < 12 ||
                        expirationYear.filter(\.isNumber).count != 4 ||
                        cvc.filter(\.isNumber).count < 3
                    )
                }
            }
            .onAppear {
                selectedInvoiceID = selectedInvoiceID ?? invoices.first?.id.uuidString
                guard let selectedInvoice else { return }
                amountText = String(format: "%.2f", outstandingBalance(for: selectedInvoice))
                cardholderName = selectedInvoice.customer.name
            }
            .onChange(of: selectedInvoiceID) { _, _ in
                guard let invoice = selectedInvoice else { return }
                amountText = String(format: "%.2f", outstandingBalance(for: invoice))
                cardholderName = invoice.customer.name
            }
        }
    }

    private func outstandingBalance(for invoice: Invoice) -> Double {
        Invoice.outstandingBalance(for: invoice, payments: payments)
    }
}

private struct QuickBooksRefundComposeView: View {
    @Environment(\.dismiss) private var dismiss

    let payment: Payment
    let onRefund: (Double, String?) -> Void

    @State private var amountText = ""
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Refund Payment") {
                    Text(payment.invoice.customer.name)
                    Text("Original payment: \(payment.amount.formatted(.currency(code: "USD")))")
                    TextField("Refund amount", text: $amountText)
                        .keyboardType(.decimalPad)
                    TextField("Notes", text: $note)
                }
            }
            .navigationTitle("Refund")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Refund") {
                        guard let amount = Double(amountText), amount > 0 else { return }
                        onRefund(amount, note.nilIfBlank)
                        dismiss()
                    }
                    .disabled(Double(amountText) == nil)
                }
            }
            .onAppear {
                amountText = String(format: "%.2f", payment.amount)
                note = payment.notes ?? ""
            }
        }
    }
}

private struct QuickBooksVendorComposeView: View {
    @Environment(\.dismiss) private var dismiss

    let onAdd: (String, String?, String?) -> Void

    @State private var name = ""
    @State private var email = ""
    @State private var phone = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Vendor") {
                    TextField("Vendor Name", text: $name)
                        .accessibilityIdentifier("QuickBooksVendorName")
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .accessibilityIdentifier("QuickBooksVendorEmail")
                    TextField("Phone", text: $phone)
                        .keyboardType(.phonePad)
                        .accessibilityIdentifier("QuickBooksVendorPhone")
                }
            }
            .navigationTitle("Add Vendor")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onAdd(
                            name.trimmingCharacters(in: .whitespacesAndNewlines),
                            email.nilIfBlank,
                            phone.nilIfBlank
                        )
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("CreateQuickBooksVendor")
                }
            }
        }
    }
}

private struct QuickBooksCustomerComposeView: View {
    @Environment(\.dismiss) private var dismiss

    let onCreate: (String, String?, String?) -> Void

    @State private var name = ""
    @State private var email = ""
    @State private var phone = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Customer") {
                    TextField("Customer Name", text: $name)
                        .accessibilityIdentifier("QuickBooksCustomerName")
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .accessibilityIdentifier("QuickBooksCustomerEmail")
                    TextField("Phone", text: $phone)
                        .keyboardType(.phonePad)
                        .accessibilityIdentifier("QuickBooksCustomerPhone")
                }
            }
            .navigationTitle("Add Customer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onCreate(
                            name.trimmingCharacters(in: .whitespacesAndNewlines),
                            email.nilIfBlank,
                            phone.nilIfBlank
                        )
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("CreateQuickBooksCustomer")
                }
            }
        }
    }
}

private struct QuickBooksLocalCatalogItemEditView: View {
    @Environment(\.dismiss) private var dismiss

    let item: Item
    let catalogItems: [Item]
    let vendors: [QuickBooksVendor]
    let accounts: [QuickBooksAccount]
    let inventoryScope: QuickBooksChangeHistoryScope?
    let onSetArchived: (Bool) throws -> Void
    let onSaved: () -> Void

    @State private var name: String
    @State private var itemType: CatalogItemType
    @State private var description: String
    @State private var sku: String
    @State private var unitPrice: String
    @State private var purchaseCost: String
    @State private var isTaxable: Bool
    @State private var purchaseDescription: String
    @State private var preferredVendorID: String
    @State private var inventorySetup: QuickBooksInventorySetup
    @State private var inventoryQuantity: QuickBooksInventoryQuantityDraft
    @State private var isAssemblyEnabled: Bool
    @State private var assemblyPresentation: CatalogAssemblyPresentation
    @State private var assemblyComponents: [CatalogAssemblyComponentDefinition]
    @State private var assemblySearchText = ""
    @State private var assemblyValidationMessage: String?
    @State private var lifecycleValidationMessage: String?
    @FocusState private var focusedField: QuickBooksCatalogInputField?

    init(
        item: Item,
        catalogItems: [Item],
        vendors: [QuickBooksVendor],
        accounts: [QuickBooksAccount],
        inventoryScope: QuickBooksChangeHistoryScope?,
        onSetArchived: @escaping (Bool) throws -> Void,
        onSaved: @escaping () -> Void
    ) {
        self.item = item
        self.catalogItems = catalogItems
        self.vendors = vendors
        self.accounts = accounts
        self.inventoryScope = inventoryScope
        _inventorySetup = State(initialValue: item.inventorySetup ?? QuickBooksInventorySetup())
        _inventoryQuantity = State(initialValue: QuickBooksInventoryQuantityDraft(item.inventorySetup?.openingQuantity))
        self.onSetArchived = onSetArchived
        self.onSaved = onSaved
        let assembly = item.assemblyDefinition
        _name = State(initialValue: item.name)
        _itemType = State(initialValue: item.itemType)
        _description = State(initialValue: item.itemDescription ?? "")
        _sku = State(initialValue: item.sku ?? "")
        _unitPrice = State(initialValue: String(item.unitPrice))
        _purchaseCost = State(initialValue: item.purchaseCost.map { String($0) } ?? "")
        _isTaxable = State(initialValue: item.isTaxable)
        _purchaseDescription = State(initialValue: item.purchaseDescription ?? "")
        _preferredVendorID = State(initialValue: item.preferredVendorQuickBooksID ?? "")
        _isAssemblyEnabled = State(initialValue: assembly != nil)
        _assemblyPresentation = State(initialValue: assembly?.presentation ?? .flatRate)
        _assemblyComponents = State(initialValue: assembly?.components ?? [])
    }

    private var parsedUnitPrice: Double? {
        Double(unitPrice.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var parsedPurchaseCost: Double? {
        let value = purchaseCost.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : Double(value)
    }

    private var isUnlinkedPricebookReview: Bool {
        item.requiresPricebookReview &&
        item.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
    }

    private var editableItemType: CatalogItemType {
        isUnlinkedPricebookReview ? itemType : item.itemType
    }

    private var canSave: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if editableItemType == .inventory, item.quickBooksID?.isEmpty != false,
           !inventoryQuantity.isValid { return false }
        guard !trimmedName.isEmpty, trimmedName.count <= 100,
              let parsedUnitPrice, parsedUnitPrice.isFinite, parsedUnitPrice >= 0 else { return false }
        if !purchaseCost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsedPurchaseCost, parsedPurchaseCost.isFinite, parsedPurchaseCost >= 0 else { return false }
        }
        guard description.count <= 4_000,
              sku.count <= 100,
              purchaseDescription.count <= 4_000 else { return false }
        if isAssemblyEnabled {
            guard editableItemType == .service,
                  !assemblyComponents.isEmpty,
                  assemblyComponents.count <= CatalogAssemblyPolicy.maximumComponentCount,
                  assemblyComponents.allSatisfy({
                      $0.quantity.isFinite &&
                      $0.quantity > 0 &&
                      $0.quantity <= CatalogAssemblyPolicy.maximumComponentQuantity
                  }) else { return false }
        }
        return true
    }

    private var selectedPreferredVendor: QuickBooksVendor? {
        vendors.first(where: { $0.Id == preferredVendorID })
    }

    private var proposedAccountingSnapshot: QuickBooksCatalogAccountingSnapshot? {
        guard let parsedUnitPrice else { return nil }
        return QuickBooksCatalogAccountingSnapshot(
            name: name,
            itemType: editableItemType,
            itemDescription: nilIfBlank(description),
            sku: nilIfBlank(sku),
            unitPrice: parsedUnitPrice,
            purchaseCost: parsedPurchaseCost,
            isTaxable: isTaxable,
            purchaseDescription: nilIfBlank(purchaseDescription),
            preferredVendorQuickBooksID: selectedPreferredVendor?.Id ?? item.preferredVendorQuickBooksID,
            isActive: item.isAvailableForNewWork
        )
    }

    private var quickBooksFieldsRequireStaging: Bool {
        guard let proposedAccountingSnapshot else { return true }
        return QuickBooksCatalogStagingPolicy.requiresQuickBooksStaging(
            current: item,
            proposed: proposedAccountingSnapshot
        )
    }

    private var availableAssemblyItems: [Item] {
        let selectedIDs = Set(assemblyComponents.map(\.itemID))
        let query = assemblySearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return catalogItems
            .filter { candidate in
                guard candidate.id != item.id,
                      candidate.isAvailableForNewWork,
                      candidate.itemType.isDirectSalesItem,
                      candidate.assemblyDefinition == nil,
                      !selectedIDs.contains(candidate.id) else { return false }
                if query.isEmpty { return true }
                return [candidate.name, candidate.sku, candidate.itemDescription]
                    .compactMap { $0?.lowercased() }
                    .joined(separator: " ")
                    .contains(query)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .prefix(8)
            .map { $0 }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Sales") {
                    LabeledContent("Item name") {
                        TextField("Item name", text: $name)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .name)
                            .accessibilityIdentifier("CatalogEditName")
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .name)
                    if isUnlinkedPricebookReview {
                        Picker("Item Type", selection: $itemType) {
                            ForEach(CatalogItemType.creatableCases) { type in
                                Text(type.label).tag(type)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("PricebookReviewItemType")
                        .onChange(of: itemType) { _, newType in
                            focusedField = nil
                            if newType != .service {
                                isAssemblyEnabled = false
                            }
                        }
                    } else {
                        LabeledContent("Item type", value: item.itemType.rawValue)
                        Text("Changing a linked QuickBooks item type can alter accounting behavior. Create a new item when the type must change.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("Description") {
                        TextField("Description", text: $description, axis: .vertical)
                            .lineLimit(2...4)
                            .focused($focusedField, equals: .description)
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .description)
                    LabeledContent("SKU") {
                        TextField("SKU", text: $sku)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.characters)
                            .focused($focusedField, equals: .sku)
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .sku)
                    LabeledContent("Sales price") {
                        TextField("Sales price", text: $unitPrice)
                            .multilineTextAlignment(.trailing)
                            .catalogNumericKeyboard()
                            .focused($focusedField, equals: .price)
                            .accessibilityIdentifier("CatalogEditSalesPrice")
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .price)
                    Toggle("Taxable", isOn: $isTaxable)
                }

                Section("Purchasing") {
                    LabeledContent("Purchase cost") {
                        TextField("Purchase cost", text: $purchaseCost)
                            .multilineTextAlignment(.trailing)
                            .catalogNumericKeyboard()
                            .focused($focusedField, equals: .purchaseCost)
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .purchaseCost)
                    LabeledContent("Purchase description") {
                        TextField("Purchase description", text: $purchaseDescription, axis: .vertical)
                            .lineLimit(2...4)
                            .focused($focusedField, equals: .purchaseDescription)
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .purchaseDescription)
                    Picker("Preferred vendor", selection: $preferredVendorID) {
                        if item.preferredVendorQuickBooksID?.isEmpty == false {
                            Text(item.preferredVendorName ?? "Current vendor")
                                .tag(item.preferredVendorQuickBooksID ?? "")
                        } else {
                            Text("None").tag("")
                        }
                        ForEach(vendors) { vendor in
                            Text(vendor.DisplayName).tag(vendor.Id)
                        }
                    }
                    Text("A linked preferred vendor can be replaced here. Removing it requires review in QuickBooks.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if editableItemType == .inventory {
                    if item.quickBooksID?.isEmpty == false {
                        QuickBooksInventoryBalanceSection(item: item)
                    } else {
                        QuickBooksInventorySetupSection(setup: $inventorySetup, quantityDraft: $inventoryQuantity, accounts: accounts,
                            scope: inventoryScope, focusedField: $focusedField)
                    }
                }

                Section("Availability") {
                    Label(
                        item.isCatalogArchived ? "Archived from new work" : "Available for new work",
                        systemImage: item.isCatalogArchived ? "archivebox" : "checkmark.circle"
                    )
                    .foregroundStyle(item.isCatalogArchived ? Color.secondary : Color.green)

                    Text("Historical jobs, invoices, inventory movements, and purchasing evidence keep this item. A linked QuickBooks activation change is always staged for explicit review.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if item.isCatalogArchived {
                        Button("Restore to Pricebook") {
                            setArchived(false)
                        }
                        .accessibilityIdentifier("RestoreCatalogItem")
                    } else {
                        Button("Archive from New Work", role: .destructive) {
                            setArchived(true)
                        }
                        .accessibilityIdentifier("ArchiveCatalogItem")
                    }

                    if let lifecycleValidationMessage {
                        Label(lifecycleValidationMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("CatalogLifecycleValidation")
                    }
                }

                if editableItemType == .service {
                    Section("Service Package") {
                        Toggle("Reusable service package", isOn: $isAssemblyEnabled)
                            .accessibilityIdentifier("CatalogAssemblyEnabled")

                        if isAssemblyEnabled {
                            Picker("Customer presentation", selection: $assemblyPresentation) {
                                ForEach(CatalogAssemblyPresentation.allCases) { presentation in
                                    Text(presentation.label).tag(presentation)
                                }
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("CatalogAssemblyPresentation")

                            Text(assemblyPresentation.explanation)
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            if assemblyComponents.isEmpty {
                                Label(
                                    "Add at least one approved labor, material, or equipment item.",
                                    systemImage: "shippingbox"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            } else {
                                ForEach(assemblyComponents) { component in
                                    HStack(alignment: .center, spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(assemblyItemName(component.itemID))
                                            if let sku = assemblyItem(component.itemID)?.sku,
                                               !sku.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                                Text("SKU \(sku)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Stepper(
                                            "Qty \(component.quantity.formatted(.number.precision(.fractionLength(0...2))))",
                                            value: assemblyQuantityBinding(for: component.itemID),
                                            in: 0.25...CatalogAssemblyPolicy.maximumComponentQuantity,
                                            step: 0.25
                                        )
                                        .labelsHidden()
                                        .accessibilityLabel("Quantity for \(assemblyItemName(component.itemID))")
                                        Button(role: .destructive) {
                                            assemblyComponents.removeAll { $0.itemID == component.itemID }
                                        } label: {
                                            Image(systemName: "minus.circle")
                                        }
                                        .buttonStyle(.borderless)
                                        .accessibilityLabel("Remove \(assemblyItemName(component.itemID))")
                                    }
                                }
                            }

                            TextField("Search pricebook items to include", text: $assemblySearchText)
                                .textInputAutocapitalization(.never)
                                .focused($focusedField, equals: .assemblySearch)
                                .accessibilityIdentifier("CatalogAssemblySearch")

                            ForEach(availableAssemblyItems) { candidate in
                                Button {
                                    assemblyComponents.append(
                                        CatalogAssemblyComponentDefinition(itemID: candidate.id, quantity: 1)
                                    )
                                } label: {
                                    HStack {
                                        Label(candidate.name, systemImage: "plus.circle")
                                        Spacer()
                                        Text(candidate.itemType.rawValue)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.primary)
                            }

                            Text("Package revisions are copied into each estimate and invoice. Later pricebook changes never rewrite sold work.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if let assemblyValidationMessage {
                            Label(assemblyValidationMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section {
                    Label(
                        isUnlinkedPricebookReview
                            ? "Save keeps this item in administrator review. QuickBooks is not changed until you approve and publish it."
                            : quickBooksFieldsRequireStaging
                                ? "Save stages the accounting-field changes in GunnAire. QuickBooks is not changed until an administrator reviews the comparison and publishes it."
                                : "Save updates GunnAire service-package details while preserving the current QuickBooks sync state.",
                        systemImage: "checkmark.shield"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("CatalogItemEditForm")
            .catalogEditingControls(focusedField: $focusedField)
            .navigationTitle(isUnlinkedPricebookReview ? "Review Pricebook Item" : "Edit Catalog Item")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(
                        isUnlinkedPricebookReview
                            ? "Save Review Changes"
                            : quickBooksFieldsRequireStaging ? "Stage Changes" : "Save GunnAire Changes"
                    ) {
                        save()
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier(
                        isUnlinkedPricebookReview
                            ? "SavePricebookReviewChanges"
                            : "StageCatalogChanges"
                    )
                }
            }
        }
    }

    private func assemblyItem(_ itemID: UUID) -> Item? {
        catalogItems.first { $0.id == itemID }
    }

    private func setArchived(_ archived: Bool) {
        do {
            try onSetArchived(archived)
            lifecycleValidationMessage = nil
            dismiss()
        } catch {
            lifecycleValidationMessage = error.localizedDescription
        }
    }

    private func assemblyItemName(_ itemID: UUID) -> String {
        assemblyItem(itemID)?.name ?? "Missing pricebook item"
    }

    private func assemblyQuantityBinding(for itemID: UUID) -> Binding<Double> {
        Binding(
            get: {
                assemblyComponents.first(where: { $0.itemID == itemID })?.quantity ?? 1
            },
            set: { quantity in
                guard let index = assemblyComponents.firstIndex(where: { $0.itemID == itemID }) else { return }
                assemblyComponents[index] = CatalogAssemblyComponentDefinition(
                    itemID: itemID,
                    quantity: min(max(quantity, 0.25), CatalogAssemblyPolicy.maximumComponentQuantity)
                )
            }
        )
    }

    private func candidateAssemblyDefinition() -> CatalogAssemblyDefinition? {
        guard isAssemblyEnabled else { return nil }
        let existing = item.assemblyDefinition
        let contentIsUnchanged = existing?.presentation == assemblyPresentation &&
            existing?.components == assemblyComponents
        let revision = contentIsUnchanged
            ? (existing?.revision ?? 1)
            : ((existing?.revision ?? 0) + 1)
        return CatalogAssemblyDefinition(
            revision: revision,
            presentation: assemblyPresentation,
            components: assemblyComponents
        )
    }

    private func save() {
        guard canSave,
              let parsedUnitPrice,
              let proposedAccountingSnapshot else { return }
        let shouldStageQuickBooksUpdate = QuickBooksCatalogStagingPolicy.requiresQuickBooksStaging(
            current: item,
            proposed: proposedAccountingSnapshot
        )
        let assemblyDefinition = candidateAssemblyDefinition()
        if let assemblyDefinition {
            do {
                _ = try CatalogAssemblyPolicy.resolve(
                    root: item,
                    definition: assemblyDefinition,
                    catalogItems: catalogItems,
                    rootItemType: editableItemType
                )
            } catch {
                assemblyValidationMessage = error.localizedDescription
                return
            }
        }
        assemblyValidationMessage = nil
        if editableItemType == .inventory, item.quickBooksID?.isEmpty != false {
            guard let validatedSetup = inventoryQuantity.applying(to: inventorySetup) else { return }
            item.inventorySetup = validatedSetup
        }
        item.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if isUnlinkedPricebookReview {
            item.itemType = itemType
        }
        item.itemDescription = nilIfBlank(description)
        item.sku = nilIfBlank(sku)
        item.unitPrice = parsedUnitPrice
        item.purchaseCost = parsedPurchaseCost
        item.isTaxable = isTaxable
        item.purchaseDescription = nilIfBlank(purchaseDescription)
        if let selectedVendor = selectedPreferredVendor {
            item.preferredVendorQuickBooksID = selectedVendor.Id
            item.preferredVendorName = selectedVendor.DisplayName
        }
        item.assemblyDefinition = assemblyDefinition
        if shouldStageQuickBooksUpdate {
            item.stageQuickBooksCatalogUpdate()
        } else {
            item.timestamp = Date()
        }
        onSaved()
        dismiss()
    }

    private func nilIfBlank(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private struct QuickBooksCatalogItemDraft {
    let name: String
    let itemType: CatalogItemType
    let sku: String?
    let price: Double
    let purchaseCost: Double?
    let isTaxable: Bool
    let description: String?
    let purchaseDescription: String?
    let vendorRef: QuickBooksReference?
    let inventorySetup: QuickBooksInventorySetup?
}

private struct QuickBooksCatalogItemComposeView: View {
    @Environment(\.dismiss) private var dismiss

    let vendors: [QuickBooksVendor]
    let accounts: [QuickBooksAccount]
    let inventoryScope: QuickBooksChangeHistoryScope?
    let onCreate: (QuickBooksCatalogItemDraft) -> Void

    @State private var name = ""
    @State private var itemType: CatalogItemType = .service
    @State private var sku = ""
    @State private var price = ""
    @State private var purchaseCost = ""
    @State private var isTaxable = false
    @State private var description = ""
    @State private var purchaseDescription = ""
    @State private var selectedVendorID = ""
    @State private var inventorySetup = QuickBooksInventorySetup()
    @State private var inventoryQuantity = QuickBooksInventoryQuantityDraft()
    @FocusState private var focusedField: QuickBooksCatalogInputField?

    var body: some View {
        NavigationStack {
            Form {
                Section("Sales") {
                    LabeledContent("Name") {
                        TextField("Name", text: $name)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .name)
                            .accessibilityIdentifier("QuickBooksCatalogItemName")
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .name)
                    LabeledContent("SKU") {
                        TextField("SKU", text: $sku)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.characters)
                            .focused($focusedField, equals: .sku)
                            .accessibilityIdentifier("QuickBooksCatalogItemSKU")
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .sku)
                    Picker("Item Type", selection: $itemType) {
                        ForEach(CatalogItemType.creatableCases) { type in
                            Text(type.label).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("QuickBooksCatalogItemType")
                    .onChange(of: itemType) { _, _ in focusedField = nil }
                    LabeledContent("Sales price") {
                        TextField("Price (optional)", text: $price)
                            .multilineTextAlignment(.trailing)
                            .catalogNumericKeyboard()
                            .focused($focusedField, equals: .price)
                            .accessibilityIdentifier("QuickBooksCatalogItemPrice")
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .price)
                    Toggle("Taxable", isOn: $isTaxable)
                        .accessibilityIdentifier("QuickBooksCatalogItemTaxable")
                    LabeledContent("Description") {
                        TextField("Description", text: $description)
                            .focused($focusedField, equals: .description)
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .description)
                }

                Section("Purchasing") {
                    LabeledContent("Purchase cost") {
                        TextField("Purchase price", text: $purchaseCost)
                            .multilineTextAlignment(.trailing)
                            .catalogNumericKeyboard()
                            .focused($focusedField, equals: .purchaseCost)
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .purchaseCost)
                    if !vendors.isEmpty {
                        Picker("Preferred vendor", selection: $selectedVendorID) {
                            Text("None").tag("")
                            ForEach(vendors) { vendor in
                                Text(vendor.DisplayName).tag(vendor.Id)
                            }
                        }
                    }
                    LabeledContent("Purchase notes") {
                        TextField("Purchase notes", text: $purchaseDescription, axis: .vertical)
                            .lineLimit(2...3)
                            .focused($focusedField, equals: .purchaseDescription)
                    }
                    .catalogInputRow(focusedField: $focusedField, field: .purchaseDescription)
                }
                if itemType == .inventory {
                    QuickBooksInventorySetupSection(setup: $inventorySetup, quantityDraft: $inventoryQuantity, accounts: accounts,
                        scope: inventoryScope, focusedField: $focusedField)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("CatalogItemComposeForm")
            .catalogEditingControls(focusedField: $focusedField)
            .navigationTitle("Add Catalog Item")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        guard let amount = QuickBooksCatalogAmountParser.parseRequiredOrZero(price), amount >= 0 else { return }
                        let validatedInventory = inventoryQuantity.applying(to: inventorySetup)
                        guard itemType != .inventory || validatedInventory != nil else { return }
                        let vendorRef = vendors.first { $0.Id == selectedVendorID }?.reference
                        onCreate(QuickBooksCatalogItemDraft(
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            itemType: itemType,
                            sku: sku.nilIfBlank,
                            price: amount,
                            purchaseCost: QuickBooksCatalogAmountParser.parseOptional(purchaseCost),
                            isTaxable: isTaxable,
                            description: description.nilIfBlank,
                            purchaseDescription: purchaseDescription.nilIfBlank,
                            vendorRef: vendorRef,
                            inventorySetup: itemType == .inventory ? validatedInventory : nil
                        )
                        )
                        dismiss()
                    }
                    .disabled(
                        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        QuickBooksCatalogAmountParser.parseRequiredOrZero(price) == nil ||
                        !QuickBooksCatalogAmountParser.isValidOptionalAmount(purchaseCost) ||
                        (itemType == .inventory && !inventoryQuantity.isValid)
                    )
                    .accessibilityIdentifier("CreateQuickBooksCatalogItem")
                }
            }
        }
    }
}

private enum QuickBooksCatalogAmountParser {
    static func parseRequiredOrZero(_ value: String) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        let normalized = trimmed
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard let amount = Double(normalized), amount.isFinite, amount >= 0,
              amount <= 99_999_999_999 else { return nil }
        return amount
    }

    static func parseOptional(_ value: String) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return parseRequiredOrZero(trimmed)
    }

    static func isValidOptionalAmount(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || parseRequiredOrZero(trimmed) != nil
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
