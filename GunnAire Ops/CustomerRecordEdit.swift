import Foundation
import SwiftData
import SwiftUI

/// The contact details and preferences typed on Edit Customer.
struct CustomerRecordEdit {
    var name: String
    var address: String?
    var email: String?
    var phone: String?
    var allowsTransactionalEmail: Bool
    var allowsServiceText: Bool
    var allowsMarketing: Bool
    var preferredContactMethod: CustomerContactMethod

    /// The primary service location that held the customer's previous address
    /// and would now be left behind. A location that already differed is a
    /// separate property and is never offered.
    func outdatedPrimaryLocation(for customer: Customer,
                                 in locations: [CustomerServiceLocation]) -> CustomerServiceLocation? {
        let previous = Self.comparable(customer.address), updated = Self.comparable(address)
        guard !previous.isEmpty, !updated.isEmpty, previous != updated,
              let location = CustomerServiceLocationPolicy.preferredLocation(for: customer.id, in: locations),
              location.isPrimary else { return nil }
        let current = Self.comparable(location.address)
        // Earlier QuickBooks imports kept only the street, so it may be all
        // that the location has.
        guard !current.isEmpty, current != updated,
              current == previous || previous.hasPrefix(current + ",") else { return nil }
        return location
    }

    /// Saves everything together. If the save fails, the customer and the
    /// location return to their previous values and the error is thrown.
    @MainActor
    func save(to customer: Customer, updating location: CustomerServiceLocation?, context: ModelContext,
              now: Date = Date(), save: (ModelContext) throws -> Void = { try $0.save() }) throws {
        let previous = Self(customer)
        let previousDetails = QuickBooksCustomerDetails(customer)
        let previousConsentDate = customer.communicationConsentUpdatedAt
        let previousLocation = location.map { ($0.address, $0.updatedAt) }
        apply(to: customer)
        customer.communicationConsentUpdatedAt = now
        if let location, let address {
            location.address = address
            location.updatedAt = now
        }
        do {
            try save(context)
        } catch {
            previous.apply(to: customer)
            customer.communicationConsentUpdatedAt = previousConsentDate
            if let location, let previousLocation {
                (location.address, location.updatedAt) = previousLocation
            }
            throw error
        }
        if QuickBooksCustomerDetails(customer) != previousDetails {
            CustomerDetailEditTimes.record(customer.id, at: now)
            QuickBooksAutomaticSync.shared.requestSync()
        }
    }

    private func apply(to customer: Customer) {
        customer.name = name
        customer.address = address
        customer.email = email
        customer.phone = phone
        customer.allowsTransactionalEmail = allowsTransactionalEmail
        customer.allowsServiceText = allowsServiceText
        customer.allowsMarketing = allowsMarketing
        customer.preferredContactMethod = preferredContactMethod
    }

    private static func comparable(_ value: String?) -> String {
        (value ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}

extension CustomerRecordEdit {
    init(_ customer: Customer) {
        self.init(name: customer.name, address: customer.address, email: customer.email, phone: customer.phone,
                  allowsTransactionalEmail: customer.allowsTransactionalEmail,
                  allowsServiceText: customer.allowsServiceText, allowsMarketing: customer.allowsMarketing,
                  preferredContactMethod: customer.preferredContactMethod)
    }
}

/// Asks before a new billing address also moves where work is performed, and
/// keeps the editor open with an explanation when a save fails.
struct CustomerRecordSaveAlerts: ViewModifier {
    @Binding var locationInQuestion: CustomerServiceLocation?
    @Binding var failure: String?
    let onChoice: (CustomerServiceLocation?) -> Void

    func body(content: Content) -> some View {
        content
            .alert("Update the service location too?", isPresented: Binding(
                get: { locationInQuestion != nil },
                set: { if !$0 { locationInQuestion = nil } }
            ), presenting: locationInQuestion) { location in
                Button("Update Both") { onChoice(location) }
                Button("Billing Address Only") { onChoice(nil) }
                Button("Cancel", role: .cancel) {}
            } message: { location in
                Text("\(location.displayName) still has the previous address, and new jobs use it. Jobs already on the schedule keep the address they have.")
            }
            .alert("Customer Not Saved", isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }
}
