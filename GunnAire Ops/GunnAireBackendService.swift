import Foundation
import SwiftData

nonisolated struct BackendAppUserRecord: Codable, Identifiable, Sendable {
    let email: String
    let role: String
    let isActive: Bool
    let createdAt: String?

    var id: String { email }
}

struct BackendSessionRecord: Codable {
    let user: BackendAppUserRecord
}

struct BackendApplicationSessionResponse: Codable {
    let sessionToken: String
    let expiresAt: String
    let providerSubject: String
    let user: BackendAppUserRecord
}

typealias BackendAppleSessionResponse = BackendApplicationSessionResponse

nonisolated struct BackendDocumentUploadResponse: Codable, Sendable {
    let id: String
    let filename: String
    let storedPath: String?
    let createdAt: String?
}

struct BackendDocumentRecord: Codable, Identifiable {
    let id: String
    let filename: String
    let contentType: String
    let kind: String
    let serviceCallID: String?
    let invoiceID: String?
    let estimateID: String?
    let maintenanceContractID: String?
    let customerEquipmentID: String?
    let equipmentName: String?
    let customerName: String?
    let storedPath: String?
    let createdAt: String?

    init(
        id: String,
        filename: String,
        contentType: String,
        kind: String,
        serviceCallID: String?,
        invoiceID: String?,
        estimateID: String?,
        maintenanceContractID: String? = nil,
        customerEquipmentID: String?,
        equipmentName: String?,
        customerName: String?,
        storedPath: String?,
        createdAt: String?
    ) {
        self.id = id
        self.filename = filename
        self.contentType = contentType
        self.kind = kind
        self.serviceCallID = serviceCallID
        self.invoiceID = invoiceID
        self.estimateID = estimateID
        self.maintenanceContractID = maintenanceContractID
        self.customerEquipmentID = customerEquipmentID
        self.equipmentName = equipmentName
        self.customerName = customerName
        self.storedPath = storedPath
        self.createdAt = createdAt
    }

