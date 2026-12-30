import CryptoKit
import Foundation
import SwiftData
import SwiftUI

/// The contact details the app and QuickBooks both hold for one customer.
struct QuickBooksCustomerDetails: Codable, Equatable {
    var name: String
    var phone: String?
    var email: String?
    var address: String?

    init(name: String, phone: String?, email: String?, address: String?) {
        self.name = Self.line(name) ?? ""
        self.phone = Self.line(phone)
        self.email = Self.line(email)
        // QuickBooks receives one line, so a line break becomes a comma.
        self.address = Self.line(address?.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",").union(.whitespaces)) }
            .filter { !$0.isEmpty }.joined(separator: ", "))
    }

    init(_ customer: Customer) {
        self.init(name: customer.name, phone: customer.phone, email: customer.email, address: customer.address)
    }

    init(_ remote: QuickBooksCustomer) {
        self.init(name: remote.DisplayName, phone: remote.PrimaryPhone?.FreeFormNumber,
                  email: remote.PrimaryEmailAddr?.Address, address: remote.BillAddr?.singleLine)
    }

    var digest: String {
        // Length-prefixed so no two field combinations share one encoding.
        let encoded = [name, email, phone, address].map { value in
            value.map { "\($0.utf8.count):\($0)" } ?? "-"
        }.joined(separator: "|")
        return SHA256.hash(data: Data(encoded.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The company server changes details but never removes one.
    func removesDetail(from other: Self) -> Bool {
        name.isEmpty || (phone == nil && other.phone != nil) || (email == nil && other.email != nil) ||
            (address == nil && other.address != nil)
    }

    private static func line(_ value: String?) -> String? {
        let text = (value ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}

/// One linked customer whose details differ between the app and QuickBooks.
struct QuickBooksCustomerDifference: Identifiable, Equatable {
    let localID: UUID
    let remoteID: String
    let app: QuickBooksCustomerDetails
    let quickBooks: QuickBooksCustomerDetails
    let quickBooksChangedAt: Date?

    var id: String { remoteID }
    var canUpdateQuickBooks: Bool { !app.removesDetail(from: quickBooks) }
}

struct QuickBooksCustomerUpdateRequest: Encodable {
    let companyID: UUID
    let realmID: String
    let environment: String
    let localCustomerID: UUID
    let providerID: String
    let expected: QuickBooksCustomerDetails
    let desired: QuickBooksCustomerDetails
    let connectionRevision: String?
}

struct QuickBooksCustomerUpdateResponse: Decodable {
    let customer: QuickBooksCustomer
    let updated: Bool
}

enum QuickBooksCustomerUpdateError: LocalizedError, Equatable {
    case changed, rejected, accessRequired, unavailable, removal, unconfirmed, localChanged

    /// Trying the same edit again cannot help until something changes.
    var waitsForReview: Bool { self != .unavailable && self != .unconfirmed }

    var errorDescription: String? {
        switch self {
        case .changed: "This customer also changed in QuickBooks, or its QuickBooks link needs review. Nothing was replaced."
        case .rejected: "The company server did not accept this customer update. Check the name, phone, email and address. If they are correct, the server needs its latest update."
        case .accessRequired: "An administrator must reconnect QuickBooks before customer changes can be sent."
        case .unavailable: "QuickBooks could not be reached. The app's details are saved and will be sent again."
        case .removal: "Remove a phone, email or address in QuickBooks, then sync."
        case .unconfirmed: "QuickBooks did not confirm the new details. The next sync checks again."
        case .localChanged: "This customer changed in the app while you were reviewing. Sync again to see the latest details."
        }
    }
}

@MainActor
enum QuickBooksCustomerUpdate {
    typealias Transport = (QuickBooksCustomerUpdateRequest) async throws -> QuickBooksCustomerUpdateResponse

    /// Writes the app's details only if QuickBooks still has the ones shown.
    static func send(_ difference: QuickBooksCustomerDifference,
                     workflow: QuickBooksDataAPI.CapturedWorkspaceWorkflow,
                     transport: Transport = GunnAireBackendService.updateCustomer) async throws {
        guard difference.canUpdateQuickBooks else { throw QuickBooksCustomerUpdateError.removal }
        try workflow.check()
        guard let companyID = workflow.companyID, let realmID = workflow.realmID, !realmID.isEmpty else {
            throw QuickBooksCustomerUpdateError.accessRequired
        }
        let response = try await transport(.init(companyID: companyID, realmID: realmID,
            environment: workflow.environment, localCustomerID: difference.localID, providerID: difference.remoteID,
            expected: difference.quickBooks, desired: difference.app,
            connectionRevision: workflow.sharedBillingConnectionRevision))
        try workflow.check()
        guard response.customer.Id == difference.remoteID,
              QuickBooksCustomerDetails(response.customer) == difference.app else {
            throw QuickBooksCustomerUpdateError.unconfirmed
        }
    }

    /// Replaces the app's details, only if they are still the ones shown.
    static func keepQuickBooks(_ difference: QuickBooksCustomerDifference, context: ModelContext,
                               save: (ModelContext) throws -> Void = { try $0.save() }) throws {
        let matches = try context.fetch(FetchDescriptor<Customer>()).filter { $0.id == difference.localID }
        guard matches.count == 1, let customer = matches.first,
              QuickBooksBillingIdentity.identifier(customer.quickBooksID) == difference.remoteID,
              QuickBooksCustomerDetails(customer) == difference.app else {
            throw QuickBooksCustomerUpdateError.localChanged
        }
        let previous = (customer.name, customer.phone, customer.email, customer.address)
        let chosen = difference.quickBooks
        (customer.name, customer.phone, customer.email, customer.address) =
            (chosen.name, chosen.phone, chosen.email, chosen.address)
        do {
            try save(context)
        } catch {
            (customer.name, customer.phone, customer.email, customer.address) = previous
            throw error
        }
    }
}

/// When contact details were last edited on this device. It only helps the
/// person choosing between two versions; nothing is decided from it.
enum CustomerDetailEditTimes {
    private static let key = "GunnAireCustomerDetailEditTimes"

    static func record(_ id: UUID, at date: Date = Date()) {
        var times = UserDefaults.standard.dictionary(forKey: key) as? [String: Date] ?? [:]
        times[id.uuidString] = date
        UserDefaults.standard.set(times, forKey: key)
    }

    static func date(for id: UUID) -> Date? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Date])?[id.uuidString]
    }
}

/// Shows both versions of each customer changed on both sides and waits for a
/// choice. Nothing here is written until a person picks one.
struct QuickBooksCustomerDifferencesView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var automaticSync = QuickBooksAutomaticSync.shared
    @State private var busyID: String?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                if let message {
                    Section { Text(message).accessibilityIdentifier("CustomerDifferenceMessage") }
                }
                if automaticSync.customerDifferences.isEmpty {
                    ContentUnavailableView("No customers to review", systemImage: "checkmark.circle")
                }
                ForEach(automaticSync.customerDifferences) { difference in
                    section(for: difference)
                }
            }
            .navigationTitle("Customer Differences")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func section(for difference: QuickBooksCustomerDifference) -> some View {
        let editedAt = CustomerDetailEditTimes.date(for: difference.localID)
        let changedAt = difference.quickBooksChangedAt
        let appIsLater: Bool? = if let editedAt, let changedAt { editedAt > changedAt } else { nil }
        return Section(difference.app.name) {
            version("In the App", difference.app, date: editedAt, isLatest: appIsLater == true)
            Button("Keep App's Details and Update QuickBooks") { choose(difference, keepsApp: true) }
                .disabled(busyID != nil || !difference.canUpdateQuickBooks)
            if !difference.canUpdateQuickBooks {
                Text(QuickBooksCustomerUpdateError.removal.localizedDescription)
                    .font(.caption).foregroundStyle(.secondary)
            }
            version("In QuickBooks", difference.quickBooks, date: changedAt, isLatest: appIsLater == false)
            Button("Keep QuickBooks' Details") { choose(difference, keepsApp: false) }
                .disabled(busyID != nil)
            if busyID == difference.id { ProgressView() }
        }
    }

    private func version(_ title: String, _ details: QuickBooksCustomerDetails, date: Date?,
                         isLatest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline)
                if isLatest { Text("Changed last").font(.caption).foregroundStyle(.secondary) }
            }
            Text(details.name)
            Text(details.phone ?? "No phone")
            Text(details.email ?? "No email")
            Text(details.address ?? "No address")
            Text(date.map { "Changed \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Change time not known")
                .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func choose(_ difference: QuickBooksCustomerDifference, keepsApp: Bool) {
        guard busyID == nil else { return }
        busyID = difference.id
        Task { @MainActor in
            defer { busyID = nil }
            do {
                try await automaticSync.resolve(difference, keepsApp: keepsApp)
                message = keepsApp ? "QuickBooks now has the app's details for \(difference.app.name)."
                    : "The app now has QuickBooks' details for \(difference.quickBooks.name)."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
