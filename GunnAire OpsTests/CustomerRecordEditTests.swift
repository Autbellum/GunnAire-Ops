import Foundation
import SwiftData
import Testing
@testable import GunnAire_Ops

@MainActor
struct CustomerRecordEditTests {
    private struct SaveFailure: Error {}

    private func context() throws -> ModelContext {
        let schema = GunnAireModelSchema.schema
        return ModelContext(try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ]))
    }

    private func remote(_ address: QuickBooksAddress?, name: String = "Fixture Customer") -> QuickBooksCustomer {
        .init(Id: "C1", DisplayName: name, PrimaryPhone: nil, PrimaryEmailAddr: nil, BillAddr: address)
    }

    // MARK: - QuickBooks addresses

    @Test func quickBooksAddressKeepsEveryPart() throws {
        let decoded = try JSONDecoder().decode(QuickBooksAddress.self, from: Data(
            #"{"Id":"9","Line1":"12 Main St","Line2":"Suite 4","City":"Raleigh","CountrySubDivisionCode":"NC","PostalCode":"27601","Country":"USA"}"#.utf8))
        #expect(decoded.singleLine == "12 Main St, Suite 4, Raleigh, NC 27601")
        #expect(QuickBooksAddress(Line1: "12 Main St").singleLine == "12 Main St")
        #expect(QuickBooksAddress(Line1: nil, City: "Raleigh").singleLine == "Raleigh")
        #expect(QuickBooksAddress(Line1: "  ").singleLine == nil)
        #expect(QuickBooksAddress(Line1: "1 King St", City: "Toronto", Country: "Canada").singleLine
            == "1 King St, Toronto, Canada")
    }

    @Test func anAddressAlreadyWrittenInFullIsNotRepeated() {
        let full = "12 Main St, Raleigh, NC 27601"
        #expect(QuickBooksAddress(Line1: full, City: "Raleigh", CountrySubDivisionCode: "NC",
                                  PostalCode: "27601").singleLine == full)
        // A street that only mentions the city still needs its city.
        #expect(QuickBooksAddress(Line1: "9 Raleigh Rd", City: "Raleigh").singleLine == "9 Raleigh Rd, Raleigh")
    }

    @Test func addressAgreementAcceptsMoreDetailButNotAnotherPlace() {
        let structured = QuickBooksAddress(Line1: "12 Main St", City: "Raleigh", CountrySubDivisionCode: "NC", PostalCode: "27601")
        #expect(structured.agrees(with: "12 main st,  Raleigh, NC 27601"))
        #expect(structured.agrees(with: "12 Main St"))
        #expect(!structured.agrees(with: "12 Main St, Durham, NC 27701"))
        #expect(!structured.agrees(with: nil))
        #expect(QuickBooksAddress(Line1: "12 Main St").agrees(with: "12 Main St, Raleigh, NC 27601"))
        #expect(!QuickBooksAddress(Line1: "12 Main St").agrees(with: "12 Main Street"))
    }

    @Test func importSavesTheWholeCustomerAddress() throws {
        let context = try context()
        let address = QuickBooksAddress(Line1: "12 Main St", City: "Raleigh", CountrySubDivisionCode: "NC", PostalCode: "27601")
        try QuickBooksLocalSync.importSnapshot(customers: [remote(address)], items: [], estimates: [], invoices: [],
                                               payments: [], vendors: [], into: context)
        #expect(try context.fetch(FetchDescriptor<Customer>()).map(\.address) == ["12 Main St, Raleigh, NC 27601"])
    }

    @Test func aStreetOnlyImportIsCompletedButAnEditIsKept() {
        let address = QuickBooksAddress(Line1: "12 Main St", City: "Raleigh", CountrySubDivisionCode: "NC", PostalCode: "27601")
        let agreement = QuickBooksCustomerAgreement()
        let earlier = Customer(quickBooksID: "C1", name: "Fixture Customer", address: "12 Main St")
        #expect(agreement.select([remote(address)], local: [earlier]).importable.count == 1)
        let edited = Customer(quickBooksID: "C1", name: "Fixture Customer", address: "40 Oak Ave")
        #expect(agreement.select([remote(address)], local: [edited]).keptLocalCount == 1)
    }

    @Test func aLinkedCustomerWithItsFullAddressIsStillRecognized() throws {
        let local = Customer(name: "Fixture Customer", address: "12 Main St, Raleigh, NC 27601")
        let draft = QuickBooksCustomerCreateOperation.draft(for: local)
        // The company server confirms a customer with the street line alone.
        #expect(try QuickBooksCustomerCreateOperation.matchingRemoteCustomer(
            for: draft, in: [remote(.init(Line1: "12 Main St"))])?.Id == "C1")
        #expect(throws: QuickBooksCustomerCreateOperationError.self) {
            _ = try QuickBooksCustomerCreateOperation.matchingRemoteCustomer(
                for: draft, in: [remote(.init(Line1: "40 Oak Ave"))])
        }
    }

    // MARK: - Edit Customer

    @Test func onlyAPrimaryLocationLeftAtThePreviousAddressIsOffered() {
        let customer = Customer(name: "Fixture Customer", address: "12 Main St, Raleigh, NC 27601")
        let location = CustomerServiceLocation(customer: customer, name: "Home", address: "12 Main St, Raleigh, NC 27601", isPrimary: true)
        var edit = CustomerRecordEdit(customer)
        #expect(edit.outdatedPrimaryLocation(for: customer, in: [location]) == nil)
        edit.address = "40 Oak Ave, Durham, NC 27701"
        #expect(edit.outdatedPrimaryLocation(for: customer, in: [location]) === location)
        location.address = "12 Main St"
        #expect(edit.outdatedPrimaryLocation(for: customer, in: [location]) === location)
        location.address = "900 Rental Property Rd"
        #expect(edit.outdatedPrimaryLocation(for: customer, in: [location]) == nil)
        location.address = "12 Main St"
        edit.address = nil
        #expect(edit.outdatedPrimaryLocation(for: customer, in: [location]) == nil)
    }

    @Test func savingWritesTheCustomerAndOnlyAChosenLocation() throws {
        let context = try context()
        let customer = Customer(name: "Before", address: "12 Main St")
        let location = CustomerServiceLocation(customer: customer, name: "Home", address: "12 Main St", isPrimary: true)
        context.insert(customer); context.insert(location)
        try context.save()

        var edit = CustomerRecordEdit(customer)
        edit.name = "After"; edit.address = "40 Oak Ave"; edit.phone = "555-0199"
        try edit.save(to: customer, updating: nil, context: context)
        #expect(!context.hasChanges)
        #expect(location.address == "12 Main St")

        try edit.save(to: customer, updating: location, context: context)
        let reader = ModelContext(context.container)
        let saved = try #require(try reader.fetch(FetchDescriptor<Customer>()).first)
        #expect(saved.name == "After" && saved.address == "40 Oak Ave" && saved.phone == "555-0199")
        #expect(try reader.fetch(FetchDescriptor<CustomerServiceLocation>()).map(\.address) == ["40 Oak Ave"])
    }

    @Test func aFailedSaveIsReportedAndRestoresEverything() throws {
        let context = try context()
        let customer = Customer(name: "Before", phone: "555-0100", address: "12 Main St")
        let location = CustomerServiceLocation(customer: customer, name: "Home", address: "12 Main St", isPrimary: true)
        context.insert(customer); context.insert(location)
        try context.save()

        var edit = CustomerRecordEdit(customer)
        edit.name = "After"; edit.address = "40 Oak Ave"; edit.phone = nil; edit.allowsMarketing = true
        #expect(throws: SaveFailure.self) {
            try edit.save(to: customer, updating: location, context: context) { _ in throw SaveFailure() }
        }
        #expect(customer.name == "Before" && customer.phone == "555-0100" && customer.address == "12 Main St")
        #expect(!customer.allowsMarketing && customer.communicationConsentUpdatedAt == nil)
        #expect(location.address == "12 Main St")
    }
}