    var serviceCallUUID: UUID? {
        serviceCallID.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var invoiceUUID: UUID? {
        invoiceID.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var estimateUUID: UUID? {
        estimateID.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var maintenanceContractUUID: UUID? {
        maintenanceContractID.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var customerEquipmentUUID: UUID? {
        customerEquipmentID.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    func matchesCustomerName(_ customerName: String) -> Bool {
        let expected = customerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !expected.isEmpty else { return false }
        return self.customerName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == expected
    }

    func matchesCustomerDocumentSearch(_ query: String) -> Bool {
        let normalizedQuery = searchableText(query)
        guard !normalizedQuery.isEmpty else { return true }
        return [
            filename,
            contentType,
            kind,
            serviceCallID,
            invoiceID,
            estimateID,
            customerEquipmentID,
            equipmentName,
            createdAt
        ]
        .compactMap { $0 }
        .map(searchableText)
        .joined(separator: " ")
        .contains(normalizedQuery)
    }

    private func searchableText(_ value: String) -> String {
        value
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

struct BackendPaymentUploadResponse: Codable {
    let id: String
    let paymentID: String
    let createdAt: String?
    let assignmentUpdates: [BackendFieldPaymentAssignmentUpdate]?
}

struct BackendFieldPaymentAssignmentUpdate: Codable {
    let id: String
    let status: String
}

struct BackendPaymentCollectionRecord: Codable, Identifiable {
    let id: String
    let paymentID: String
    let invoiceID: String?
    let invoiceQuickBooksID: String?
    let customerName: String
    let customerEmail: String?
    let amount: Double
    let method: String
    let cardLast4: String?
    let authorizationReference: String?
    let processor: String?
    let notes: String?
    let collectedBy: String?
    let collectedAt: String
    let createdAt: String?
}

/// A server-authorized field collection task. The assignment intentionally
/// carries only the minimum collection context; card data never enters this
/// record or the notification path.
struct BackendFieldPaymentAssignmentRecord: Codable, Identifiable {
    let id: String
    let invoiceID: String
    let customerName: String
    let amount: Double
    let assignedTo: String
    let assignedBy: String
    let status: String
    let createdAt: String
    let acceptedAt: String?
    let cancelledAt: String?
    let collectedAmount: Double?
    let completedAt: String?
    let completedBy: String?
    let completionPaymentID: String?

    var invoiceUUID: UUID? {
        UUID(uuidString: invoiceID.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var isActionable: Bool {
        status == "pending" || status == "accepted"
    }
}

/// Keeps the field collection prompt queue deterministic. Each newly seen
/// pending assignment is announced once, so technicians are not interrupted
/// repeatedly while still receiving every collection task assigned to them.
enum FieldPaymentAssignmentPromptQueue {
    static let announcedIDsDefaultsKey = "GunnAireAnnouncedFieldPaymentAssignmentIDs"

    static func nextUnannouncedPendingAssignment(
        from assignments: [BackendFieldPaymentAssignmentRecord],
        announcedIDs: Set<String>
    ) -> BackendFieldPaymentAssignmentRecord? {
        assignments
            .filter { $0.status == "pending" && !announcedIDs.contains($0.id) }
            .min { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id < rhs.id
            }
    }

    static func recordingAnnouncement(
        for assignmentID: String,
        previouslyAnnouncedIDs: Set<String>,
        limit: Int = 200
    ) -> [String] {
        guard !assignmentID.isEmpty else { return Array(previouslyAnnouncedIDs).sorted() }
        let sortedIDs: [String] = Array(previouslyAnnouncedIDs.union([assignmentID])).sorted()
        return Array(sortedIDs.suffix(limit))
    }
}

enum FieldCollectionInvoiceRouteDecision: Equatable {
    case waitingForAuthorizedInvoice
    case waitingForAuthoritativeTotal(String)
    case collect
    case alreadySettled
}

/// Keeps a backend assignment route durable while CloudKit finishes delivering
/// the authorized operational graph. A missing invoice is never treated as
/// authorization; the route opens only after the ordinary field-visibility
/// filter supplies the invoice locally.
enum FieldCollectionInvoiceRouteResolver {
    static func decision(
        invoiceID: UUID,
        visibleInvoices: [Invoice],
        payments: [Payment]
    ) -> FieldCollectionInvoiceRouteDecision {
        guard let invoice = visibleInvoices.first(where: { $0.id == invoiceID }) else {
            return .waitingForAuthorizedInvoice
        }
        if let blockedMessage = invoice.paymentCollectionBlockedMessage {
            return .waitingForAuthoritativeTotal(blockedMessage)
        }
        return Invoice.outstandingBalance(for: invoice, payments: payments) > 0.005
            ? .collect
            : .alreadySettled
    }
}

nonisolated struct BackendCustomerCommunicationRecord: Codable, Identifiable, Sendable {
    let id: String
    let customerName: String
    let customerEmail: String?
    let serviceCallID: String?
    let invoiceID: String?
    let estimateID: String?
    let maintenanceContractID: String?
    let channel: String
    let direction: String
    let recipient: String
    let subject: String
    let deliveryStatus: String
    let workflow: String?
    let templateVersion: String?
    let actorEmail: String?
    let consentSnapshot: CustomerCommunicationConsentSnapshot?
    let providerStatusDetail: String?
    let deliveredAt: String?
    let attachmentFileNames: [String]
    let providerMessageID: String?
    let occurredAt: String
    let createdAt: String?
}

nonisolated struct BackendServiceRequestRecord: Codable, Identifiable, Sendable {
    let id: String
    let customerName: String
    let phone: String?
    let email: String?
    let address: String?
    let requestedServiceType: String
    let urgency: String
    let summary: String
    let source: String?
    let preferredDate: String?
    let createdAt: String
    let customerAccountID: String?
}

/// Non-authoritative metadata about a customer's self-service account signup.
/// A pending account is never treated as a real business Customer until a
/// staff member links it to one from `CustomerAccountSignupsView`.
struct BackendCustomerAccountRecord: Codable, Identifiable {
    let id: String
    let email: String
    let name: String
    let phone: String?
    let linkStatus: String
    let linkedCustomerID: String?
    let linkedCustomerQuickBooksID: String?
    let createdAt: String
    let linkedAt: String?
}

struct BackendAuditEventRecord: Codable, Identifiable {
    let id: String
    let occurredAt: String
    let actorEmail: String
    let action: String
    let subjectType: String
    let subjectID: String?

    var summary: String {
        let subject = subjectID.map { " • \($0.prefix(8))" } ?? ""
        return "\(action.capitalized) \(subjectType.replacingOccurrences(of: "-", with: " "))\(subject)"
    }
}

struct BackendReadinessComponent: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let status: String
    let detail: String

    var isReady: Bool { status.caseInsensitiveCompare("ready") == .orderedSame }
    var isError: Bool { status.caseInsensitiveCompare("error") == .orderedSame }
}

struct BackendReadinessSnapshot: Codable, Equatable {
    let status: String
    let serviceVersion: String
    let checkedAt: String
    let components: [BackendReadinessComponent]

    var isReady: Bool { status.caseInsensitiveCompare("ready") == .orderedSame }
    var attentionCount: Int { components.filter { !$0.isReady }.count }
}

struct BackendStaffPushDeviceRecord: Codable, Equatable {
    let installationID: String
    let platform: String
    let environment: String
    let bundleID: String
    let appVersion: String?
    let appBuild: String?
    let registeredAt: String
    let updatedAt: String
    let isActive: Bool
}

struct BackendStaffPushRegistrationResponse: Codable, Equatable {
    let registered: Bool
    let device: BackendStaffPushDeviceRecord?
}

struct BackendStaffPushDeactivationResponse: Codable, Equatable {
    let installationID: String
    let deactivated: Bool
}

/// Non-sensitive QuickBooks change metadata received by the backend's signed
/// CloudEvents webhook. The raw provider payload and company realm stay on the server.
struct BackendQuickBooksWebhookEvent: Codable, Identifiable, Equatable {
    let id: String
    let entityType: String
    let entityID: String
    let operation: String
    let occurredAt: String
    let receivedAt: String

    var entityLabel: String {
        entityType
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .map { $0.capitalized }
            .joined(separator: " ")
    }

    var summary: String {
        "\(entityLabel) \(operation.lowercased())"
    }
}

struct BackendCustomerPortalLink: Codable, Identifiable {
    let id: String
    let url: String
    let expiresAt: String
}

struct BackendCustomerPortalLinkRecord: Codable, Identifiable {
    let id: String
    let customerName: String
    let customerEmail: String
    let serviceCallID: String?
    let invoiceID: String?
    let title: String
    let appointmentSummary: String?
    let invoiceReference: String?
    let balanceDue: Double?
    let estimateID: String?
    let estimateLabel: String?
    let estimateAmount: Double?
    let estimateRevision: String?
    let estimateResponseID: String?
    let estimateResponseName: String?
    let estimateRespondedAt: String?
    let estimateResolutionStatus: String?
    let estimateResolutionDetail: String?
    let estimateResolvedAt: String?
    let estimateResolvedBy: String?
    let expiresAt: String
    let revokedAt: String?
    let openedCount: Int?
    let lastOpenedAt: String?
    let createdAt: String
    let createdBy: String
}

enum GunnAireBackendError: LocalizedError {
    case notConfigured
    case invalidURL(String)
    case invalidResponse
    case server(statusCode: Int, message: String)
    case missingBusinessIdentity
    case invalidPaymentMethod(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "The GunnAire backend is not configured."
        case .invalidURL(let path):
            return "The GunnAire backend URL is invalid for \(path)."
        case .invalidResponse:
            return "The GunnAire backend returned an invalid response."
        case .server(let statusCode, let message):
            return "The GunnAire backend returned HTTP \(statusCode): \(message)"
        case .missingBusinessIdentity:
            return "Sign in with Apple or Google again before accessing the shared business server."
        case .invalidPaymentMethod(let method):
            return "The payment method \(method) cannot be uploaded to the shared company queue."
        }
    }
}

enum GunnAireBackendService {
    private struct AppleIdentityPayload: Codable {
        let identityToken: String
        let nonce: String
    }
    private struct GoogleIdentityPayload: Codable {
        let identityToken: String
    }
    private struct StaffPushDevicePayload: Codable {
        let installationID: String
        let deviceToken: String
        let platform: String
        let environment: String
        let bundleID: String
        let appVersion: String
        let appBuild: String
    }
    private struct QuickBooksCodePayload: Codable {
        let code: String
        let realmID: String
        let environment: String
    }
    private struct QuickBooksRefreshPayload: Codable {
        let realmID: String
        let environment: String
    }
    private struct QuickBooksAccountingConfigurationPayload: Codable {
        let defaultSalesItemRef: String
        let defaultSalesItemName: String
        let defaultSalesItemType: String
        let defaultIncomeAccountRef: String
        let defaultIncomeAccountName: String
        let defaultIncomeAccountType: String
        let defaultExpenseAccountRef: String
        let defaultExpenseAccountName: String
        let defaultExpenseAccountType: String
        let defaultAPAccountRef: String
        let defaultAPAccountName: String
        let defaultAPAccountType: String
        let defaultBankAccountRef: String
        let defaultBankAccountName: String
        let defaultBankAccountType: String
        let defaultCreditCardAccountRef: String
        let defaultCreditCardAccountName: String
        let defaultCreditCardAccountType: String
    }
    private struct QuickBooksAccountingConfigurationResponse: Codable {
        let realmID: String
        let environment: String
        let configuration: BackendQuickBooksAccountingConfiguration?
    }
    private struct QuickBooksTokenResponse: Codable {
        let accessToken: String
        let expiresIn: Double
    }
    private struct UsersResponse: Codable {
        let users: [BackendAppUserRecord]
    }

    private struct PaymentsResponse: Codable {
        let payments: [BackendPaymentCollectionRecord]
    }

    private struct FieldPaymentAssignmentsResponse: Codable {
        let assignments: [BackendFieldPaymentAssignmentRecord]
    }

    private struct FieldPaymentAssignmentResponse: Codable {
        let assignment: BackendFieldPaymentAssignmentRecord
    }

    private struct DocumentsResponse: Codable {
        let documents: [BackendDocumentRecord]
    }

    private struct CommunicationsResponse: Codable {
        let communications: [BackendCustomerCommunicationRecord]
    }

    private struct ServiceRequestsResponse: Codable {
        let serviceRequests: [BackendServiceRequestRecord]
    }

    private struct AuditEventsResponse: Codable {
        let events: [BackendAuditEventRecord]
    }

    private struct QuickBooksWebhookEventsResponse: Codable {
        let events: [BackendQuickBooksWebhookEvent]
    }

    private struct SupplierConnectorsResponse: Codable {
        let connectors: [SupplierConnectorReadiness]
    }

    private struct SupplierOrderPayload: Codable {
        struct Line: Codable {
            let lineID: String
            let itemName: String
            let internalSKU: String?
            let supplierPartNumber: String?
            let quantity: Double
            let expectedUnitCost: Double
        }

        let contractVersion: Int
        let connectorKind: SupplierConnectorKind
        let purchaseOrderID: String
        let purchaseOrderNumber: String
        let serviceCallID: String?
        let vendorName: String
        let lines: [Line]
        let expectedShippingCost: Double
        let currencyCode: String
        let supplierLocation: String?
        let priceAvailabilityCheckedAt: String?
        let orderNotes: String?
    }

    private struct SupplierOrderAcceptanceWire: Codable {
        struct ConfirmedLine: Codable {
            let lineID: String
            let supplierPartNumber: String?
            let confirmedQuantity: Double
            let confirmedUnitCost: Double
        }

        let contractVersion: Int
        let purchaseOrderID: String
        let purchaseOrderNumber: String
        let connectorKind: SupplierConnectorKind
        let externalOrderID: String
        let reference: String
        let supplierLocation: String?
        let confirmedLines: [ConfirmedLine]
        let confirmedShippingCost: Double
        let currencyCode: String
        let confirmedByEmail: String
        let confirmedAt: String
        let priceAvailabilityCheckedAt: String
        let idempotencyKey: String
        let replayed: Bool
    }

    private struct SupplierOrderResponse: Codable {
        let acceptance: SupplierOrderAcceptanceWire
    }

    nonisolated private struct ServerErrorResponse: Codable, Sendable {
        let error: String
    }

    private struct QuickBooksWebhookAcknowledgementPayload: Codable {
        let eventIDs: [String]
    }

    private struct CustomerPortalLinksResponse: Codable {
        let links: [BackendCustomerPortalLinkRecord]
    }

    private struct CustomerAccountsResponse: Codable {
        let customerAccounts: [BackendCustomerAccountRecord]
    }

    private struct CustomerAccountLinkResponse: Codable {
        let customerAccount: BackendCustomerAccountRecord
    }

    private struct CustomerAccountLinkPayload: Codable {
        let customerID: String
        let quickBooksID: String?
    }

    /// Everything the server needs about one communication, read from the
    /// model on whichever context owns it (see `communicationPayload(for:)`)
    /// so the upload itself never touches a model object.
    nonisolated struct CustomerCommunicationPayload: Codable, Sendable {
        let id: String
        let customerName: String
        let customerEmail: String?
        let serviceCallID: String?
        let invoiceID: String?
        let estimateID: String?
        let maintenanceContractID: String?
        let channel: String
        let direction: String
        let recipient: String
        let subject: String
        let deliveryStatus: String
        let workflow: String
        let templateVersion: String
        let consentSnapshot: CustomerCommunicationConsentSnapshot?
        let providerStatusDetail: String?
        let deliveredAt: String?
        let attachmentFileNames: [String]
        let providerMessageID: String?
        let occurredAt: String
    }

    private struct UserPayload: Codable {
        let email: String
        let role: String
        let isActive: Bool
    }

    nonisolated private struct DocumentUploadPayload: Codable, Sendable {
        let operationID: String
        let filename: String
        let contentType: String
        let kind: String
        let serviceCallID: String?
        let invoiceID: String?
        let estimateID: String?
        let maintenanceContractID: String?
        let customerEquipmentID: String?
        let equipmentName: String?
        let customerName: String?
        let dataBase64: String
    }

    private struct PaymentCollectionPayload: Codable {
        let paymentID: String
        let invoiceID: String
        let invoiceQuickBooksID: String?
        let customerName: String
        let customerEmail: String?
        let amount: Double
        let method: String
        let cardLast4: String?
        let authorizationReference: String?
        let processor: String?
        let notes: String?
        let collectedAt: String
    }

    private struct FieldPaymentAssignmentPayload: Codable {
        let invoiceID: String
        let customerName: String
        let amount: Double
        let assignedTo: String
    }

    private struct CustomerPortalLinkPayload: Codable {
        let customerName: String
        let customerEmail: String
        let serviceCallID: String?
        let invoiceID: String?
        let title: String
        let appointmentSummary: String?
        let invoiceReference: String?
        let balanceDue: Double?
        let estimateID: String?
        let estimateLabel: String?
        let estimateAmount: Double?
        let estimateRevision: String?
        let expiresInDays: Int
    }

    private struct CustomerPortalEstimateResolutionPayload: Codable {
        let responseID: String
        let status: String
        let detail: String?
    }

    static var isConfigured: Bool {
        Config.Backend.isConfigured
    }

    /// Exchanges an Intuit authorization code through the confidential backend bridge.
    /// The backend encrypts the rotating refresh token; the app receives only a
    /// short-lived access token for QBO requests.
    static func exchangeQuickBooksAuthorizationCode(_ code: String, realmID: String) async throws -> QuickBooksOAuthTokens {
        let data = try JSONEncoder().encode(
            QuickBooksCodePayload(code: code, realmID: realmID, environment: Config.QuickBooks.environment.lowercased())
        )
        let responseData = try await send(path: "/api/qbo/exchange", method: "POST", body: data)
        let tokens = try decodeQuickBooksTokens(from: responseData)
        QuickBooksRefreshTokenHealth.recordSuccess()
        return tokens
    }

    /// Requests a new short-lived access token from the backend's encrypted,
    /// server-side QBO connection. No refresh token leaves the backend.
    static func refreshQuickBooksAccessToken(realmID: String, environment: String) async throws -> QuickBooksOAuthTokens {
        let data = try JSONEncoder().encode(
            QuickBooksRefreshPayload(realmID: realmID, environment: environment.lowercased())
        )
        let responseData = try await send(path: "/api/qbo/refresh", method: "POST", body: data)
        let tokens = try decodeQuickBooksTokens(from: responseData)
        QuickBooksRefreshTokenHealth.recordSuccess()
        return tokens
    }

    static func revokeQuickBooksConnection() async throws {
        _ = try await send(path: "/api/qbo/revoke", method: "POST")
        QuickBooksRefreshTokenHealth.clear()
    }

    static func fetchQuickBooksAccountingConfiguration() async throws -> BackendQuickBooksAccountingConfiguration? {
        try await fetchQuickBooksAccountingConfigurationReply().configuration
    }

    /// The server answers for the QuickBooks company it is connected to, which
    /// can differ from the device's saved realm until the device refreshes its
    /// token. Callers that treat "no mapping" as a fact must compare the reply's
    /// context with their own before believing it.
    static func fetchQuickBooksAccountingConfigurationReply() async throws -> QuickBooksAccountingConfigurationReply {
        let data = try await send(path: "/api/qbo/accounting-config", method: "GET")
        let response = try JSONDecoder().decode(QuickBooksAccountingConfigurationResponse.self, from: data)
        return QuickBooksAccountingConfigurationReply(
            realmID: response.realmID,
            environment: response.environment,
            configuration: response.configuration
        )
    }

    static func updateQuickBooksAccountingConfiguration(
        _ configuration: BackendQuickBooksAccountingConfiguration
    ) async throws -> BackendQuickBooksAccountingConfiguration {
        let payload = QuickBooksAccountingConfigurationPayload(
            defaultSalesItemRef: configuration.defaultSalesItemRef,
            defaultSalesItemName: configuration.defaultSalesItemName,
            defaultSalesItemType: configuration.defaultSalesItemType,
            defaultIncomeAccountRef: configuration.defaultIncomeAccountRef,
            defaultIncomeAccountName: configuration.defaultIncomeAccountName,
            defaultIncomeAccountType: configuration.defaultIncomeAccountType,
            defaultExpenseAccountRef: configuration.defaultExpenseAccountRef,
            defaultExpenseAccountName: configuration.defaultExpenseAccountName,
            defaultExpenseAccountType: configuration.defaultExpenseAccountType,
            defaultAPAccountRef: configuration.defaultAPAccountRef,
            defaultAPAccountName: configuration.defaultAPAccountName,
            defaultAPAccountType: configuration.defaultAPAccountType,
            defaultBankAccountRef: configuration.defaultBankAccountRef,
            defaultBankAccountName: configuration.defaultBankAccountName,
            defaultBankAccountType: configuration.defaultBankAccountType,
            defaultCreditCardAccountRef: configuration.defaultCreditCardAccountRef,
            defaultCreditCardAccountName: configuration.defaultCreditCardAccountName,
            defaultCreditCardAccountType: configuration.defaultCreditCardAccountType
        )
        let body = try JSONEncoder().encode(payload)
        let data = try await send(path: "/api/qbo/accounting-config", method: "POST", body: body)
        let response = try JSONDecoder().decode(QuickBooksAccountingConfigurationResponse.self, from: data)
        guard let saved = response.configuration else {
            throw GunnAireBackendError.invalidResponse
        }
        return saved
    }

    private static func decodeQuickBooksTokens(from data: Data) throws -> QuickBooksOAuthTokens {
        let response = try JSONDecoder().decode(QuickBooksTokenResponse.self, from: data)
        return QuickBooksOAuthTokens(
            accessToken: response.accessToken,
            expiration: Date().addingTimeInterval(response.expiresIn)
        )
    }

    static func fetchUsers() async throws -> [BackendAppUserRecord] {
        let data = try await send(path: "/api/users", method: "GET")
        return try JSONDecoder().decode(UsersResponse.self, from: data).users
    }

    static func fetchCurrentUser() async throws -> BackendAppUserRecord {
        let data = try await send(path: "/api/session", method: "GET")
        return try JSONDecoder().decode(BackendSessionRecord.self, from: data).user
    }


    private struct CustomerPublicationList: Decodable { let publications: [CustomerPublicationRecord] }

    static func publishCustomer(_ request: CustomerPublicationRequest) async throws -> CustomerPublicationResponse {
        do {
            let data = try await send(path: "/api/customer-publications", method: "POST", body: JSONEncoder().encode(request))
            let result = try JSONDecoder().decode(CustomerPublicationResponse.self, from: data)
            try result.validate(companyID: request.companyID, realmID: request.realmID,
                                environment: request.environment, customerID: request.localCustomerID)
            return result
        } catch { throw customerPublicationError(error) }
    }

    static func updateCustomer(_ request: QuickBooksCustomerUpdateRequest) async throws -> QuickBooksCustomerUpdateResponse {
        let data: Data
        do {
            data = try await send(path: "/api/customer-publications/update", method: "POST", body: JSONEncoder().encode(request))
        } catch let error as CancellationError {
            throw error
        } catch GunnAireBackendError.server(let status, _) {
            switch status {
            case 409: throw QuickBooksCustomerUpdateError.changed
            // An earlier server answers this route with 400 or 404.
            case 400, 404: throw QuickBooksCustomerUpdateError.rejected
            case 401, 403: throw QuickBooksCustomerUpdateError.accessRequired
            default: throw QuickBooksCustomerUpdateError.unavailable
            }
        } catch {
            throw QuickBooksCustomerUpdateError.unavailable
        }
        guard let response = try? JSONDecoder().decode(QuickBooksCustomerUpdateResponse.self, from: data) else {
            throw QuickBooksCustomerUpdateError.unconfirmed
        }
        return response
    }

    static func customerPublications(companyID: UUID, customerID: UUID) async throws -> [CustomerPublicationRecord] {
        do {
            let path = "/api/customer-publications?companyID=\(companyID.uuidString.lowercased())&localCustomerID=\(customerID.uuidString.lowercased())"
            return try JSONDecoder().decode(CustomerPublicationList.self, from: await send(path: path, method: "GET")).publications
        } catch { throw customerPublicationError(error) }
    }

    static func recoverCustomerPublication(_ id: UUID) async throws -> CustomerPublicationResponse {
        do {
            return try JSONDecoder().decode(CustomerPublicationResponse.self,
                from: await send(path: "/api/customer-publications/\(id.uuidString.lowercased())/recover", method: "POST", body: Data("{}".utf8)))
        } catch { throw customerPublicationError(error) }
    }

    static func cancelCustomerPublication(_ id: UUID) async throws {
        do {
            _ = try await send(path: "/api/customer-publications/\(id.uuidString.lowercased())/cancel", method: "POST", body: Data("{}".utf8))
        } catch { throw customerPublicationError(error) }
    }

    private static func customerPublicationError(_ error: Error) -> CustomerPublicationError {
        if let error = error as? CustomerPublicationError { return error }
        if case GunnAireBackendError.server(let status, _) = error {
            if status == 400 { return .invalidProposal }
            if status == 409 { return .needsReview }
            if status == 401 || status == 403 { return .accessRequired }
        }
        return .unavailable
    }

    static var billingPublicationClient: BillingPublicationClient {
        .init(transport: billingPublicationRequest)
    }

    static func billingPublicationRequest(path: String, method: String, body: Data?) async throws -> Data {
        guard BillingPublicationTransportPolicy.allows(path: path, method: method, bodyBytes: body?.count)
        else { throw BillingPublicationError.invalidProposal }
        guard let identity = CompanyWorkspaceSession.current else { throw BillingPublicationError.accessRequired }
        var request = try makeRequest(path: path, method: method, body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw BillingPublicationError.accessRequired }
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        let controller = CompanyWorkspaceAccessController.shared, generation = controller.generation
        func check() throws {
            try Task.checkCancellation()
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw BillingPublicationError.accessRequired }
        }
        try check()
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request,
                maximum: URLComponents(string: path)?.path.hasSuffix("/connection") == true ? 16_384 : 2 * 1024 * 1024)
            try check()
            return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let status) = error {
                throw GunnAireBackendError.server(statusCode: status, message: "Shared billing was not confirmed.")
            }
            if error is GmailServerHTTPError { throw BillingPublicationError.invalidResponse }
            throw error
        }
    }

    static func documentUploadClient(check: @escaping () throws -> Void) -> QBODocumentUploadClient {
        .init(transport: documentUploadRequest, check: check)
    }

    static func documentUploadRequest(path: String, method: String, body: Data?) async throws -> Data {
        let base = "/api/qbo-document-uploads"
        guard let endpoint = URLComponents(string: path), endpoint.scheme == nil, endpoint.host == nil,
              endpoint.fragment == nil, endpoint.path == base || endpoint.path.hasPrefix(base + "/"),
              let identity = CompanyWorkspaceSession.current else { throw QBODocumentError.access }
        let suffix = String(endpoint.path.dropFirst(base.count))
        let parts = suffix.split(separator: "/", omittingEmptySubsequences: false)
        let exactID = parts.count >= 2 && UUID(uuidString: String(parts[1])).map { $0.uuidString.lowercased() == parts[1] } == true
        let collection = suffix.isEmpty
        let read = method == "GET" && body == nil && (collection || (endpoint.query == nil && exactID &&
            (parts.count == 2 || (parts.count == 3 && parts[2] == "file"))))
        let write = method == "POST" && body != nil && endpoint.query == nil && (collection ||
            (exactID && parts.count == 3 && ["send", "recover", "cancel"].contains(String(parts[2]))))
        guard read || write, (body?.count ?? 0) <= (collection ? ((QBODocumentFileInfo.maximum + 2) / 3) * 4 + 8192 : 4096)
        else { throw QBODocumentError.invalid }
        var request = try makeRequest(path: path, method: method, body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw QBODocumentError.access }
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        let controller = CompanyWorkspaceAccessController.shared, generation = controller.generation
        func check() throws {
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw QBODocumentError.access }
        }
        try check()
        do {
            let maximum = endpoint.path.hasSuffix("/file") ? QBODocumentUploadClient.maximumResponseBytes : 512 * 1024
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: maximum)
            try check()
            return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let status) = error {
                throw GunnAireBackendError.server(statusCode: status, message: "Original file recovery was not confirmed.")
            }
            if error is GmailServerHTTPError { throw QBODocumentError.invalid }
            throw error
        }
    }

    static var qboLinkReviewClient: QuickBooksLinkReviewClient {
        .init(transport: qboLinkReviewRequest)
    }

    static func qboLinkReviewRequest(path: String, method: String, body: Data?) async throws -> Data {
        guard LinkReviewTransportPolicy.allows(path: path, method: method, bodyBytes: body?.count) else { throw QuickBooksLinkReviewError.invalid }
        guard let identity = CompanyWorkspaceSession.current else { throw QuickBooksLinkReviewError.access }
        var request = try makeRequest(path: path, method: method, body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw QuickBooksLinkReviewError.access }
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        let controller = CompanyWorkspaceAccessController.shared, generation = controller.generation
        func check() throws {
            try Task.checkCancellation()
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw QuickBooksLinkReviewError.access }
        }
        try check()
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: 1024 * 1024)
            try check(); return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let status) = error {
                throw GunnAireBackendError.server(statusCode: status, message: "Existing link review was not confirmed.")
            }
            throw QuickBooksLinkReviewClient.safe(error)
        }
    }

    /// Identity/setup-only transport for staff who cannot mount the owner's
    /// private store. Its allowlist must never include operational endpoints.
    static func staffCloudKitSetupRequest(path: String, method: String, body: Data?) async throws -> Data {
        guard CloudKitStaffSetupPolicy.allows(path: path, method: method, bytes: body?.count),
              Config.Backend.usesBusinessIdentity, let stamp = CloudKitStaffSetupStamp.current else { throw CloudKitStaffSharingError.access }
        let candidates = [AppleAuthManager.shared.sessionToken, GoogleAuthManager.shared.applicationSessionToken].compactMap { $0 }
        guard let token = candidates.first(where: { !$0.isEmpty && CompanyWorkspaceSession.digest($0) == stamp.session.tokenFingerprint })
        else { throw CloudKitStaffSharingError.access }
        var request = try baseRequest(path: path, method: method, body: body)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 45; request.cachePolicy = .reloadIgnoringLocalCacheData
        func check() throws {
            try Task.checkCancellation()
            guard CloudKitStaffSetupStamp.current == stamp else { throw CloudKitStaffSharingError.access }
        }
        try check()
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: 512 * 1024)
            try check(); return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let status) = error {
                throw GunnAireBackendError.server(statusCode: status, message: "Staff iCloud setup was not confirmed.")
            }
            throw CloudKitStaffSetupPolicy.safe(error)
        }
    }

    /// Staff may read only projection metadata without mounting the owner's
    /// private store. Payload bytes still require that verified owner store.
    static func staffReplicaDeliveryRequest(path: String) async throws -> Data {
        guard StaffReplicaDeliveryPolicy.allows(path: path), Config.Backend.usesBusinessIdentity,
              let stamp = CloudKitStaffSetupStamp.current else { throw StaffReplicaDeliveryError.access }
        let payload = URLComponents(string: path)?.path.hasSuffix("/cloud-payload") == true
        let candidates = [AppleAuthManager.shared.sessionToken, GoogleAuthManager.shared.applicationSessionToken].compactMap { $0 }
        guard let token = candidates.first(where: { !$0.isEmpty && CompanyWorkspaceSession.digest($0) == stamp.session.tokenFingerprint }) else {
            throw StaffReplicaDeliveryError.access
        }
        let access = CompanyWorkspaceAccessController.shared, generation = access.generation
        func check() throws {
            try Task.checkCancellation()
            guard CloudKitStaffSetupStamp.current == stamp, Date() < stamp.session.expiresAt,
                  !payload || (access.generation == generation && access.authorizedContainer != nil && access.verifiedRole == .admin) else {
                throw StaffReplicaDeliveryError.access
            }
        }
        try check()
        var request = try baseRequest(path: path, method: "GET", body: nil)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let maximum = payload ? ((StaffReplicaManifest.maximumPayloadBytes + 30) / 3) * 4 + 8192 : 8192
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: maximum)
            try check(); return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let code) = error {
                throw GunnAireBackendError.server(statusCode: code, message: "The original staff snapshot was not confirmed.")
            }
            throw StaffReplicaDeliveryPolicy.safe(error)
        }
    }

    /// Only the author can read this bounded, read-only submission history.
    static func staffWorkspaceFieldUpdatesRequest(path: String) async throws -> Data {
        guard StaffWorkspaceFieldUpdatesHTTPPolicy.allows(path: path, method: "GET", body: nil),
              Config.Backend.usesBusinessIdentity, let stamp = CloudKitStaffSetupStamp.current else {
            throw StaffReplicaDeliveryError.access
        }
        let candidates = [AppleAuthManager.shared.sessionToken, GoogleAuthManager.shared.applicationSessionToken].compactMap { $0 }
        guard let token = candidates.first(where: { !$0.isEmpty && CompanyWorkspaceSession.digest($0) == stamp.session.tokenFingerprint }) else {
            throw StaffReplicaDeliveryError.access
        }
        func check() throws {
            try Task.checkCancellation()
            guard CloudKitStaffSetupStamp.current == stamp, Date() < stamp.session.expiresAt else { throw StaffReplicaDeliveryError.access }
        }
        try check()
        var request = try baseRequest(path: path, method: "GET", body: nil)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30; request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: StaffWorkspaceFieldUpdatesPage.maximumBytes)
            try check(); return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let code) = error {
                throw GunnAireBackendError.server(statusCode: code, message: "Field updates could not be verified. Your original submissions are retained.")
            }
            throw StaffReplicaDeliveryPolicy.safe(error)
        }
    }

    /// Staff (and Admin) GET of an authenticated operational media grant or bytes.
    /// Requires `/content/media` or `/content/media/bytes`; never uses owner-only helpers.
    static func staffWorkspaceMediaRequest(path: String, maximum: Int = 8192) async throws -> Data {
        guard StaffWorkspaceContentHTTPPolicy.allows(path: path, method: "GET", body: nil),
              let components = URLComponents(string: path),
              components.path.hasSuffix("/content/media") || components.path.hasSuffix("/content/media/bytes"),
              Config.Backend.usesBusinessIdentity,
              let stamp = CloudKitStaffSetupStamp.current else { throw StaffReplicaDeliveryError.access }
        let candidates = [AppleAuthManager.shared.sessionToken, GoogleAuthManager.shared.applicationSessionToken].compactMap { $0 }
        guard let token = candidates.first(where: { !$0.isEmpty && CompanyWorkspaceSession.digest($0) == stamp.session.tokenFingerprint }) else {
            throw StaffReplicaDeliveryError.access
        }
        func check() throws {
            try Task.checkCancellation()
            guard CloudKitStaffSetupStamp.current == stamp, Date() < stamp.session.expiresAt else {
                throw StaffReplicaDeliveryError.access
            }
        }
        try check()
        var request = try baseRequest(path: path, method: "GET", body: nil)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: maximum)
            try check(); return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let code) = error {
                throw GunnAireBackendError.server(statusCode: code, message: "The original staff media grant was not confirmed.")
            }
            throw StaffReplicaDeliveryPolicy.safe(error)
        }
    }

    /// Staff (and Admin) POST of an operational field command against prepared content.
    /// Requires `/content/commands` with a decoded command body; never uses owner-only helpers.
    static func staffWorkspaceCommandRequest(path: String, body: Data) async throws -> Data {
        guard StaffWorkspaceContentHTTPPolicy.allows(path: path, method: "POST", body: body),
              let components = URLComponents(string: path),
              components.path.hasSuffix("/content/commands"),
              components.query == nil,
              body.count <= 8192,
              Config.Backend.usesBusinessIdentity,
              let stamp = CloudKitStaffSetupStamp.current else { throw StaffReplicaDeliveryError.access }
        let candidates = [AppleAuthManager.shared.sessionToken, GoogleAuthManager.shared.applicationSessionToken].compactMap { $0 }
        guard let token = candidates.first(where: { !$0.isEmpty && CompanyWorkspaceSession.digest($0) == stamp.session.tokenFingerprint }) else {
            throw StaffReplicaDeliveryError.access
        }
        func check() throws {
            try Task.checkCancellation()
            guard CloudKitStaffSetupStamp.current == stamp, Date() < stamp.session.expiresAt else {
                throw StaffReplicaDeliveryError.access
            }
        }
        try check()
        var request = try baseRequest(path: path, method: "POST", body: body)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: 32 * 1024)
            try check(); return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let code) = error {
                throw GunnAireBackendError.server(statusCode: code, message: "The original staff operational command was not confirmed.")
            }
            throw StaffReplicaDeliveryPolicy.safe(error)
        }
    }

    /// Financial intent only: immutable staff invoice-line requests for office review.
    static func staffInvoiceRequest(path: String, body: Data) async throws -> Data {
        guard StaffInvoiceHTTPPolicy.allows(path: path, method: "POST", body: body), Config.Backend.usesBusinessIdentity,
              let stamp = CloudKitStaffSetupStamp.current else { throw StaffReplicaDeliveryError.access }
        let candidates = [AppleAuthManager.shared.sessionToken, GoogleAuthManager.shared.applicationSessionToken].compactMap { $0 }
        guard let token = candidates.first(where: { !$0.isEmpty && CompanyWorkspaceSession.digest($0) == stamp.session.tokenFingerprint }) else {
            throw StaffReplicaDeliveryError.access
        }
        func check() throws {
            try Task.checkCancellation()
            guard CloudKitStaffSetupStamp.current == stamp, Date() < stamp.session.expiresAt else { throw StaffReplicaDeliveryError.access }
        }
        try check()
        var request = try baseRequest(path: path, method: "POST", body: body)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (bytes, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: 32 * 1024)
            try check(); return bytes
        } catch {
            try check()
            if case GmailServerHTTPError.status(let code) = error {
                throw GunnAireBackendError.server(statusCode: code, message: "The original invoice-line request was not confirmed. Keep the saved request for recovery.")
            }
            throw StaffReplicaDeliveryPolicy.safe(error)
        }
    }

    /// Staff (and Admin) GET of an already-prepared full-workspace cloud-key.
    /// Never returns sealed content bytes; never uses the Admin-only owner source helper.
    static func staffWorkspaceCloudKeyRequest(path: String) async throws -> Data {
        guard StaffWorkspaceContentHTTPPolicy.allows(path: path, method: "GET", body: nil),
              URLComponents(string: path)?.path.hasSuffix("/content/cloud-key") == true,
              Config.Backend.usesBusinessIdentity,
              let stamp = CloudKitStaffSetupStamp.current else { throw StaffReplicaDeliveryError.access }
        let candidates = [AppleAuthManager.shared.sessionToken, GoogleAuthManager.shared.applicationSessionToken].compactMap { $0 }
        guard let token = candidates.first(where: { !$0.isEmpty && CompanyWorkspaceSession.digest($0) == stamp.session.tokenFingerprint }) else {
            throw StaffReplicaDeliveryError.access
        }
        func check() throws {
            try Task.checkCancellation()
            guard CloudKitStaffSetupStamp.current == stamp, Date() < stamp.session.expiresAt else {
                throw StaffReplicaDeliveryError.access
            }
        }
        try check()
        var request = try baseRequest(path: path, method: "GET", body: nil)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: 8192)
            try check(); return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let code) = error {
                throw GunnAireBackendError.server(statusCode: code, message: "The original full-workspace cloud key was not confirmed.")
            }
            throw StaffReplicaDeliveryPolicy.safe(error)
        }
    }

    /// Owner source reads and mutations never use the staff metadata exception.
    static func staffReplicaSourceRequest(path: String, method: String, body: Data?) async throws -> Data {
        guard (StaffReplicaSourceTransportPolicy.allows(path: path, method: method, body: body)
               || StaffWorkspacePublicationTransportPolicy.allows(path: path, method: method, body: body)
               || StaffOwnerFieldEditTransport.allows(path: path, method: method, body: body)
               || StaffOwnerInvoiceTransport.allows(path: path, method: method, body: body)
               || StaffWorkspaceContentHTTPPolicy.allows(path: path, method: method, body: body)),
              let stamp = CompanyWorkspaceAccessController.shared.operationStamp,
              CompanyWorkspaceAccessController.shared.verifiedRole == .admin else { throw StaffReplicaSourceSyncError.access }
        var request = try makeRequest(path: path, method: method, body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == stamp.session.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw StaffReplicaSourceSyncError.access }
        func check() throws {
            try Task.checkCancellation()
            let access = CompanyWorkspaceAccessController.shared
            guard access.operationStamp == stamp, access.verifiedRole == .admin, access.authorizedContainer != nil,
                  Date() < stamp.session.expiresAt else {
                throw StaffReplicaSourceSyncError.access
            }
        }
        try check()
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let invoiceRequest = StaffOwnerInvoiceTransport.allows(path: path, method: method, body: body)
            let maximum = invoiceRequest ? StaffOwnerInvoiceTransport.maximumResponseBytes :
                (StaffOwnerFieldEditTransport.allows(path: path, method: method, body: body)
                    ? StaffOwnerFieldEditTransport.maximumResponseBytes : 8 * 1024 * 1024)
            let (data, response) = try await GmailServerHTTPTransfer.data(for: request, maximum: maximum, acceptedStatusCodes: [200, 409])
            try check()
            if response.statusCode == 409 {
                struct Rejection: Decodable { let code: String }
                guard data.count <= 8192, let value = try? JSONDecoder().decode(Rejection.self, from: data),
                      (["source_changed", "record_changed", "deletion_changed", "field_changed", "edit_claimed", "edit_changed", "edit_not_prepared", "edit_not_published", "edit_resolved", "edit_published"].contains(value.code)
                       || (invoiceRequest && StaffOwnerInvoiceTransport.rejectionCodes.contains(value.code))) else { throw StaffReplicaSourceSyncError.invalid }
                if method == "POST" { throw StaffReplicaSourceRejected(code: value.code) }
                throw StaffReplicaSourceSyncError.sourceChanged
            }
            return data
        } catch {
            try check()
            if error is StaffReplicaSourceRejected || error is StaffReplicaSourceSyncError { throw error }
            throw StaffReplicaSourceSyncError.unavailable
        }
    }

    /// Preparing snapshots requires the verified private owner store and a
    /// business session. This is not part of the pre-store staff GET exception.
    static func staffReplicaPreparationRequest(path: String, body: Data) async throws -> Data {
        let access = CompanyWorkspaceAccessController.shared
        guard StaffReplicaPreparationPolicy.allows(path: path, body: body), let stamp = access.operationStamp,
              access.verifiedRole == .admin else { throw StaffReplicaDeliveryError.access }
        var request = try makeRequest(path: path, method: "POST", body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == stamp.session.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw StaffReplicaDeliveryError.access }
        func check() throws {
            try Task.checkCancellation()
            guard access.operationStamp == stamp, access.verifiedRole == .admin, access.authorizedContainer != nil,
                  Date() < stamp.session.expiresAt else { throw StaffReplicaDeliveryError.access }
        }
        try check(); request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await GmailServerHTTPTransfer.data(for: request, maximum: 8192, acceptedStatusCodes: [200, 409])
            try check()
            if response.statusCode == 409 {
                struct Rejection: Decodable { let code: String }
                guard let value = try? JSONDecoder().decode(Rejection.self, from: data), value.code == "source_changed" else {
                    throw StaffReplicaDeliveryError.changed
                }
                throw StaffReplicaPreparationRejected()
            }
            return data
        } catch {
            try check()
            if error is StaffReplicaPreparationRejected { throw error }
            throw StaffReplicaDeliveryPolicy.safe(error)
        }
    }

    static func sharedTimeRequest(path: String, method: String, body: Data?) async throws -> Data {
        guard SharedTimeTransportPolicy.allows(path: path, method: method, bodyBytes: body?.count) else { throw SharedTimeError.invalid }
        guard let identity = CompanyWorkspaceSession.current else { throw SharedTimeError.access }
        var request = try makeRequest(path: path, method: method, body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw SharedTimeError.access }
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        let controller = CompanyWorkspaceAccessController.shared, generation = controller.generation
        func check() throws {
            try Task.checkCancellation()
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw SharedTimeError.access }
        }
        try check()
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: 512 * 1024)
            try check(); return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let status) = error {
                throw GunnAireBackendError.server(statusCode: status, message: "Shared time action was not confirmed.")
            }
            throw SharedTimeError.safe(error)
        }
    }

    private struct CatalogPublicationList: Decodable { let publications: [CatalogPublicationRecord] }

    static func catalogPublicationRequest(path: String, method: String, body: Data?) async throws -> Data {
        guard CatalogPublicationTransportPolicy.allows(path: path, method: method, bodyBytes: body?.count)
        else { throw CatalogPublicationError.invalidProposal }
        guard let identity = CompanyWorkspaceSession.current else { throw CatalogPublicationError.accessRequired }
        var request = try makeRequest(path: path, method: method, body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw CatalogPublicationError.accessRequired }
        request.timeoutInterval = 100; request.cachePolicy = .reloadIgnoringLocalCacheData
        let controller = CompanyWorkspaceAccessController.shared, generation = controller.generation
        func check() throws {
            try Task.checkCancellation()
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw CatalogPublicationError.accessRequired }
        }
        try check()
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: 256 * 1024)
            try check()
            return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let status) = error {
                throw GunnAireBackendError.server(statusCode: status, message: "Shared catalog action was not confirmed.")
            }
            throw SharedCatalogClient.safe(error)
        }
    }

    static func publishCatalog(_ request: CatalogPublicationRequest) async throws -> CatalogPublicationResponse {
        do {
            let data = try await catalogPublicationRequest(path: "/api/catalog-publications", method: "POST", body: JSONEncoder().encode(request))
            let result = try JSONDecoder().decode(CatalogPublicationResponse.self, from: data)
            try result.validate(companyID: request.companyID, realmID: request.realmID,
                                environment: request.environment, itemID: request.localItemID)
            return result
        } catch { throw catalogError(error) }
    }

    static func catalogPublications(companyID: UUID, itemID: UUID) async throws -> [CatalogPublicationRecord] {
        do {
            let path = "/api/catalog-publications?companyID=\(companyID.uuidString.lowercased())&localItemID=\(itemID.uuidString.lowercased())"
            return try JSONDecoder().decode(CatalogPublicationList.self, from: await catalogPublicationRequest(path: path, method: "GET", body: nil)).publications
        } catch { throw catalogError(error) }
    }

    static func recoverCatalogPublication(_ id: UUID) async throws -> CatalogPublicationResponse {
        do {
            return try JSONDecoder().decode(CatalogPublicationResponse.self,
                from: await catalogPublicationRequest(path: "/api/catalog-publications/\(id.uuidString.lowercased())/recover",
                                 method: "POST", body: Data("{}".utf8)))
        } catch { throw catalogError(error) }
    }

    static func cancelCatalogPublication(_ id: UUID) async throws {
        do {
            _ = try await catalogPublicationRequest(path: "/api/catalog-publications/\(id.uuidString.lowercased())/cancel",
                               method: "POST", body: Data("{}".utf8))
        } catch { throw catalogError(error) }
    }

    private static func catalogError(_ error: Error) -> CatalogPublicationError {
        if let error = error as? CatalogPublicationError { return error }
        if case GunnAireBackendError.server(let status, _) = error {
            if status == 400 { return .invalidProposal }
            if status == 409 { return .needsReview }
            if status == 401 || status == 403 { return .accessRequired }
        }
        return .unavailable
    }


    private struct PaymentAttemptEnvelope: Decodable { let attempt: PaymentAttemptRecord }
    private struct PaymentAttemptListEnvelope: Decodable { let attempts: [PaymentAttemptRecord] }

    static func reservePaymentAttempt(_ intent: PaymentAttemptIntent) async throws -> PaymentAttemptRecord {
        do {
            let data = try await send(path: "/api/payment-attempts", method: "POST", body: JSONEncoder().encode(intent))
            return try JSONDecoder().decode(PaymentAttemptEnvelope.self, from: data).attempt
        } catch let error as GunnAireBackendError {
            if case .server(let status, _) = error, status == 409 { throw PaymentAttemptError.needsReview }
            throw PaymentAttemptError.unavailable
        } catch { throw PaymentAttemptError.unavailable }
    }

    static func updatePaymentAttempt(_ id: UUID, action: String, reference: String?) async throws -> PaymentAttemptRecord {
        var payload: [String: String] = [:]
        switch action {
        case "begin", "cancel", "unknown":
            guard reference == nil else { throw PaymentAttemptError.needsReview }
        case "confirm", "complete":
            guard let reference, PaymentAttemptRecord.isReference(reference) else { throw PaymentAttemptError.needsReview }
            payload[action == "confirm" ? "providerID" : "accountingID"] = reference
        default: throw PaymentAttemptError.needsReview
        }
        do {
            let data = try await send(path: "/api/payment-attempts/\(id.uuidString.lowercased())/\(action)",
                                      method: "POST", body: JSONEncoder().encode(payload))
            return try JSONDecoder().decode(PaymentAttemptEnvelope.self, from: data).attempt
        } catch { throw PaymentAttemptError.needsReview }
    }

    static func fetchPaymentAttempt(_ id: UUID) async throws -> PaymentAttemptRecord {
        do {
            let data = try await send(path: "/api/payment-attempts/\(id.uuidString.lowercased())", method: "GET")
            return try JSONDecoder().decode(PaymentAttemptEnvelope.self, from: data).attempt
        } catch { throw PaymentAttemptError.needsReview }
    }

    static func fetchPaymentAttempts(companyID: UUID, invoiceID: UUID) async throws -> [PaymentAttemptRecord] {
        do {
            let data = try await send(path: "/api/payment-attempts?companyID=\(companyID.uuidString.lowercased())&invoiceID=\(invoiceID.uuidString.lowercased())", method: "GET")
            let records = try JSONDecoder().decode(PaymentAttemptListEnvelope.self, from: data).attempts
            guard records.allSatisfy({ $0.intent.companyID == companyID && $0.intent.invoiceID == invoiceID }) else {
                throw PaymentAttemptError.needsReview
            }
            return records
        } catch { throw PaymentAttemptError.needsReview }
    }

    static func fetchCompanyWorkspace() async throws -> BackendCompanyWorkspaceResponse {
        let data = try await send(path: "/api/workspace", method: "GET")
        return try JSONDecoder().decode(BackendCompanyWorkspaceResponse.self, from: data)
    }

    /// Call only from explicit administrator onboarding, never as a side effect
    /// of login or record discovery. The server rechecks recent authentication
    /// and makes the first binding immutable. Existing data must be reviewed
    /// before the UI passes ownership confirmation.
    static func approveCompanyCloudKitWorkspace(
        _ approval: CompanyCloudKitApprovalRequest
    ) async throws -> CompanyCloudKitBinding {
        let body = try JSONEncoder().encode(approval)
        let data = try await send(path: "/api/workspace/bind", method: "POST", body: body)
        let result = try JSONDecoder().decode(BackendCompanyCloudKitApprovalResponse.self, from: data).binding
        guard result.isValid,
              result.companyID.uuidString.lowercased() == approval.expectedCompanyID,
              result.containerID == approval.containerID,
              result.environment == approval.environment,
              result.cloudAccountHash == approval.cloudAccountHash else {
            throw GunnAireBackendError.invalidResponse
        }
        return result
    }

    static func exchangeAppleIdentity(
        identityToken: String,
        nonce: String
    ) async throws -> BackendApplicationSessionResponse {
        guard Config.Backend.isProductionReady else { throw GunnAireBackendError.notConfigured }
        let payload = AppleIdentityPayload(identityToken: identityToken, nonce: nonce)
        let body = try JSONEncoder().encode(payload)
        let data = try await sendUnauthenticated(path: "/api/auth/apple", method: "POST", body: body)
        return try JSONDecoder().decode(BackendApplicationSessionResponse.self, from: data)
    }

    static func exchangeGoogleIdentity(
        identityToken: String
    ) async throws -> BackendApplicationSessionResponse {
        guard Config.Backend.isProductionReady else { throw GunnAireBackendError.notConfigured }
        let payload = GoogleIdentityPayload(identityToken: identityToken)
        let body = try JSONEncoder().encode(payload)
        let data = try await sendUnauthenticated(path: "/api/auth/google", method: "POST", body: body)
        return try JSONDecoder().decode(BackendApplicationSessionResponse.self, from: data)
    }

    static func revokeApplicationSession(_ token: String) async throws {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = try await sendWithBearerToken(
            path: "/api/auth/logout",
            method: "POST",
            token: token
        )
    }

    static func registerStaffPushDevice(
        installationID: UUID,
        deviceToken: String,
        platform: String,
        environment: String,
        bundleID: String,
        appVersion: String,
        appBuild: String
    ) async throws -> BackendStaffPushRegistrationResponse {
        let payload = StaffPushDevicePayload(
            installationID: installationID.uuidString,
            deviceToken: deviceToken,
            platform: platform,
            environment: environment,
            bundleID: bundleID,
            appVersion: appVersion,
            appBuild: appBuild
        )
        let body = try JSONEncoder().encode(payload)
        let data = try await send(path: "/api/push-devices", method: "POST", body: body)
        return try JSONDecoder().decode(BackendStaffPushRegistrationResponse.self, from: data)
    }

    static func fetchCurrentStaffPushDevice(
        installationID: UUID
    ) async throws -> BackendStaffPushRegistrationResponse {
        let encodedID = installationID.uuidString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
            ?? installationID.uuidString
        let data = try await send(
            path: "/api/push-devices/current?installationID=\(encodedID)",
            method: "GET"
        )
        return try JSONDecoder().decode(BackendStaffPushRegistrationResponse.self, from: data)
    }

    static func deactivateStaffPushDevice(installationID: UUID) async throws -> Bool {
        let encodedID = installationID.uuidString.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            ?? installationID.uuidString
        let data = try await send(path: "/api/push-devices/\(encodedID)", method: "DELETE")
        return try JSONDecoder().decode(BackendStaffPushDeactivationResponse.self, from: data).deactivated
    }

    static func deactivateStaffPushDevice(
        installationID: UUID,
        applicationSessionToken: String
    ) async throws -> Bool {
        let encodedID = installationID.uuidString.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            ?? installationID.uuidString
        let data = try await sendWithBearerToken(
            path: "/api/push-devices/\(encodedID)",
            method: "DELETE",
            token: applicationSessionToken
        )
        return try JSONDecoder().decode(BackendStaffPushDeactivationResponse.self, from: data).deactivated
    }

    /// Works on whichever context it is handed; the workspace unlock calls it
    /// from a background model actor, the views from the main context.
    @discardableResult
    nonisolated static func applyVerifiedUser(
        _ remoteUser: BackendAppUserRecord,
        into modelContext: ModelContext,
        currentUsers: [AppUser],
        technicians: [Technician]
    ) -> [AppUser] {
        let email = AppAccess.normalizedEmail(remoteUser.email)
        guard !email.isEmpty else { return currentUsers }
        let role = AppUserRole.allCases.first {
            $0.rawValue.caseInsensitiveCompare(remoteUser.role) == .orderedSame
        } ?? .standard
        let matches = currentUsers.filter { AppAccess.normalizedEmail($0.email) == email }
        let user = matches.first ?? AppUser(email: email, role: role, isActive: remoteUser.isActive)
        if matches.isEmpty {
            modelContext.insert(user)
        }
        // Assign only when the value differs. The server still overwrites a
        // diverged local record; an unchanged record must not become dirty on
        // every foreground refresh and re-queue a CloudKit export.
        for match in matches.isEmpty ? [user] : matches {
            if match.email != email { match.email = email }
            if match.roleRawValue != role.rawValue { match.role = role }
            if match.isActive != remoteUser.isActive { match.isActive = remoteUser.isActive }
        }
        if remoteUser.isActive {
            _ = AppAccess.ensureTechnicianRecord(for: email, technicians: technicians, modelContext: modelContext)
        }
        if modelContext.hasChanges { try? modelContext.save() }
        _ = AppUserDataMaintenance.collapseCloudKitDuplicates(
            matches.isEmpty ? currentUsers + [user] : currentUsers,
            modelContext: modelContext
        )
        let descriptor = FetchDescriptor<AppUser>(sortBy: [SortDescriptor(\AppUser.email)])
        return (try? modelContext.fetch(descriptor)) ?? currentUsers
    }

    @discardableResult
    @MainActor
    static func refreshCurrentUser(
        into modelContext: ModelContext,
        currentUsers: [AppUser],
        technicians: [Technician]
    ) async throws -> [AppUser] {
        let remoteUser = try await fetchCurrentUser()
        return applyVerifiedUser(
            remoteUser,
            into: modelContext,
            currentUsers: currentUsers,
            technicians: technicians
        )
    }

    static func fetchPaymentCollections() async throws -> [BackendPaymentCollectionRecord] {
        let data = try await send(path: "/api/payments", method: "GET")
        return try decodePaymentCollections(from: data)
    }

    static func fetchFieldPaymentAssignments() async throws -> [BackendFieldPaymentAssignmentRecord] {
        let data = try await send(path: "/api/field-payment-assignments", method: "GET")
        return try JSONDecoder().decode(FieldPaymentAssignmentsResponse.self, from: data).assignments
    }

    static func createFieldPaymentAssignment(
        invoice: Invoice,
        amount: Double,
        assignedTo email: String
    ) async throws -> BackendFieldPaymentAssignmentRecord {
        let payload = FieldPaymentAssignmentPayload(
            invoiceID: invoice.id.uuidString,
            customerName: invoice.customer.name,
            amount: amount,
            assignedTo: AppAccess.normalizedEmail(email)
        )
        let data = try JSONEncoder().encode(payload)
        let responseData = try await send(path: "/api/field-payment-assignments", method: "POST", body: data)
        return try JSONDecoder().decode(FieldPaymentAssignmentResponse.self, from: responseData).assignment
    }

    static func acceptFieldPaymentAssignment(id: String) async throws -> BackendFieldPaymentAssignmentRecord {
        let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let data = try await send(path: "/api/field-payment-assignments/\(encodedID)/accept", method: "POST")
        return try JSONDecoder().decode(FieldPaymentAssignmentResponse.self, from: data).assignment
    }

    static func cancelFieldPaymentAssignment(id: String) async throws -> BackendFieldPaymentAssignmentRecord {
        let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let data = try await send(path: "/api/field-payment-assignments/\(encodedID)", method: "DELETE")
        return try JSONDecoder().decode(FieldPaymentAssignmentResponse.self, from: data).assignment
    }

    static func decodePaymentCollections(from data: Data) throws -> [BackendPaymentCollectionRecord] {
        try JSONDecoder().decode(PaymentsResponse.self, from: data).payments
    }

    static func fetchDocuments() async throws -> [BackendDocumentRecord] {
        let data = try await send(path: "/api/documents", method: "GET")
        return try decodeDocuments(from: data)
    }

    static func fetchCustomerCommunications() async throws -> [BackendCustomerCommunicationRecord] {
        let data = try await send(path: "/api/communications", method: "GET")
        return try JSONDecoder().decode(CommunicationsResponse.self, from: data).communications
    }

    static func fetchServiceRequests() async throws -> [BackendServiceRequestRecord] {
        let data = try await send(path: "/api/service-requests", method: "GET")
        return try JSONDecoder().decode(ServiceRequestsResponse.self, from: data).serviceRequests
    }

    static func fetchAuditEvents() async throws -> [BackendAuditEventRecord] {
        let data = try await send(path: "/api/audit-events", method: "GET")
        return try JSONDecoder().decode(AuditEventsResponse.self, from: data).events
    }

    static func fetchReadiness() async throws -> BackendReadinessSnapshot {
        let data = try await send(path: "/api/readiness", method: "GET")
        return try decodeReadiness(from: data)
    }

    static func decodeReadiness(from data: Data) throws -> BackendReadinessSnapshot {
        try JSONDecoder().decode(BackendReadinessSnapshot.self, from: data)
    }

    static func fetchCustomerFinancingReadiness() async throws -> CustomerFinancingReadiness {
        let data = try await send(path: "/api/customer-financing", method: "GET")
        return try decodeCustomerFinancingReadiness(from: data)
    }

    static func decodeCustomerFinancingReadiness(from data: Data) throws -> CustomerFinancingReadiness {
        try JSONDecoder().decode(CustomerFinancingReadiness.self, from: data)
    }

    static func fetchSupplierConnectors() async throws -> [SupplierConnectorReadiness] {
        let data = try await send(path: "/api/supplier-connectors", method: "GET")
        return try JSONDecoder().decode(SupplierConnectorsResponse.self, from: data).connectors
    }

    static func decodeSupplierConnectors(from data: Data) throws -> [SupplierConnectorReadiness] {
        try JSONDecoder().decode(SupplierConnectorsResponse.self, from: data).connectors
    }

    static func submitSupplierOrder(
        _ order: PurchaseOrder,
        connectorKind: SupplierConnectorKind,
        supplierLocation: String?
    ) async throws -> SupplierConnectorOrderAcceptance {
        let payload = SupplierOrderPayload(
            contractVersion: SupplierConnectorContract.currentVersion,
            connectorKind: connectorKind,
            purchaseOrderID: order.id.uuidString.lowercased(),
            purchaseOrderNumber: order.number,
            serviceCallID: order.serviceCallID?.uuidString.lowercased(),
            vendorName: order.vendorName,
            lines: order.purchaseOrderLines.map { line in
                SupplierOrderPayload.Line(
                    lineID: line.id.uuidString.lowercased(),
                    itemName: line.itemName,
                    internalSKU: line.itemSKU?.nilIfBlank,
                    supplierPartNumber: line.vendorPartNumber?.nilIfBlank,
                    quantity: line.quantity,
                    expectedUnitCost: line.unitCost
                )
            },
            expectedShippingCost: order.shippingCost,
            currencyCode: "USD",
            supplierLocation: supplierLocation?.nilIfBlank,
            priceAvailabilityCheckedAt: nil,
            orderNotes: order.userNotes
        )
        let body = try JSONEncoder().encode(payload)
        let idempotencyKey = "po:\(order.id.uuidString.lowercased()):\(Int(order.updatedAt.timeIntervalSince1970 * 1_000))"
        let data = try await send(
            path: "/api/supplier-connectors/orders",
            method: "POST",
            body: body,
            headers: ["Idempotency-Key": idempotencyKey]
        )
        let wire = try JSONDecoder().decode(SupplierOrderResponse.self, from: data).acceptance
        guard let purchaseOrderID = UUID(uuidString: wire.purchaseOrderID),
              let confirmedAt = supplierConnectorDate(from: wire.confirmedAt),
              let priceAvailabilityCheckedAt = supplierConnectorDate(from: wire.priceAvailabilityCheckedAt),
              wire.confirmedLines.allSatisfy({ UUID(uuidString: $0.lineID) != nil }) else {
            throw GunnAireBackendError.invalidResponse
        }
        return SupplierConnectorOrderAcceptance(
            contractVersion: wire.contractVersion,
            purchaseOrderID: purchaseOrderID,
            purchaseOrderNumber: wire.purchaseOrderNumber,
            connectorKind: wire.connectorKind,
            externalOrderID: wire.externalOrderID,
            reference: wire.reference,
            supplierLocation: wire.supplierLocation,
            confirmedLines: wire.confirmedLines.compactMap { line in
                guard let lineID = UUID(uuidString: line.lineID) else { return nil }
                return SupplierConnectorAcceptedLine(
                    lineID: lineID,
                    supplierPartNumber: line.supplierPartNumber,
                    confirmedQuantity: line.confirmedQuantity,
                    confirmedUnitCost: line.confirmedUnitCost
                )
            },
            confirmedShippingCost: wire.confirmedShippingCost,
            currencyCode: wire.currencyCode,
            confirmedByEmail: wire.confirmedByEmail,
            confirmedAt: confirmedAt,
            priceAvailabilityCheckedAt: priceAvailabilityCheckedAt,
            idempotencyKey: wire.idempotencyKey,
            replayed: wire.replayed
        )
    }

    private static func supplierConnectorDate(from value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    static func fetchQuickBooksWebhookEvents() async throws -> [BackendQuickBooksWebhookEvent] {
        let data = try await send(path: "/api/qbo/webhook-events", method: "GET")
        return try decodeQuickBooksWebhookEvents(from: data)
    }

    static func decodeQuickBooksWebhookEvents(from data: Data) throws -> [BackendQuickBooksWebhookEvent] {
        try JSONDecoder().decode(QuickBooksWebhookEventsResponse.self, from: data).events
    }

    static func acknowledgeQuickBooksWebhookEvents(ids: [String]) async throws {
        let uniqueIDs = Array(Set(ids.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })).sorted()
        guard !uniqueIDs.isEmpty else { return }
        let body = try JSONEncoder().encode(QuickBooksWebhookAcknowledgementPayload(eventIDs: uniqueIDs))
        _ = try await send(path: "/api/qbo/webhook-events/acknowledge", method: "POST", body: body)
    }

    static func claimServiceRequest(id: String) async throws {
        let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        _ = try await send(path: "/api/service-requests/\(encodedID)/claim", method: "POST")
    }

    static func fetchCustomerAccounts() async throws -> [BackendCustomerAccountRecord] {
        let data = try await send(path: "/api/customer-accounts", method: "GET")
        return try JSONDecoder().decode(CustomerAccountsResponse.self, from: data).customerAccounts
    }

    static func fetchCustomerAccount(id: String) async throws -> BackendCustomerAccountRecord {
        let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let data = try await send(path: "/api/customer-accounts/\(encodedID)", method: "GET")
        return try JSONDecoder().decode(CustomerAccountLinkResponse.self, from: data).customerAccount
    }

    static func linkCustomerAccount(id: String, customerID: UUID, quickBooksID: String?) async throws -> BackendCustomerAccountRecord {
        let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let payload = CustomerAccountLinkPayload(customerID: customerID.uuidString, quickBooksID: quickBooksID)
        let data = try JSONEncoder().encode(payload)
        let responseData = try await send(path: "/api/customer-accounts/\(encodedID)/link", method: "POST", body: data)
        return try JSONDecoder().decode(CustomerAccountLinkResponse.self, from: responseData).customerAccount
    }

    static func createCustomerPortalLink(
        customer: Customer,
        serviceCall: ServiceCall,
        invoice: Invoice?,
        estimate: Estimate? = nil,
        balanceDue: Double?,
        expiresInDays: Int
    ) async throws -> BackendCustomerPortalLink {
        guard let email = customer.email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty else {
            throw GunnAireBackendError.server(statusCode: 400, message: "The customer needs an email address before creating a portal link.")
        }
        let invoiceReference = invoice.map { $0.quickBooksID?.isEmpty == false ? $0.quickBooksID! : String($0.id.uuidString.prefix(8)) }
        let payload = CustomerPortalLinkPayload(
            customerName: customer.name,
            customerEmail: email,
            serviceCallID: serviceCall.id.uuidString,
            invoiceID: invoice?.id.uuidString,
            title: estimate != nil
                ? "Your GunnAire estimate and service update"
                : (invoice == nil ? "Your GunnAire service update" : "Your GunnAire appointment and invoice"),
            appointmentSummary: serviceCall.customerAppointmentSummary,
            invoiceReference: invoiceReference,
            balanceDue: balanceDue,
            estimateID: estimate?.id.uuidString,
            estimateLabel: estimate?.proposalLabel,
            estimateAmount: estimate?.amount,
            estimateRevision: estimate?.customerPortalRevision,
            expiresInDays: expiresInDays
        )
        let data = try JSONEncoder().encode(payload)
        let responseData = try await send(path: "/api/customer-portal-links", method: "POST", body: data)
        return try JSONDecoder().decode(BackendCustomerPortalLink.self, from: responseData)
    }

    static func fetchCustomerPortalLinks() async throws -> [BackendCustomerPortalLinkRecord] {
        let data = try await send(path: "/api/customer-portal-links", method: "GET")
        return try JSONDecoder().decode(CustomerPortalLinksResponse.self, from: data).links
    }

    static func revokeCustomerPortalLink(id: String) async throws {
        let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        _ = try await send(path: "/api/customer-portal-links/\(encodedID)", method: "DELETE")
    }

    static func resolveCustomerPortalEstimateResponse(
        linkID: String,
        responseID: String,
        status: String,
        detail: String? = nil
    ) async throws -> BackendCustomerPortalLinkRecord {
        let encodedID = linkID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? linkID
        let payload = CustomerPortalEstimateResolutionPayload(
            responseID: responseID,
            status: status,
            detail: detail
        )
        let data = try JSONEncoder().encode(payload)
        let responseData = try await send(
            path: "/api/customer-portal-links/\(encodedID)/estimate-response-resolution",
            method: "POST",
            body: data
        )
        return try JSONDecoder().decode(BackendCustomerPortalLinkRecord.self, from: responseData)
    }

    static func importServiceRequests(into container: ModelContainer) async throws -> Int {
        let remoteRequests = try await fetchServiceRequests()
        return try await ServiceRequestImportStore(container: container).persist(remoteRequests)
    }

    @discardableResult
    static func uploadCustomerCommunication(_ communication: CustomerCommunication) async throws -> BackendCustomerCommunicationRecord {
        try await uploadCustomerCommunication(payload: communicationPayload(for: communication))
    }

    /// Sends an already-built payload. Callers on a background model actor
    /// build the payload on their own context, then await this.
    @discardableResult
    static func uploadCustomerCommunication(payload: CustomerCommunicationPayload,
                                            originatingOperation: WorkspaceProviderOperation? = nil) async throws -> BackendCustomerCommunicationRecord {
        let operation = try retainingUploadOperation(originatingOperation)
        let responseData = try await operation.prepareAndPerformExternalMutation(prepare: {
            try await Task.detached(priority: .utility) { try JSONEncoder().encode(payload) }.value
        }, perform: { data in
            try await send(path: "/api/communications", method: "POST", body: data)
        })
        let decoded = try await Task.detached(priority: .utility) {
            try JSONDecoder().decode(BackendCustomerCommunicationRecord.self, from: responseData)
        }.value
        try operation.check()
        return decoded
    }

    /// Reads the model synchronously, so it must be called on the context
    /// that owns `communication`.
    nonisolated static func communicationPayload(for communication: CustomerCommunication) -> CustomerCommunicationPayload {
        CustomerCommunicationPayload(
            id: communication.id.uuidString,
            customerName: communication.customer.name,
            customerEmail: communication.customer.email,
            serviceCallID: communication.serviceCallID?.uuidString,
            invoiceID: communication.invoiceID?.uuidString,
            estimateID: communication.estimateID?.uuidString,
            maintenanceContractID: communication.maintenanceContractID?.uuidString,
            channel: communication.channel,
            direction: communication.direction,
            recipient: communication.recipient,
            subject: communication.subject,
            deliveryStatus: communication.deliveryStatus,
            workflow: communication.workflow.rawValue,
            templateVersion: communication.templateVersion,
            consentSnapshot: communication.consentSnapshot,
            providerStatusDetail: communication.providerStatusDetail,
            deliveredAt: communication.deliveredAt.map { ISO8601DateFormatter().string(from: $0) },
            attachmentFileNames: communication.attachmentFileNames,
            providerMessageID: communication.providerMessageID,
            occurredAt: ISO8601DateFormatter().string(from: communication.createdAt)
        )
    }

    static func decodeDocuments(from data: Data) throws -> [BackendDocumentRecord] {
        try JSONDecoder().decode(DocumentsResponse.self, from: data).documents
    }

    static func downloadDocument(id: String) async throws -> Data {
        guard let identity = CompanyWorkspaceSession.current else { throw CompanyDocumentContentError.access }
        let controller = CompanyWorkspaceAccessController.shared, generation = controller.generation
        func check() throws {
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw CompanyDocumentContentError.access }
        }
        return try await CompanyDocumentContentClient(request: { path, maximum in
            try check()
            guard CompanyDocumentContentClient.allows(path, maximum: maximum) else { throw CompanyDocumentContentError.invalid }
            var request = try makeRequest(path: path, method: "GET", body: nil)
            let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
            guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
                  request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw CompanyDocumentContentError.access }
            request.cachePolicy = .reloadIgnoringLocalCacheData
            do {
                let (bytes, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: maximum)
                try check(); return bytes
            } catch {
                try check()
                throw CompanyDocumentContentError.transportFailure(error)
            }
        }, check: check).download(id: id)
    }

    @discardableResult
    @MainActor
    static func refreshUsers(
        into modelContext: ModelContext,
        currentUsers: [AppUser],
        technicians: [Technician]
    ) async throws -> [AppUser] {
        let remoteUsers = try await fetchUsers()
        var knownTechnicians = technicians

        for remoteUser in remoteUsers {
            let email = AppAccess.normalizedEmail(remoteUser.email)
            guard !email.isEmpty else { continue }
            let role = AppUserRole.allCases.first {
                $0.rawValue.caseInsensitiveCompare(remoteUser.role) == .orderedSame
            } ?? .standard

            if let existing = currentUsers.first(where: { $0.email == email }) {
                existing.role = role
                existing.isActive = remoteUser.isActive
                if remoteUser.isActive {
                    let technician = AppAccess.ensureTechnicianRecord(
                        for: email,
                        technicians: knownTechnicians,
                        modelContext: modelContext
                    )
                    knownTechnicians.append(technician)
                }
            } else {
                let user = AppUser(email: email, role: role, isActive: remoteUser.isActive)
                modelContext.insert(user)
                if remoteUser.isActive {
                    let technician = AppAccess.ensureTechnicianRecord(
                        for: email,
                        technicians: knownTechnicians,
                        modelContext: modelContext
                    )
                    knownTechnicians.append(technician)
                }
            }
        }

        try? modelContext.save()
        let descriptor = FetchDescriptor<AppUser>(sortBy: [SortDescriptor(\AppUser.email)])
        return (try? modelContext.fetch(descriptor)) ?? currentUsers
    }

    @discardableResult
    static func upsertUser(email: String, role: AppUserRole, isActive: Bool) async throws -> BackendAppUserRecord {
        let payload = UserPayload(
            email: AppAccess.normalizedEmail(email),
            role: role.rawValue,
            isActive: isActive
        )
        let body = try JSONEncoder().encode(payload)
        let data = try await send(path: "/api/users", method: "POST", body: body)
        return try JSONDecoder().decode(BackendAppUserRecord.self, from: data)
    }

    static func deactivateUser(email: String) async throws {
        let encodedEmail = AppAccess.normalizedEmail(email).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? email
        _ = try await send(path: "/api/users/\(encodedEmail)", method: "DELETE")
    }

    @discardableResult
    static func uploadDocument(
        operationID: UUID,
        data: Data,
        filename: String,
        contentType: String,
        kind: String,
        serviceCallID: UUID?,
        invoiceID: UUID? = nil,
        estimateID: UUID? = nil,
        maintenanceContractID: UUID? = nil,
        customerEquipmentID: UUID? = nil,
        equipmentName: String? = nil,
        customerName: String?,
        originatingOperation: WorkspaceProviderOperation? = nil
    ) async throws -> BackendDocumentUploadResponse {
        let operation = try retainingUploadOperation(originatingOperation)
        let recoveryRequest = SharedCompanyDocumentUploadRequest(operationID: operationID, data: data,
            filename: filename, contentType: contentType, kind: kind, serviceCallID: serviceCallID,
            invoiceID: invoiceID, estimateID: estimateID, maintenanceContractID: maintenanceContractID,
            customerEquipmentID: customerEquipmentID, customerName: customerName)
        // A versioned GET must confirm support before any POST. An old server's
        // 404 or an uncertain lookup never authorizes another write.
        let recoveryData = try await send(path: "/api/document-uploads/" + operationID.uuidString.lowercased(), method: "GET")
        try operation.check()
        let recovered = try await Task.detached(priority: .utility) {
            try verifiedDocumentUploadRecovery(recoveryData, request: recoveryRequest, equipmentName: equipmentName)
        }.value
        try operation.check()
        if let recovered { return recovered }
        let responseData = try await operation.prepareAndPerformExternalMutation(prepare: {
            try await Task.detached(priority: .utility) {
                let payload = DocumentUploadPayload(
                    operationID: operationID.uuidString.lowercased(),
                    filename: filename,
                    contentType: contentType,
                    kind: kind,
                    serviceCallID: serviceCallID?.uuidString,
                    invoiceID: invoiceID?.uuidString,
                    estimateID: estimateID?.uuidString,
                    maintenanceContractID: maintenanceContractID?.uuidString,
                    customerEquipmentID: customerEquipmentID?.uuidString,
                    equipmentName: normalizedUploadEquipmentName(equipmentName),
                    customerName: customerName,
                    dataBase64: data.base64EncodedString()
                )
                return try JSONEncoder().encode(payload)
            }.value
        }, perform: { body in
            try await send(path: "/api/documents", method: "POST", body: body)
        })
        let decoded = try await Task.detached(priority: .utility) {
            try JSONDecoder().decode(BackendDocumentUploadResponse.self, from: responseData)
        }.value
        try operation.check()
        return decoded
    }

    @discardableResult
    static func uploadPaymentCollection(_ payment: Payment) async throws -> BackendPaymentUploadResponse {
        guard let method = payment.backendCollectionMethod else {
            throw GunnAireBackendError.invalidPaymentMethod(payment.method)
        }
        let payload = PaymentCollectionPayload(
            paymentID: payment.id.uuidString,
            invoiceID: payment.invoice.id.uuidString,
            invoiceQuickBooksID: payment.invoice.quickBooksID,
            customerName: payment.invoice.customer.name,
            customerEmail: payment.invoice.customer.email,
            amount: payment.amount,
            method: method,
            cardLast4: payment.cardLast4,
            authorizationReference: payment.authorizationReference,
            processor: payment.processor,
            notes: payment.notes,
            collectedAt: ISO8601DateFormatter().string(from: payment.date)
        )
        let body = try JSONEncoder().encode(payload)
        let responseData = try await send(path: "/api/payments", method: "POST", body: body)
        return try JSONDecoder().decode(BackendPaymentUploadResponse.self, from: responseData)
    }

    /// Everything the upload needs from one attachment, read on the context
    /// that owns the model (see `sharedCompanyDocumentUploadRequest(for:)`),
    /// so the network call never touches a model object.
    nonisolated struct SharedCompanyDocumentUploadRequest: Sendable {
        let operationID: UUID
        let data: Data
        let filename: String
        let contentType: String
        let kind: String
        let serviceCallID: UUID?
        let invoiceID: UUID?
        let estimateID: UUID?
        let maintenanceContractID: UUID?
        let customerEquipmentID: UUID?
        let customerName: String?
    }

    /// Reads the model and its file synchronously; call it on the context
    /// that owns `attachment`.
    nonisolated static func sharedCompanyDocumentUploadRequest(for attachment: ServiceDocumentAttachment) throws -> SharedCompanyDocumentUploadRequest {
        SharedCompanyDocumentUploadRequest(
            operationID: try attachment.retainedCompanyUploadOperationID(),
            data: try Data(contentsOf: attachment.localFileURL),
            filename: attachment.displayName,
            contentType: attachment.contentType,
            kind: attachment.kindRaw,
            serviceCallID: attachment.serviceCallID,
            invoiceID: attachment.invoiceID,
            estimateID: attachment.estimateID,
            maintenanceContractID: attachment.maintenanceContractID,
            customerEquipmentID: attachment.customerEquipmentID,
            customerName: attachment.customer?.name
        )
    }

    @discardableResult
    static func retrySharedCompanyDocumentUpload(_ attachment: ServiceDocumentAttachment) async throws -> BackendDocumentUploadResponse {
        try await retrySharedCompanyDocumentUpload(request: sharedCompanyDocumentUploadRequest(for: attachment))
    }

    @discardableResult
    static func retrySharedCompanyDocumentUpload(request: SharedCompanyDocumentUploadRequest,
                                                 originatingOperation: WorkspaceProviderOperation? = nil) async throws -> BackendDocumentUploadResponse {
        let operation = try retainingUploadOperation(originatingOperation)
        return try await uploadDocument(
            operationID: request.operationID,
            data: request.data,
            filename: request.filename,
            contentType: request.contentType,
            kind: request.kind,
            serviceCallID: request.serviceCallID,
            invoiceID: request.invoiceID,
            estimateID: request.estimateID,
            maintenanceContractID: request.maintenanceContractID,
            customerEquipmentID: request.customerEquipmentID,
            customerName: request.customerName,
            originatingOperation: operation
        )
    }

    nonisolated struct DocumentUploadRecovery: Decodable, Sendable {
        let schema: String
        let operationID: String
        let document: Document?
        nonisolated struct Document: Decodable, Sendable {
            let id, filename, contentType, kind, fileSHA256: String
            let fileSizeBytes: Int
            let createdAt: String?
            let serviceCallID, invoiceID, estimateID, maintenanceContractID, customerEquipmentID: String?
            let customerName, equipmentName: String?
        }
    }

    /// Mirrors Python safe_filename, including Python str.strip's Unicode set.
    nonisolated static func canonicalDocumentFilename(_ raw: String) -> String {
        func whitespace(_ value: UInt32) -> Bool {
            (9...13).contains(value) || (28...32).contains(value) || [0x85, 0xa0, 0x1680, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000].contains(value) || (0x2000...0x200a).contains(value)
        }
        var values = Array(raw.unicodeScalars)
        while let first = values.first, whitespace(first.value) { values.removeFirst() }
        while let last = values.last, whitespace(last.value) { values.removeLast() }
        let cleaned = String(String.UnicodeScalarView(values.map { scalar in
            let value = scalar.value
            return (65...90).contains(value) || (97...122).contains(value) || (48...57).contains(value) || [46, 95, 32, 45].contains(value) ? scalar : UnicodeScalar(95)!
        }))
        return cleaned.isEmpty ? "upload.bin" : cleaned
    }
    nonisolated static func normalizedUploadEquipmentName(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    nonisolated static func verifiedDocumentUploadRecovery(_ raw: Data,
        request: SharedCompanyDocumentUploadRequest, equipmentName: String? = nil) throws -> BackendDocumentUploadResponse? {
        guard raw.count <= 16 * 1024 else { throw CompanyDocumentContentError.invalid }
        guard let envelope = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
              envelope.keys.contains("document") else { throw CompanyDocumentContentError.invalid }
        let recovery = try JSONDecoder().decode(DocumentUploadRecovery.self, from: raw)
        guard recovery.schema == "document-upload-recovery-v1",
              recovery.operationID == request.operationID.uuidString.lowercased() else { throw CompanyDocumentContentError.invalid }
        guard let document = recovery.document else { return nil }
        func sameID(_ actual: String?, _ expected: UUID?) -> Bool {
            if expected == nil { return actual == nil }
            return actual.flatMap(UUID.init(uuidString:)) == expected
        }
        guard UUID(uuidString: document.id) != nil,
              document.filename == canonicalDocumentFilename(request.filename), document.contentType == request.contentType,
              document.kind == canonicalDocumentFilename(request.kind.isEmpty ? "document" : request.kind).lowercased(), document.customerName == request.customerName,
              sameID(document.serviceCallID, request.serviceCallID), sameID(document.invoiceID, request.invoiceID),
              sameID(document.estimateID, request.estimateID), sameID(document.maintenanceContractID, request.maintenanceContractID),
              sameID(document.customerEquipmentID, request.customerEquipmentID),
              document.fileSizeBytes == request.data.count,
              document.fileSHA256 == QBODocumentFileInfo.hash(request.data),
              equipmentName == nil || document.equipmentName == normalizedUploadEquipmentName(equipmentName)
        else { throw CompanyDocumentContentError.changed }
        // Retry snapshots lack a decorative equipment label; stable equipment
        // identity and all available metadata/content must still match. No record
        // is rewritten when recovering the original committed result.
        return BackendDocumentUploadResponse(id: document.id, filename: document.filename,
            storedPath: nil, createdAt: document.createdAt)
    }

    /// Validate a background caller's original authority before capturing any replacement login.
    static func retainingUploadOperation(
        _ originatingOperation: WorkspaceProviderOperation?,
        capture: @MainActor () throws -> WorkspaceProviderOperation = { try WorkspaceProviderOperation.capture { true } }
    ) throws -> WorkspaceProviderOperation {
        let operation = try originatingOperation ?? capture()
        try operation.check()
        return operation
    }

    static func googleConnectionRequest(path: String, method: String, body: Data?) async throws -> Data {
        guard let identity = CompanyWorkspaceSession.current else { throw GoogleServerConnectionError.access }
        let request = try makeRequest(path: path, method: method, body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw GoogleServerConnectionError.access }
        let generation = CompanyWorkspaceAccessController.shared.generation
        let session = URLSession(configuration: .ephemeral, delegate: GoogleConnectionNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard CompanyWorkspaceSession.current == identity, CompanyWorkspaceAccessController.shared.generation == generation,
              CompanyWorkspaceAccessController.shared.authorizedContainer != nil else { throw GoogleServerConnectionError.access }
        guard let http = response as? HTTPURLResponse, data.count <= 32768 else { throw GoogleServerConnectionError.invalid }
        guard (200..<300).contains(http.statusCode) else {
            throw GunnAireBackendError.server(statusCode: http.statusCode, message: "Google connection request was not confirmed.")
        }
        return data
    }

    static func googleMailRequest(path: String, method: String, body: Data?, maximum: Int) async throws -> Data {
        guard path.hasPrefix("/api/google/mail/"), ["GET", "POST"].contains(method),
              (1...68 * 1024 * 1024).contains(maximum), (body?.count ?? 0) <= 48 * 1024 * 1024,
              let identity = CompanyWorkspaceSession.current else { throw GmailServerMailError.access }
        var request = try makeRequest(path: path, method: method, body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw GmailServerMailError.access }
        request.timeoutInterval = 100
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let controller = CompanyWorkspaceAccessController.shared
        let generation = controller.generation
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: maximum)
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw GmailServerMailError.access }
            return data
        } catch {
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw GmailServerMailError.access }
            if case GmailServerHTTPError.status(let code) = error {
                throw GunnAireBackendError.server(statusCode: code, message: "Mail request was not confirmed.")
            }
            if error is GmailServerHTTPError { throw GmailServerMailError.invalid }
            throw error
        }
    }

    static func billingPDFArchiveRequest(path: String, method: String, body: Data?) async throws -> Data {
        let base = "/api/google/drive/billing-pdf-intents"
        let posts: Set<String> = Set(["reserve", "content", "file", "confirm", "deliver"].map { base + "/" + $0 })
        let artifact = base + "/artifact"
        guard let endpoint = URLComponents(string: path), endpoint.scheme == nil,
              endpoint.host == nil, endpoint.fragment == nil,
              (method == "GET" && [base, base + "/identity", artifact].contains(endpoint.path) &&
                body == nil && endpoint.query != nil) ||
                (method == "POST" && (posts.contains(endpoint.path) || endpoint.path == artifact) &&
                 endpoint.query == nil && body != nil),
              (body?.count ?? 0) <= (endpoint.path == artifact ? 35_000_000 : 8_192),
              let identity = CompanyWorkspaceSession.current else {
            throw GunnAireBackendError.missingBusinessIdentity
        }
        var request = try makeRequest(path: path, method: method, body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "),
              CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else {
            throw GunnAireBackendError.missingBusinessIdentity
        }
        request.timeoutInterval = 100
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let controller = CompanyWorkspaceAccessController.shared
        let generation = controller.generation
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request,
                maximum: endpoint.path == artifact && method == "GET" ? 25 * 1024 * 1024 : 32_768)
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw GunnAireBackendError.missingBusinessIdentity }
            return data
        } catch {
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw GunnAireBackendError.missingBusinessIdentity }
            if case GmailServerHTTPError.status(let code) = error {
                throw GunnAireBackendError.server(statusCode: code,
                    message: "Billing PDF archive request was not confirmed.")
            }
            throw error
        }
    }

    static func quickBooksChangeHistoryRequest(path: String, method: String, body: Data?) async throws -> Data {
        guard let endpoint = URLComponents(string: path), endpoint.scheme == nil, endpoint.host == nil,
              endpoint.path == "/api/qbo/change-capture", endpoint.fragment == nil,
              (method == "GET" && body == nil) || (method == "POST" && endpoint.query == nil),
              (body?.count ?? 0) <= 4096,
              let identity = CompanyWorkspaceSession.current else { throw QuickBooksChangeHistoryError.access }
        var request = try makeRequest(path: path, method: method, body: body)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil
        else { throw QuickBooksChangeHistoryError.access }
        request.timeoutInterval = 100
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let controller = CompanyWorkspaceAccessController.shared
        let generation = controller.generation
        func check() throws {
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw QuickBooksChangeHistoryError.access }
        }
        try check()
        do {
            // Reuse the existing bounded, ephemeral, no-redirect transfer.
            // It stops at the byte boundary before allocating a large reply.
            // 4xx/5xx bodies are kept so staff can see the server's own
            // reason (provider_throttled, storage_unavailable, ...); 3xx and
            // other 2xx codes are still refused by the transfer as before.
            let (data, response) = try await GmailServerHTTPTransfer.data(
                for: request, maximum: QuickBooksChangeHistoryClient.maximumPageBytes,
                acceptedStatusCodes: QuickBooksChangeHistoryServerFailure.observedStatusCodes)
            try check()
            guard response.statusCode == 200 else {
                throw QuickBooksChangeHistoryServerFailure(status: response.statusCode, body: data)
            }
            return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let code) = error {
                throw GunnAireBackendError.server(statusCode: code, message: "Accounting history was not confirmed.")
            }
            if error is GmailServerHTTPError { throw QuickBooksChangeHistoryError.invalid }
            throw error
        }
    }

    static func fieldPaymentReviewRequest(path: String) async throws -> Data {
        guard let endpoint = URLComponents(string: path), endpoint.scheme == nil, endpoint.host == nil,
              ["/api/field-payment-review", "/api/field-payment-review/context"].contains(endpoint.path),
              endpoint.fragment == nil, path.utf8.count < 4096,
              let identity = CompanyWorkspaceSession.current else { throw FieldPaymentReviewError.access }
        var request = try makeRequest(path: path, method: "GET", body: nil)
        let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard bearer.hasPrefix("Bearer "), CompanyWorkspaceSession.digest(String(bearer.dropFirst(7))) == identity.tokenFingerprint,
              request.value(forHTTPHeaderField: "X-GunnAire-Google-ID-Token") == nil else { throw FieldPaymentReviewError.access }
        request.timeoutInterval = 75; request.cachePolicy = .reloadIgnoringLocalCacheData
        let controller = CompanyWorkspaceAccessController.shared, generation = controller.generation
        func check() throws {
            try Task.checkCancellation()
            guard CompanyWorkspaceSession.current == identity, controller.generation == generation,
                  controller.authorizedContainer != nil else { throw FieldPaymentReviewError.access }
        }
        try check()
        do {
            let (data, _) = try await GmailServerHTTPTransfer.data(for: request, maximum: FieldPaymentReviewClient.maximumBytes)
            try check()
            return data
        } catch {
            try check()
            if case GmailServerHTTPError.status(let status) = error {
                throw FieldPaymentReviewError.safe(GunnAireBackendError.server(statusCode: status, message: "Payment review unavailable."))
            }
            throw FieldPaymentReviewError.safe(error)
        }
    }

    private static func send(
        path: String,
        method: String,
        body: Data? = nil,
        headers: [String: String] = [:]
    ) async throws -> Data {
        let request = try makeRequest(path: path, method: method, body: body, headers: headers)
        return try await perform(request, endpointPath: path)
    }

    private static func sendUnauthenticated(path: String, method: String, body: Data?) async throws -> Data {
        let request = try baseRequest(path: path, method: method, body: body)
        return try await perform(request, endpointPath: path)
    }

    private static func sendWithBearerToken(
        path: String,
        method: String,
        token: String
    ) async throws -> Data {
        var request = try baseRequest(path: path, method: method, body: nil)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let deviceID = path.hasPrefix("/api/push-devices/") ? String(path.dropFirst("/api/push-devices/".count)) : ""
        let isCleanup = path == "/api/auth/logout" || (method == "DELETE" && UUID(uuidString: deviceID) != nil)
        return try await perform(request, endpointPath: path, allowsSessionCleanup: isCleanup)
    }

    private static func perform(_ request: URLRequest, endpointPath: String, allowsSessionCleanup: Bool = false) async throws -> Data {
        // Use the service-relative endpoint, not the URL path: deployments may
        // host the API below a prefix without changing the identity boundary.
        let requiresWorkspace = CompanyWorkspaceRequestPolicy.needsWorkspaceProof(path: endpointPath) && !allowsSessionCleanup && !GunnAireCloudKit.usesTestDatabase
        let workspaceGeneration = CompanyWorkspaceAccessController.shared.generation
        let workspaceSession = requiresWorkspace ? CompanyWorkspaceSession.current : nil
        if requiresWorkspace, CompanyWorkspaceAccessController.shared.authorizedContainer == nil {
            throw GunnAireBackendError.missingBusinessIdentity
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if requiresWorkspace {
            guard CompanyWorkspaceAccessController.shared.generation == workspaceGeneration,
                  CompanyWorkspaceSession.current == workspaceSession,
                  CompanyWorkspaceAccessController.shared.authorizedContainer != nil else {
                throw GunnAireBackendError.missingBusinessIdentity
            }
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GunnAireBackendError.invalidResponse
        }
        Task { @MainActor in ServerClockSync.shared.record(from: httpResponse) }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let statusCode = httpResponse.statusCode
            let message = await Task.detached(priority: .utility) {
                (try? JSONDecoder().decode(ServerErrorResponse.self, from: data).error)
                    ?? String(data: data, encoding: .utf8)
                    ?? HTTPURLResponse.localizedString(forStatusCode: statusCode)
            }.value
            throw GunnAireBackendError.server(statusCode: httpResponse.statusCode, message: message)
        }
        return data
    }

    private static func makeRequest(
        path: String,
        method: String,
        body: Data?,
        headers: [String: String] = [:]
    ) throws -> URLRequest {
        if CompanyWorkspaceRequestPolicy.needsWorkspaceProof(path: path),
           !GunnAireCloudKit.usesTestDatabase,
           CompanyWorkspaceAccessController.shared.authorizedContainer == nil {
            throw GunnAireBackendError.missingBusinessIdentity
        }
        var request = try baseRequest(path: path, method: method, body: body)
        if Config.Backend.usesBusinessIdentity {
            guard let header = BusinessLoginSelection.authorizationHeader(
                selected: BusinessLoginSelection.selected,
                appleSessionToken: AppleAuthManager.shared.sessionToken,
                googleSessionToken: GoogleAuthManager.shared.applicationSessionToken,
                googleIdentityToken: GoogleAuthManager.shared.idToken
            ) else {
                throw GunnAireBackendError.missingBusinessIdentity
            }
            request.setValue(header.value, forHTTPHeaderField: header.name)
        } else {
            request.setValue("Bearer \(Config.Backend.apiToken)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private static func baseRequest(path: String, method: String, body: Data?) throws -> URLRequest {
        guard Config.Backend.isConfigured else {
            throw GunnAireBackendError.notConfigured
        }
        let baseURL = Config.Backend.normalizedBaseURL
        guard let url = URL(string: "\(baseURL)\(path)") else {
            throw GunnAireBackendError.invalidURL(path)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
