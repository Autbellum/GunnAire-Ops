import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit

nonisolated enum CustomerDataMaintenance {
    nonisolated static let unassignedCalendarCustomerName = "Unassigned Calendar Event"
    nonisolated static let unassignedCalendarCustomerMarker = "local-calendar-unassigned"

    struct DeletionSummary: Sendable {
        var customers = 0
        var serviceCalls = 0
        var estimates = 0
        var invoices = 0
        var payments = 0
        var contracts = 0
        var timeEntries = 0
        var documentAttachments = 0
        var equipmentProfiles = 0
        var serviceLocations = 0
        var customerCommunications = 0
        var operationalAlerts = 0
        var businessTasks = 0
        var businessTaskEvents = 0
    }

    nonisolated private static let genericCalendarCustomerNames: Set<String> = [
        "service",
        "service call",
        "install",
        "installation",
        "maintenance",
        "maintenance call",
        "repair",
        "estimate",
        "quote",
        "job",
        "appointment",
        "meeting",
        "reminder",
        "holiday",
        "site visit",
        "tune up",
        "no heat",
        "no cool",
        "ac call",
        "hvac service"
    ]

    /// Pure checks over one customer's fields. Nonisolated so the startup
    /// maintenance actor can decide off the main thread whether a cleanup
    /// pass is needed at all.
    nonisolated static func isGenericCalendarCustomer(_ customer: Customer) -> Bool {
        let name = customer.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasQuickBooksLink = customer.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return genericCalendarCustomerNames.contains(name) && !hasQuickBooksLink
    }

    /// A job's customer relationship can still be nil while CloudKit delivers
    /// it. A missing customer is not the system calendar placeholder.
    nonisolated static func isSystemCalendarCustomer(_ customer: Customer?) -> Bool {
        guard let customer else { return false }
        return isSystemCalendarCustomer(customer)
    }

    nonisolated static func isSystemCalendarCustomer(_ customer: Customer) -> Bool {
        customer.quickBooksID == unassignedCalendarCustomerMarker ||
            customer.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(unassignedCalendarCustomerName) == .orderedSame
    }

    static func stageCalendarNamedCustomers(modelContext: ModelContext) throws -> CustomerCalendarCleanupPlan {
        let customers = try modelContext.fetch(FetchDescriptor<Customer>())
        let genericCustomers = customers.filter { isGenericCalendarCustomer($0) && !isSystemCalendarCustomer($0) }
        guard !genericCustomers.isEmpty else { return .init(candidates: [], summary: .init()) }
        let candidates = genericCustomers.map(CustomerCalendarCleanupPlan.Candidate.init)

        let serviceCalls = try modelContext.fetch(FetchDescriptor<ServiceCall>())
        let estimates = try modelContext.fetch(FetchDescriptor<Estimate>())
        let invoices = try modelContext.fetch(FetchDescriptor<Invoice>())
        let payments = try modelContext.fetch(FetchDescriptor<Payment>())
        let contracts = try modelContext.fetch(FetchDescriptor<RecurringMaintenanceContract>())
        let timeEntries = try modelContext.fetch(FetchDescriptor<TimeEntry>())
        let documentAttachments = try modelContext.fetch(FetchDescriptor<ServiceDocumentAttachment>())
        let equipmentProfiles = try modelContext.fetch(FetchDescriptor<CustomerEquipment>())
        let serviceLocations = try modelContext.fetch(FetchDescriptor<CustomerServiceLocation>())
        let customerCommunications = try modelContext.fetch(FetchDescriptor<CustomerCommunication>())
        let operationalAlerts = try modelContext.fetch(FetchDescriptor<CustomerOperationalAlert>())
        let businessTasks = try modelContext.fetch(FetchDescriptor<BusinessTask>())
        let businessTaskEvents = try modelContext.fetch(FetchDescriptor<BusinessTaskEvent>())

        var summary = DeletionSummary()
        for customer in genericCustomers {
            summary.merge(deleteCustomer(
                customer,
                modelContext: modelContext,
                serviceCalls: serviceCalls,
                estimates: estimates,
                invoices: invoices,
                payments: payments,
                contracts: contracts,
                timeEntries: timeEntries,
                documentAttachments: documentAttachments,
                equipmentProfiles: equipmentProfiles,
                serviceLocations: serviceLocations,
                customerCommunications: customerCommunications,
                operationalAlerts: operationalAlerts,
                businessTasks: businessTasks,
                businessTaskEvents: businessTaskEvents
            ))
        }
        return .init(candidates: candidates, summary: summary)
    }

    static func deleteCustomer(
        _ customer: Customer,
        modelContext: ModelContext,
        serviceCalls: [ServiceCall],
        estimates: [Estimate],
        invoices: [Invoice],
        payments: [Payment],
        contracts: [RecurringMaintenanceContract],
        timeEntries: [TimeEntry],
        documentAttachments: [ServiceDocumentAttachment],
        equipmentProfiles: [CustomerEquipment],
        serviceLocations: [CustomerServiceLocation],
        customerCommunications: [CustomerCommunication],
        operationalAlerts: [CustomerOperationalAlert],
        businessTasks: [BusinessTask] = [],
        businessTaskEvents: [BusinessTaskEvent] = []
    ) -> DeletionSummary {
        var summary = DeletionSummary()
        let customerID = customer.id
        let customerCalls = serviceCalls.filter { $0.customer.id == customerID }
        let customerCallIDs = Set(customerCalls.map(\.id))
        let customerInvoices = invoices.filter { $0.customer.id == customerID }
        let customerInvoiceIDs = Set(customerInvoices.map(\.id))

        for entry in timeEntries {
            guard let serviceCallID = entry.serviceCall?.id,
                  customerCallIDs.contains(serviceCallID) else { continue }
            modelContext.delete(entry)
            summary.timeEntries += 1
        }
        for payment in payments where customerInvoiceIDs.contains(payment.invoice.id) {
            modelContext.delete(payment)
            summary.payments += 1
        }
        for invoice in customerInvoices {
            modelContext.delete(invoice)
            summary.invoices += 1
        }
        for estimate in estimates where estimate.customer.id == customerID {
            modelContext.delete(estimate)
            summary.estimates += 1
        }
        for call in customerCalls {
            modelContext.delete(call)
            summary.serviceCalls += 1
        }
        for contract in contracts where contract.customer.id == customerID {
            modelContext.delete(contract)
            summary.contracts += 1
        }
        for attachment in documentAttachments where attachment.customer?.id == customerID {
            modelContext.delete(attachment)
            summary.documentAttachments += 1
        }
        for equipment in equipmentProfiles where equipment.customer?.id == customerID {
            modelContext.delete(equipment)
            summary.equipmentProfiles += 1
        }
        for location in serviceLocations where location.customer?.id == customerID {
            modelContext.delete(location)
            summary.serviceLocations += 1
        }
        for communication in customerCommunications where communication.customer.id == customerID {
            modelContext.delete(communication)
            summary.customerCommunications += 1
        }
        for alert in operationalAlerts where alert.customerID == customerID {
            modelContext.delete(alert)
            summary.operationalAlerts += 1
        }
        let customerTasks = businessTasks.filter { $0.customerID == customerID }
        let customerTaskIDs = Set(customerTasks.map(\.id))
        for event in businessTaskEvents where customerTaskIDs.contains(event.taskID) {
            modelContext.delete(event)
            summary.businessTaskEvents += 1
        }
        for task in customerTasks {
            modelContext.delete(task)
            summary.businessTasks += 1
        }
        modelContext.delete(customer)
        summary.customers += 1
        return summary
    }
}

private extension CustomerDataMaintenance.DeletionSummary {
    nonisolated mutating func merge(_ other: CustomerDataMaintenance.DeletionSummary) {
        customers += other.customers
        serviceCalls += other.serviceCalls
        estimates += other.estimates
        invoices += other.invoices
        payments += other.payments
        contracts += other.contracts
        timeEntries += other.timeEntries
        documentAttachments += other.documentAttachments
        equipmentProfiles += other.equipmentProfiles
        serviceLocations += other.serviceLocations
        customerCommunications += other.customerCommunications
        operationalAlerts += other.operationalAlerts
        businessTasks += other.businessTasks
        businessTaskEvents += other.businessTaskEvents
    }

    var deletedAnything: Bool {
        customers + serviceCalls + estimates + invoices + payments + contracts + timeEntries + documentAttachments + equipmentProfiles + serviceLocations + customerCommunications + operationalAlerts > 0
    }

    var customerScreenMessage: String {
        deletedAnything
            ? "Cleaned \(customers) calendar-created customer\(customers == 1 ? "" : "s"), \(serviceCalls) related local job\(serviceCalls == 1 ? "" : "s"), \(serviceLocations) service location\(serviceLocations == 1 ? "" : "s"), \(equipmentProfiles) equipment profile\(equipmentProfiles == 1 ? "" : "s"), and \(documentAttachments) attachment\(documentAttachments == 1 ? "" : "s")."
            : "No calendar-created generic customers found."
    }
}

struct CustomersView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.gunnaireReduceMotion) private var reduceMotion
    @Query(sort: \Customer.name, order: .forward) private var customers: [Customer]
    @Query(sort: \ServiceCall.scheduledDate, order: .reverse) private var serviceCalls: [ServiceCall]
    @Query(sort: \Invoice.createdAt, order: .reverse) private var invoices: [Invoice]
    @Query(sort: \Estimate.createdAt, order: .reverse) private var estimates: [Estimate]
    @Query(sort: \Payment.date, order: .reverse) private var payments: [Payment]
    @Query(sort: \RecurringMaintenanceContract.nextDate, order: .forward) private var recurringContracts: [RecurringMaintenanceContract]
    @Query(sort: \AppUser.email, order: .forward) private var users: [AppUser]
    @Query(sort: \ServiceDocumentAttachment.createdAt, order: .reverse) private var documentAttachments: [ServiceDocumentAttachment]
    @Query(sort: \CustomerEquipment.name, order: .forward) private var equipmentProfiles: [CustomerEquipment]
    @Query(sort: \CustomerServiceLocation.name, order: .forward) private var serviceLocations: [CustomerServiceLocation]

    @State private var newCustomerName = ""
    @State private var newCustomerEmail = ""
    @State private var newCustomerPhone = ""
    @State private var newCustomerAddress = ""
    @State private var selectedCustomer: Customer?
    @State private var customerSearchText = ""
    @State private var customerSyncMessage: String?
    @State private var isSyncingCustomers = false
    @State private var isCleaningCalendarCustomers = false

    private var currentEmail: String? {
        AppIdentity.currentEmail
    }

    private var filteredCustomers: [Customer] {
        let search = customerSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleCustomers = customers.filter { !CustomerDataMaintenance.isSystemCalendarCustomer($0) }
        guard !search.isEmpty else { return visibleCustomers }
        return visibleCustomers.filter { customer in
            CustomerIntelligence.matchesOperationalSearch(
                customer: customer,
                query: search,
                serviceCalls: serviceCalls,
                equipmentProfiles: equipmentProfiles,
                contracts: recurringContracts
            ) || CustomerServiceLocationPolicy.locations(for: customer.id, in: serviceLocations)
                .contains { location in
                    location.displayName.localizedCaseInsensitiveContains(search) ||
                        location.address.localizedCaseInsensitiveContains(search)
                }
        }
    }

    private var canViewFinancials: Bool {
        AppAccess.canViewBillingFinancialDetails(
            email: currentEmail,
            users: users
        )
    }

    private var canManageCustomerRecords: Bool {
        AppAccess.canManageCustomerRecords(email: currentEmail, users: users)
    }

    private var canDeleteCustomerRecords: Bool {
        AppAccess.canDeleteCustomerRecords(email: currentEmail, users: users)
    }

    private var canSyncCustomerRecords: Bool {
        AppAccess.canSyncCustomerRecordsWithAccounting(email: currentEmail, users: users)
    }

    private var canOpenSchedule: Bool {
        AppAccess.canAccessSidebarItem(.scheduleAndJobs, email: currentEmail, users: users)
    }

    private var customerSnapshotsByID: [UUID: CustomerIntelligenceSnapshot] {
        Dictionary(
            uniqueKeysWithValues: CustomerIntelligence.snapshots(
                customers: customers,
                serviceCalls: serviceCalls,
                invoices: invoices,
                estimates: estimates,
                payments: payments,
                contracts: recurringContracts
            )
            .map { ($0.customer.id, $0) }
        )
    }

    var body: some View {
        // Computed once per body: every customer row reads it, and the
        // property rebuilds every snapshot from all records on each read.
        let customerSnapshotsByID = self.customerSnapshotsByID
        NavigationStack {
            Form {
                if canManageCustomerRecords {
                Section("Add Customer") {
                    TextField("Customer Name", text: $newCustomerName)
                    TextField("Billing / Default Address", text: $newCustomerAddress, axis: .vertical)
                        .lineLimit(2...3)
                    TextField("Email", text: $newCustomerEmail)
                        .keyboardType(.emailAddress)
                    TextField("Phone", text: $newCustomerPhone)
                        .keyboardType(.phonePad)

                    Button("Save Customer") {
                        guard canManageCustomerRecords else {
                            customerSyncMessage = "This account can review customers but cannot create them."
                            return
                        }
                        let customer = Customer(
                            name: newCustomerName.trimmingCharacters(in: .whitespacesAndNewlines),
                            phone: newCustomerPhone.nilIfBlank,
                            email: newCustomerEmail.nilIfBlank,
                            address: newCustomerAddress.nilIfBlank
                        )
                        modelContext.insert(customer)
                        var location: CustomerServiceLocation?
                        if let address = customer.address {
                            location = CustomerServiceLocation(
                                customer: customer,
                                name: "Primary Service Location",
                                address: address,
                                isPrimary: true
                            )
                            if let location { modelContext.insert(location) }
                        }
                        do {
                            try modelContext.save()
                        } catch {
                            if let location { modelContext.delete(location) }
                            modelContext.delete(customer)
                            customerSyncMessage = "Could not save the customer: \(error.localizedDescription)"
                            return
                        }
                        AutomaticOutboundSync.shared.recoverPending(context: modelContext, force: true)
                        newCustomerName = ""
                        newCustomerEmail = ""
                        newCustomerPhone = ""
                        newCustomerAddress = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.brandGold)
                    .foregroundStyle(Color.primaryBlack)
                    .disabled(newCustomerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                }

                Section("Customer Directory") {
                    TextField("Search customers", text: $customerSearchText)
                        .textInputAutocapitalization(.never)

                    if let customerSyncMessage {
                        Text(customerSyncMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if filteredCustomers.isEmpty {
                        Text("No customers saved yet.")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(filteredCustomers) { customer in
                            let snapshot = customerSnapshotsByID[customer.id]
                            HStack(alignment: .top, spacing: 12) {
                                customerProfileThumbnail(for: customer, size: 54)

                                VStack(alignment: .leading, spacing: 8) {
                                        HStack {
                                            Text(customer.name)
                                                .font(.headline)
                                            Spacer()
                                            if canViewFinancials, let snapshot {
                                                Label("\(snapshot.healthScore)", systemImage: accountHealthIcon(for: snapshot))
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundColor(accountHealthTint(for: snapshot))
                                            }
                                            if canViewFinancials, let quickBooksID = customer.quickBooksID, !quickBooksID.isEmpty {
                                                Label("QuickBooks", systemImage: "link")
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                        if let address = customer.address, !address.isEmpty {
                                            Text("Billing: \(address)")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        let locationCount = CustomerServiceLocationPolicy.locations(for: customer.id, in: serviceLocations).count
                                        if locationCount > 0 {
                                            Text("\(locationCount) active service location\(locationCount == 1 ? "" : "s")")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        if let email = customer.email, !email.isEmpty {
                                            Text(email)
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        if let phone = customer.phone, !phone.isEmpty {
                                            Text(phone)
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        Text(canViewFinancials
                                             ? "\(serviceCallCount(for: customer)) jobs • \(invoiceCount(for: customer)) invoices • \(activeContractCount(for: customer)) agreements"
                                             : "\(serviceCallCount(for: customer)) jobs • \(activeContractCount(for: customer)) agreements")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                        if canViewFinancials, let snapshot {
                                            Text(accountPulseLine(for: snapshot))
                                                .font(.caption2.weight(.semibold))
                                                .foregroundColor(accountHealthTint(for: snapshot))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.78)
                                        }
                                        if let nextContract = nextActiveContract(for: customer) {
                                            Text("Next maintenance: \(nextContract.nextDate.formatted(date: .abbreviated, time: .omitted))")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }

                                        HStack {
                                            Button("Open Record") {
                                                selectedCustomer = customer
                                            }
                                            .buttonStyle(.bordered)
                                            .accessibilityIdentifier("OpenCustomerRecord-\(customer.id.uuidString)")

                                            if canOpenSchedule,
                                               let nextCall = nextActiveServiceCall(for: customer) {
                                                Button("Open Job") {
                                                    GunnAireAppIntentRouter.storeScheduleCallRoute(nextCall.id)
                                                }
                                                .buttonStyle(.bordered)
                                            }

                                            if canViewFinancials, let openInvoice = nextOpenInvoice(for: customer) {
                                                Button("Collect Payment") {
                                                    GunnAireAppIntentRouter.storeFieldPaymentCollectionRoute(openInvoice.id)
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .tint(.green)
                                            }
                                        }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("Customers")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if canDeleteCustomerRecords {
                        Button {
                            cleanupCalendarCreatedCustomers()
                        } label: {
                            Label(isCleaningCalendarCustomers ? "Cleaning Calendar Imports" : "Clean Calendar Imports", systemImage: "wand.and.stars")
                        }
                        .disabled(isCleaningCalendarCustomers)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    if canSyncCustomerRecords {
                        Button {
                            syncCustomersToQuickBooks()
                        } label: {
                            Label(isSyncingCustomers ? "Syncing" : "Sync", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(isSyncingCustomers || !QuickBooksDataAPI.shared.isAuthenticated)
                    }
                }
            }
            .onAppear(perform: applyPendingIntentCustomerIfNeeded)
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("GunnAireRouteDidChange"))) { _ in
                applyPendingIntentCustomerIfNeeded()
            }
            .navigationDestination(
                isPresented: Binding(
                    get: { selectedCustomer != nil },
                    set: { isPresented in
                        if !isPresented {
                            selectedCustomer = nil
                        }
                    }
                )
            ) {
                if let selectedCustomer {
                    CustomerEditorView(customer: selectedCustomer)
                }
            }
        }
    }

    private func applyPendingIntentCustomerIfNeeded() {
        guard AppAccess.canAccessSidebarItem(.customers, email: currentEmail, users: users),
              let pendingID = GunnAireAppIntentRouter.consumePendingCustomerID(),
              let customer = customers.first(where: { $0.id == pendingID }) else {
            return
        }
        withAnimation(GunnAireAccessibilityMotionPolicy.easeInOut(duration: 0.2, reduceMotion: reduceMotion)) {
            selectedCustomer = customer
        }
    }

    private func serviceCallCount(for customer: Customer) -> Int {
        serviceCalls.filter { $0.customer.id == customer.id }.count
    }

    private func invoiceCount(for customer: Customer) -> Int {
        invoices.filter { $0.customer.id == customer.id }.count
    }

    private func activeContractCount(for customer: Customer) -> Int {
        recurringContracts.filter { $0.customer.id == customer.id && $0.active }.count
    }

    private func nextActiveContract(for customer: Customer) -> RecurringMaintenanceContract? {
        recurringContracts
            .filter { $0.customer.id == customer.id && $0.active }
            .sorted(by: { $0.nextDate < $1.nextDate })
            .first
    }

    private func nextActiveServiceCall(for customer: Customer) -> ServiceCall? {
        serviceCalls
            .filter { $0.customer.id == customer.id && $0.status != .completed && $0.status != .cancelled }
            .sorted(by: { $0.scheduledDate < $1.scheduledDate })
            .first
    }

    private func nextOpenInvoice(for customer: Customer) -> Invoice? {
        invoices
            .filter { $0.customer.id == customer.id }
            .compactMap { invoice -> (invoice: Invoice, balance: Double)? in
                let balance = CustomerIntelligence.outstandingBalance(for: invoice, payments: payments)
                guard balance > 0 else { return nil }
                return (invoice, balance)
            }
            .sorted { $0.balance > $1.balance }
            .first?
            .invoice
    }

    private func accountPulseLine(for snapshot: CustomerIntelligenceSnapshot) -> String {
        var parts: [String] = ["\(snapshot.healthLabel) account"]
        if snapshot.billingReviewMessage != nil { parts.append("billing needs review") }
        if snapshot.openBalance > 0 {
            parts.append("\(snapshot.openBalance.formatted(.currency(code: "USD"))) open")
        }
        if snapshot.readyToBillCount > 0 {
            parts.append("\(snapshot.readyToBillCount) ready to bill")
        }
        if snapshot.openEstimateCount > 0 {
            parts.append("\(snapshot.openEstimateCount) estimates")
        }
        if snapshot.syncAttentionCount > 0 {
            parts.append("\(snapshot.syncAttentionCount) sync")
        }
        return parts.joined(separator: " • ")
    }

    private func accountHealthTint(for snapshot: CustomerIntelligenceSnapshot) -> Color {
        switch snapshot.healthScore {
        case 85...100:
            return .green
        case 70..<85:
            return Color.brandGold
        case 50..<70:
            return .orange
        default:
            return .red
        }
    }

    private func accountHealthIcon(for snapshot: CustomerIntelligenceSnapshot) -> String {
        if snapshot.overdueInvoiceCount > 0 {
            return "creditcard.trianglebadge.exclamationmark"
        }
        if snapshot.syncAttentionCount > 0 {
            return "arrow.triangle.2.circlepath.circle"
        }
        if snapshot.readyToBillCount > 0 {
            return "doc.badge.plus"
        }
        if snapshot.followUpCount > 0 {
            return "arrow.uturn.forward.circle"
        }
        return snapshot.healthScore >= 70 ? "checkmark.seal" : "exclamationmark.triangle"
    }

    @ViewBuilder
    private func customerProfileThumbnail(for customer: Customer, size: CGFloat) -> some View {
        if let attachment = ServiceDocumentAttachment.primaryCustomerPhoto(for: customer, in: documentAttachments),
           let image = UIImage(contentsOfFile: attachment.localFilePath) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Customer photo")
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.brandGold.opacity(0.16))
                Text(customer.name.prefix(1).uppercased())
                    .font(.headline.weight(.semibold))
                    .foregroundColor(Color.brandGold)
            }
            .frame(width: size, height: size)
            .accessibilityLabel("Customer initials")
        }
    }

    private func cleanupCalendarCreatedCustomers() {
        guard !isCleaningCalendarCustomers else { return }
        guard canDeleteCustomerRecords else {
            customerSyncMessage = "Only an administrator can remove imported customer records."
            return
        }
        isCleaningCalendarCustomers = true
        customerSyncMessage = "Cleaning calendar imports..."
        let container = modelContext.container
        let generation = CompanyWorkspaceAccessController.shared.generation
        Task { @MainActor in
            guard !Task.isCancelled,
                  CompanyWorkspaceAccessController.shared.generation == generation,
                  canDeleteCustomerRecords else {
                isCleaningCalendarCustomers = false
                customerSyncMessage = "Calendar cleanup stopped because administrator access changed."
                return
            }
            defer { isCleaningCalendarCustomers = false }
            do {
                let summary = try await ContentStartupColdMaintenance(modelContainer: container)
                    .cleanupCalendarNamedCustomers {
                        guard canDeleteCustomerRecords else { throw CustomerCalendarCleanupError.accessChanged }
                        return try CompanyWorkspaceAccessController.shared.customerCleanupPermit(
                            generation: generation, container: container)
                    }
                guard CompanyWorkspaceAccessController.shared.generation == generation else { return }
                customerSyncMessage = summary.customerScreenMessage
            } catch {
                customerSyncMessage = error.localizedDescription
            }
        }
    }

    private func syncCustomersToQuickBooks() {
        guard canSyncCustomerRecords else {
            customerSyncMessage = "Only an administrator can sync customers to QuickBooks."
            return
        }
        guard QuickBooksDataAPI.shared.isAuthenticated else {
            customerSyncMessage = "Connect QuickBooks before syncing customers."
            return
        }
        let pendingCustomers = customers.filter {
            $0.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        }
        guard !pendingCustomers.isEmpty else {
            customerSyncMessage = "All app customers already have QuickBooks links."
            return
        }

        isSyncingCustomers = true
        customerSyncMessage = "Reconciling \(pendingCustomers.count) customer\(pendingCustomers.count == 1 ? "" : "s") with QuickBooks..."
        QuickBooksDataAPI.shared.fetchCustomers { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let remoteCustomers):
                    syncCustomerBatch(
                        pendingCustomers,
                        remoteCustomers: remoteCustomers,
                        linked: 0,
                        failed: 0
                    )
                case .failure(let error):
                    isSyncingCustomers = false
                    customerSyncMessage = "Customer sync stopped before creating anything because QuickBooks reconciliation failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func syncCustomerBatch(
        _ pendingCustomers: [Customer],
        remoteCustomers: [QuickBooksCustomer],
        linked: Int,
        failed: Int
    ) {
        guard canSyncCustomerRecords else {
            isSyncingCustomers = false
            customerSyncMessage = "Customer sync stopped because this account no longer has integration access."
            return
        }
        guard let customer = pendingCustomers.first else {
            isSyncingCustomers = false
            do {
                try modelContext.save()
                customerSyncMessage = "Customer sync complete: \(linked) linked, \(failed) need attention."
            } catch {
                customerSyncMessage = "QuickBooks customer sync completed, but the local link confirmations could not be saved: \(error.localizedDescription)"
            }
            return
        }

        QuickBooksDataAPI.shared.recoverOrCreateCustomer(
            QuickBooksCustomerCreateOperation.draft(for: customer),
            remoteCustomers: remoteCustomers
        ) { result in
            DispatchQueue.main.async {
                var nextRemoteCustomers = remoteCustomers
                var linkedCount = linked
                var failedCount = failed
                switch result {
                case .success(let quickBooksCustomer):
                    customer.quickBooksID = quickBooksCustomer.Id
                    if !nextRemoteCustomers.contains(where: { $0.Id == quickBooksCustomer.Id }) {
                        nextRemoteCustomers.append(quickBooksCustomer)
                    }
                    linkedCount += 1
                case .failure:
                    failedCount += 1
                }
                syncCustomerBatch(
                    Array(pendingCustomers.dropFirst()),
                    remoteCustomers: nextRemoteCustomers,
                    linked: linkedCount,
                    failed: failedCount
                )
            }
        }
    }
}

enum TechnicianCalendarAccessState: String {
    case writable
    case readOnly
    case notShared
    case noCalendar

    var label: String {
        switch self {
        case .writable:
            return "Writable"
        case .readOnly:
            return "Read-only"
        case .notShared:
            return "Not shared"
        case .noCalendar:
            return "No calendar"
        }
    }

    var systemImage: String {
        switch self {
        case .writable:
            return "checkmark.circle.fill"
        case .readOnly:
            return "lock.circle"
        case .notShared:
            return "exclamationmark.triangle.fill"
        case .noCalendar:
            return "calendar.badge.exclamationmark"
        }
    }

    var tint: Color {
        switch self {
        case .writable:
            return .green
        case .readOnly:
            return .orange
        case .notShared:
            return .red
        case .noCalendar:
            return .secondary
        }
    }
}

struct TechnicianCalendarAccessAssessment {
    let state: TechnicianCalendarAccessState
    let calendarLabel: String
    let detail: String

    static func evaluate(calendarID: String?, availableCalendars: [GoogleCalendar]) -> TechnicianCalendarAccessAssessment {
        let normalizedCalendarID = AppAccess.normalizedEmail(calendarID)
        guard !normalizedCalendarID.isEmpty else {
            return TechnicianCalendarAccessAssessment(
                state: .noCalendar,
                calendarLabel: "Unassigned",
                detail: "Assign a writable Google calendar before scheduling."
            )
        }

        if normalizedCalendarID == "primary" {
            guard let primary = availableCalendars.first(where: { $0.primary == true || $0.id == "primary" }) else {
                return TechnicianCalendarAccessAssessment(
                    state: .noCalendar,
                    calendarLabel: "Primary Calendar",
                    detail: "Primary Calendar write access has not been verified for the connected Google account."
                )
            }
            return TechnicianCalendarAccessAssessment(
                state: primary.isWritable ? .writable : .readOnly,
                calendarLabel: "Primary Calendar",
                detail: primary.isWritable
                    ? "Jobs can be exported to the signed-in user's primary calendar."
                    : "The connected Google account cannot write events on its primary calendar."
            )
        }

        if let calendar = availableCalendars.first(where: { $0.matchesTechnicianEmail(normalizedCalendarID) || $0.normalizedID == normalizedCalendarID }) {
            return TechnicianCalendarAccessAssessment(
                state: calendar.isWritable ? .writable : .readOnly,
                calendarLabel: calendar.displayLabel,
                detail: calendar.isWritable ? "Jobs can be created and updated on this calendar." : "The connected Google account can view this calendar but cannot write events."
            )
        }

        return TechnicianCalendarAccessAssessment(
            state: .notShared,
            calendarLabel: normalizedCalendarID,
            detail: "Share this calendar with write access or assign a writable calendar below."
        )
    }
}

private enum GoogleDriveArchivePreparationError: Error, LocalizedError {
    case contentUnavailable
    case unresolvedCustomer

    var errorDescription: String? {
        switch self {
        case .contentUnavailable:
            "The file is not on this device or in shared company storage. Restore the company copy, then retry."
        case .unresolvedCustomer:
            "CloudKit is still resolving this file's customer link. Wait for sync to finish, then retry."
        }
    }
}

@MainActor
enum TechnicianCalendarInvitationRecovery {
    static func save(
        email: String?,
        for technician: Technician,
        calls: [ServiceCall],
        context: ModelContext
    ) throws -> Int {
        let previousEmail = technician.contactInfo
        let normalized = AppAccess.normalizedEmail(email).nilIfBlank
        let changed = AppAccess.normalizedEmail(previousEmail) != AppAccess.normalizedEmail(normalized)
        let affected = changed ? calls.filter {
            $0.googleEventManagedByApp &&
                ($0.status == .scheduled || $0.status == .inProgress) &&
                ($0.assignedTechnician?.id == technician.id || $0.additionalTechnicianIDs.contains(technician.id))
        } : []
        let previousProofs = affected.map { ($0, $0.googleEventConfirmedAt, $0.googleCalendarPendingAt) }
        technician.contactInfo = normalized
        for call in affected { GoogleCalendarScheduleSync.markCalendarCallLocallyEdited(call) }
        do { try context.save() }
        catch {
            technician.contactInfo = previousEmail
            for (call, confirmedAt, pendingAt) in previousProofs {
                call.googleEventConfirmedAt = confirmedAt
                call.googleCalendarPendingAt = pendingAt
            }
            throw error
        }
        return affected.count
    }
}

enum GoogleDriveArchiveQueue {
    static func pending(from attachments: [ServiceDocumentAttachment]) -> [ServiceDocumentAttachment] {
        attachments.filter {
            ($0.customer != nil || $0.fleetVehicleID != nil) && $0.needsGoogleDriveArchive
        }
    }
}

struct SyncIntegrationsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Query(sort: \Customer.name, order: .forward) private var customers: [Customer]
    @Query(sort: \Technician.name, order: .forward) private var technicians: [Technician]
    @Query(sort: \ServiceCall.scheduledDate, order: .forward) private var serviceCalls: [ServiceCall]
    @Query(sort: \Invoice.createdAt, order: .reverse) private var invoices: [Invoice]
    @Query(sort: \Estimate.createdAt, order: .reverse) private var estimates: [Estimate]
    @Query(sort: \Payment.date, order: .reverse) private var payments: [Payment]
    @Query(sort: \ServiceDocumentAttachment.createdAt, order: .reverse) private var documentAttachments: [ServiceDocumentAttachment]
    @Query(sort: \CustomerEquipment.name, order: .forward) private var equipmentProfiles: [CustomerEquipment]
    @Query(sort: \AppUser.email, order: .forward) private var users: [AppUser]
    @Query(sort: \RecurringMaintenanceContract.nextDate, order: .forward) private var recurringContracts: [RecurringMaintenanceContract]
    @Query(sort: \TimeEntry.clockIn, order: .reverse) private var timeEntries: [TimeEntry]
    @Query(sort: \Item.name, order: .forward) private var items: [Item]
    @Query(sort: \Vendor.name, order: .forward) private var vendors: [Vendor]
    @Query(sort: \CustomerCommunication.createdAt, order: .reverse) private var customerCommunications: [CustomerCommunication]
    @ObservedObject private var googleAuth = GoogleAuthManager.shared

    @State private var availableCalendars: [GoogleCalendar] = []
    @State private var loadingCalendars = false
    @State private var calendarStatusMessage: String?
    @State private var newTechnicianName = ""
    @State private var newTechnicianCalendarEmail = ""
    @State private var selectedTechnician: Technician?
    @State private var technicianMessage: String?
    @State private var googleDriveArchiveMessage: String?
    @State private var googleDriveArchiveTask: Task<Void, Never>?
    @State private var showingGoogleDriveQueue = false
    @State private var showingRecentGoogleDriveFiles = false

    private let calendar = Calendar.current

    private var quickBooksConnected: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTestForceQuickBooksConnected") {
            return true
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTestForceQuickBooksDisconnected") {
            return false
        }
        #endif
        return QuickBooksDataAPI.shared.isAuthenticated
    }

    private var canViewFinancials: Bool {
        AppAccess.isAdmin(
            email: AppIdentity.currentEmail,
            users: users
        )
    }

    private var canManageGoogleDriveArchive: Bool {
        AppAccess.canArchiveBusinessDocumentsToGoogleDrive(
            email: AppIdentity.currentEmail,
            users: users
        )
    }

    private var googleDriveAuthorizationState: GoogleDriveAuthorizationState {
        googleAuth.googleDriveAuthorizationState
    }

    private var googleDriveQueue: [ServiceDocumentAttachment] {
        GoogleDriveArchiveQueue.pending(from: documentAttachments)
            .sorted { lhs, rhs in
                if lhs.googleDriveSyncState == .needsAttention && rhs.googleDriveSyncState != .needsAttention {
                    return true
                }
                if rhs.googleDriveSyncState == .needsAttention && lhs.googleDriveSyncState != .needsAttention {
                    return false
                }
                return lhs.createdAt > rhs.createdAt
            }
    }

    private var recentGoogleDriveFiles: [ServiceDocumentAttachment] {
        documentAttachments
            .filter { $0.googleDriveSyncState == .archived && !$0.needsGoogleDriveArchive }
            .sorted {
                ($0.googleDriveLastSyncedAt ?? $0.createdAt) >
                    ($1.googleDriveLastSyncedAt ?? $1.createdAt)
            }
    }

    private var googleDriveNeedsAttentionCount: Int {
        googleDriveQueue.filter { $0.googleDriveSyncState == .needsAttention }.count
    }

    private var suiteSnapshot: BusinessSuiteSnapshot {
        BusinessSuiteIntelligence.snapshot(
            customers: customers,
            serviceCalls: serviceCalls,
            technicians: technicians,
            contracts: recurringContracts,
            estimates: estimates,
            invoices: invoices,
            payments: payments,
            attachments: documentAttachments,
            communications: customerCommunications,
            timeEntries: timeEntries,
            items: items,
            vendors: vendors,
            googleConnected: googleAuth.isAuthenticated,
            quickBooksConnected: quickBooksConnected,
            onsitePaymentsReady: UserDefaults.standard.bool(forKey: "enableOnsitePayments") &&
                UserDefaults.standard.bool(forKey: "onsitePaymentProcessorReady"),
            now: Date(),
            calendar: calendar
        )
    }

    private var attentionWorkstreams: [BusinessSuiteWorkstream] {
        suiteSnapshot.workstreams.filter { $0.severity != .stable }
    }

    private var syncAttentionSummary: BusinessSuiteSyncAttentionSummary {
        BusinessSuiteIntelligence.syncAttentionSummary(
            serviceCalls: serviceCalls,
            estimates: estimates,
            invoices: invoices,
            payments: payments,
            contracts: recurringContracts,
            attachments: documentAttachments,
            communications: customerCommunications,
            timeEntries: timeEntries,
            items: items,
            googleConnected: googleAuth.isAuthenticated,
            quickBooksConnected: quickBooksConnected,
            now: Date(),
            calendar: calendar
        )
    }

    private var availableCalendarIDs: Set<String> {
        Set(availableCalendars.map(\.id) + ["primary"])
    }

    private var writableCalendarIDs: Set<String> {
        Set(availableCalendars.filter(\.isWritable).map(\.normalizedID) + ["primary"])
    }

    private var writableCalendars: [GoogleCalendar] {
        availableCalendars
            .filter(\.isWritable)
            .sorted { $0.displayLabel.localizedCaseInsensitiveCompare($1.displayLabel) == .orderedAscending }
    }

    private var readOnlyCalendars: [GoogleCalendar] {
        availableCalendars
            .filter { !$0.isWritable }
            .sorted { $0.displayLabel.localizedCaseInsensitiveCompare($1.displayLabel) == .orderedAscending }
    }

    private var calendarControlSummary: String {
        guard googleAuth.isAuthenticated else { return "Google is disconnected." }
        if loadingCalendars { return "Checking Google Calendar permissions..." }
        if availableCalendars.isEmpty { return "Refresh to load writable and read-only calendars." }
        return "\(writableCalendarIDs.count) writable, \(readOnlyCalendars.count) read-only"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Sync Status") {
                    statusRow("Google", value: googleAuth.isAuthenticated ? "Connected" : "Disconnected")
                    if canViewFinancials {
                        statusRow("QuickBooks", value: quickBooksConnected ? "Connected" : "Disconnected")
                    }
                }

                AppPerformanceDiagnosticsSection()

                if canViewFinancials {
                    Section("Suite Readiness") {
                    HStack(alignment: .center, spacing: 14) {
                        ZStack {
                            Circle()
                                .stroke(suiteTint(for: suiteSnapshot.healthScore).opacity(0.24), lineWidth: 7)
                            Circle()
                                .trim(from: 0, to: CGFloat(suiteSnapshot.healthScore) / 100)
                                .stroke(suiteTint(for: suiteSnapshot.healthScore), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Text("\(suiteSnapshot.healthScore)")
                                .font(.headline.weight(.bold))
                        }
                        .frame(width: 62, height: 62)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(suiteSnapshot.healthLabel)
                                .font(.headline)
                                .foregroundColor(suiteTint(for: suiteSnapshot.healthScore))
                            Text(suiteSnapshot.healthDetail)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }

                        Spacer()

                        Button {
                            GunnAireAppIntentRouter.store(.commandCenter)
                        } label: {
                            Label("Command Center", systemImage: "rectangle.3.group")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    HStack {
                        suiteMetric("\(suiteSnapshot.openWorkCount)", label: "open work")
                        suiteMetric(suiteSnapshot.openReceivablesTotal.formatted(.currency(code: "USD")), label: "receivables")
                        suiteMetric("\(suiteSnapshot.syncAttentionCount)", label: "items to review")
                    }

                    if syncAttentionSummary.total > 0 {
                        DisclosureGroup {
                            syncRecoveryRows
                        } label: {
                            Label(
                                "Review \(syncAttentionSummary.total) sync item\(syncAttentionSummary.total == 1 ? "" : "s")",
                                systemImage: "arrow.triangle.2.circlepath.circle"
                            )
                            .font(.subheadline.weight(.semibold))
                            .accessibilityIdentifier("SyncRecoveryDisclosure")
                        }
                    }

                    if attentionWorkstreams.isEmpty {
                        Text("Connected workstreams show no sync exceptions.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(attentionWorkstreams.prefix(4)) { workstream in
                            Button {
                                perform(workstream.destination)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: workstream.systemImage)
                                        .foregroundColor(suiteSeverityTint(workstream.severity))
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(workstream.title)
                                            .font(.subheadline.weight(.semibold))
                                        Text(workstream.detail)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text("\(workstream.score)")
                                        .font(.caption.weight(.bold))
                                        .foregroundColor(suiteSeverityTint(workstream.severity))
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let action = suiteSnapshot.actions.first {
                        Button {
                            perform(action.destination)
                        } label: {
                            Label(action.title, systemImage: action.systemImage)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(suiteSeverityTint(action.severity))
                    }
                    }
                }

                if canManageGoogleDriveArchive {
                    Section {
                        HStack(alignment: .top, spacing: 12) {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(googleDriveAuthorizationState.title)
                                        .font(.subheadline.weight(.semibold))
                                    Text(googleDriveAuthorizationState.detail)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            } icon: {
                                Image(systemName: googleDriveAuthorizationState == .ready
                                    ? "externaldrive.badge.checkmark"
                                    : "externaldrive.badge.exclamationmark")
                                    .foregroundColor(googleDriveAuthorizationState == .ready ? .green : .orange)
                            }
                            Spacer()
                        }

                        HStack(spacing: 10) {
                            suiteMetric("\(googleDriveQueue.count)", label: "waiting")
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("GoogleDriveWaitingCount")
                            suiteMetric("\(googleDriveNeedsAttentionCount)", label: "need attention")
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("GoogleDriveAttentionCount")
                            suiteMetric("\(recentGoogleDriveFiles.count)", label: "archived")
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("GoogleDriveArchivedCount")
                        }

                        if googleDriveQueue.isEmpty {
                            Label("All known local business documents are archived.", systemImage: "checkmark.circle")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            HStack(spacing: 10) {
                                Button {
                                    startGoogleDriveArchive(googleDriveQueue)
                                } label: {
                                    Label(
                                        googleDriveArchiveTask == nil ? "Archive Pending Files" : "Archiving...",
                                        systemImage: "arrow.up.doc"
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.brandGold)
                                .foregroundStyle(Color.primaryBlack)
                                .disabled(googleDriveAuthorizationState != .ready || googleDriveArchiveTask != nil)
                                .accessibilityIdentifier("ArchivePendingGoogleDriveFiles")

                                if googleDriveArchiveTask != nil {
                                    Button("Stop After Current File", role: .cancel) {
                                        googleDriveArchiveTask?.cancel()
                                        googleDriveArchiveMessage = "Google Drive archive stopped. Reserved file identifiers are retained for duplicate-safe retry."
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }

                            DisclosureGroup(
                                "Pending & recovery (\(googleDriveQueue.count))",
                                isExpanded: $showingGoogleDriveQueue
                            ) {
                                ForEach(googleDriveQueue.prefix(12)) { attachment in
                                    googleDriveArchiveRow(attachment)
                                }
                                if googleDriveQueue.count > 12 {
                                    Text("\(googleDriveQueue.count - 12) additional files will be included by Archive Pending Files.")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            .accessibilityIdentifier("GoogleDriveArchiveQueue")
                        }

                        if !recentGoogleDriveFiles.isEmpty {
                            DisclosureGroup(
                                "Recently archived",
                                isExpanded: $showingRecentGoogleDriveFiles
                            ) {
                                ForEach(recentGoogleDriveFiles.prefix(8)) { attachment in
                                    googleDriveArchiveRow(attachment)
                                }
                            }
                        }

                        if let googleDriveArchiveMessage {
                            Text(googleDriveArchiveMessage)
                                .font(.caption)
                                .foregroundColor(
                                    googleDriveArchiveMessage.localizedCaseInsensitiveContains("failed") ||
                                        googleDriveArchiveMessage.localizedCaseInsensitiveContains("attention")
                                        ? .orange
                                        : .secondary
                                )
                        }

                        Text("The archive stores app-created copies in the connected business Drive. CloudKit continues to sync document links and recovery state across approved devices; unrelated Drive files remain outside GunnAire access.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } header: {
                        Text("Google Drive Archive")
                            .accessibilityIdentifier("GoogleDriveArchiveSection")
                    }
                }

                Section("Google Calendar Control") {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Calendar Access")
                                .font(.subheadline.weight(.semibold))
                            Text(calendarControlSummary)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(loadingCalendars ? "Loading..." : "Refresh") {
                            refreshCalendarAccess()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!googleAuth.isAuthenticated || loadingCalendars)
                    }

                    if !googleAuth.isAuthenticated {
                        Text("Connect Google in Settings before checking calendar access.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else if let calendarStatusMessage {
                        Text(calendarStatusMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if !technicians.isEmpty {
                        ForEach(technicians) { technician in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Label {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(technician.name)
                                                .font(.subheadline.weight(.semibold))
                                            Text("\(assignedJobCount(for: technician)) assigned jobs")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                    } icon: {
                                        Image(systemName: calendarAccessAssessment(for: technician).state.systemImage)
                                            .foregroundColor(calendarAccessAssessment(for: technician).state.tint)
                                    }
                                    Spacer()
                                    Button("Edit") {
                                        selectedTechnician = technician
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .accessibilityIdentifier("EditTechnician-\(technician.id.uuidString)")
                                }

                                LabeledContent("Status") {
                                    Text(calendarAccessAssessment(for: technician).state.label)
                                        .foregroundColor(calendarAccessAssessment(for: technician).state.tint)
                                }

                                Text(calendarAccessAssessment(for: technician).detail)
                                    .font(.caption)
                                    .foregroundColor(.secondary)

                                Picker("Assigned Calendar", selection: calendarSelectionBinding(for: technician)) {
                                    Text("Unassigned").tag("")
                                    Text("Primary Calendar").tag("primary")
                                    ForEach(writableCalendars) { calendar in
                                        Text(calendar.displayLabel).tag(calendar.normalizedID)
                                    }
                                }
                                .disabled(!googleAuth.isAuthenticated || loadingCalendars)
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    if !readOnlyCalendars.isEmpty {
                        DisclosureGroup("Read-only calendars") {
                            ForEach(readOnlyCalendars) { calendar in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(calendar.displayLabel)
                                    Text("Ask the calendar owner to grant make changes access before assigning jobs here.")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("Technician Directory") {
                    TextField("Technician name", text: $newTechnicianName)
                    TextField("Calendar ID or email", text: $newTechnicianCalendarEmail)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)

                    Button {
                        addTechnician()
                    } label: {
                        Label("Add Technician", systemImage: "person.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.brandGold)
                    .foregroundStyle(Color.primaryBlack)

                    if let technicianMessage {
                        Text(technicianMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if technicians.isEmpty {
                        Text("No technicians added yet.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(technicians) { technician in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(technician.name)
                                    Text(technician.contactInfo ?? "No calendar email")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button("Delete", role: .destructive) {
                                    modelContext.delete(technician)
                                }
                                .disabled(assignedJobCount(for: technician) > 0)
                            }
                        }
                        Text("Technicians with assigned jobs must be reassigned before they can be deleted.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                Section("Operational Notes") {
                    Text("Google account and calendar access are managed from Settings.")
                    Text("Mail now uses the connected Google account with Gmail API access.")
                    Text("Technician events can be created from Schedule by assigning a technician whose calendar email is accessible to the connected Google account.")
                    if canViewFinancials {
                        Text("QuickBooks sync is managed from the QuickBooks Management screen.")
                        Text("Receipts, bills, invoices, payments, and catalog records now use the live QuickBooks integration path.")
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
            .accessibilityIdentifier("SyncIntegrationsForm")
            .navigationTitle("Sync & Integrations")
            .onAppear {
                if googleAuth.isAuthenticated && availableCalendars.isEmpty {
                    refreshCalendarAccess()
                }
            }
            .sheet(item: $selectedTechnician) { technician in
                TechnicianEditorView(
                    technician: technician,
                    reviewerEmail: AppIdentity.currentEmail ?? "",
                    serviceCalls: serviceCalls
                )
            }
        }
    }

    @ViewBuilder
    private func statusRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
        }
    }

    private func suiteMetric(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.caption.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var syncRecoveryRows: some View {
        if syncAttentionSummary.paymentCount > 0 {
            syncRecoveryRow(
                title: "Payment records",
                detail: "Review failed company-queue or QuickBooks reconciliation.",
                count: syncAttentionSummary.paymentCount,
                systemImage: "creditcard.trianglebadge.exclamationmark",
                identifier: "SyncRecoveryPayments",
                destination: .payments
            )
        }
        if syncAttentionSummary.calendarCount > 0 {
            syncRecoveryRow(
                title: "Calendar assignments",
                detail: "Review scheduled jobs with missing or stale calendar links.",
                count: syncAttentionSummary.calendarCount,
                systemImage: "calendar.badge.exclamationmark",
                identifier: "SyncRecoveryCalendar",
                destination: .schedule(nil)
            )
        }
        if syncAttentionSummary.quickBooksDocumentCount > 0 {
            syncRecoveryRow(
                title: "QuickBooks documents",
                detail: "Retry invoices, estimates, or attachments without a confirmed sync.",
                count: syncAttentionSummary.quickBooksDocumentCount,
                systemImage: "doc.badge.ellipsis",
                identifier: "SyncRecoveryQuickBooksDocuments",
                destination: .quickBooksSales
            )
        }
        if syncAttentionSummary.pricebookCount > 0 {
            syncRecoveryRow(
                title: "Pricebook items",
                detail: "Approve or retry field-created and unsynced catalog items.",
                count: syncAttentionSummary.pricebookCount,
                systemImage: "tag.circle",
                identifier: "SyncRecoveryPricebook",
                destination: .quickBooksSales
            )
        }
        if syncAttentionSummary.timeEntryCount > 0 {
            syncRecoveryRow(
                title: "Technician time",
                detail: "Review submitted time or retry approved QuickBooks TimeActivity records.",
                count: syncAttentionSummary.timeEntryCount,
                systemImage: "clock.badge.exclamationmark",
                identifier: "SyncRecoveryTime",
                destination: .timeClock
            )
        }
        if syncAttentionSummary.sharedFileCount > 0 {
            syncRecoveryRow(
                title: "Company files",
                detail: "Retry field files that are still local to one device.",
                count: syncAttentionSummary.sharedFileCount,
                systemImage: "doc.badge.arrow.up",
                identifier: "SyncRecoveryFiles",
                destination: .documentation(nil)
            )
        }
        if syncAttentionSummary.communicationCount > 0 {
            syncRecoveryRow(
                title: "Customer communications",
                detail: "Review unconfirmed QuickBooks email acceptance and any company delivery history awaiting sync.",
                count: syncAttentionSummary.communicationCount,
                systemImage: "envelope.badge",
                identifier: "SyncRecoveryCommunications",
                destination: .mail
            )
        }
        if syncAttentionSummary.dataRelationshipCount > 0 {
            syncRecoveryRow(
                title: "Unresolved data links",
                detail: "CloudKit is still resolving related customer, job, invoice, or agreement records.",
                count: syncAttentionSummary.dataRelationshipCount,
                systemImage: "link.badge.plus",
                identifier: "SyncRecoveryDataRelationships",
                destination: .customers
            )
        }
    }

    private func syncRecoveryRow(
        title: String,
        detail: String,
        count: Int,
        systemImage: String,
        identifier: String,
        destination: BusinessSuiteDestination
    ) -> some View {
        Button {
            perform(destination)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .foregroundColor(.orange)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Text("\(count)")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.12), in: Capsule())
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel("\(title), \(count) item\(count == 1 ? "" : "s")")
        .accessibilityHint(detail)
    }

    @ViewBuilder
    private func googleDriveArchiveRow(_ attachment: ServiceDocumentAttachment) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: googleDriveIcon(for: attachment.googleDriveSyncState))
                .foregroundColor(googleDriveTint(for: attachment.googleDriveSyncState))
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(attachment.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(googleDriveRelationshipDetail(for: attachment))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                if let detail = attachment.googleDriveSyncDetail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundColor(attachment.googleDriveSyncState == .needsAttention ? .orange : .secondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            if let url = attachment.googleDriveWebURL {
                Button("Open") {
                    openURL(url)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Open \(attachment.displayName) in Google Drive")
            } else {
                Button(attachment.googleDriveFileID == nil ? "Archive" : "Retry") {
                    startGoogleDriveArchive([attachment])
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(googleDriveAuthorizationState != .ready || googleDriveArchiveTask != nil)
                .accessibilityLabel("Archive \(attachment.displayName) in Google Drive")
            }
        }
        .padding(.vertical, 3)
    }

    private func startGoogleDriveArchive(_ attachments: [ServiceDocumentAttachment]) {
        guard canManageGoogleDriveArchive else {
            googleDriveArchiveMessage = "Only an administrator can archive company documents in Google Drive."
            return
        }
        guard googleDriveAuthorizationState == .ready else {
            googleDriveArchiveMessage = googleDriveAuthorizationState.detail
            return
        }
        guard googleDriveArchiveTask == nil else { return }

        let pending = attachments.filter(\.needsGoogleDriveArchive)
        guard !pending.isEmpty else {
            googleDriveArchiveMessage = "The selected files are already archived."
            return
        }

        googleDriveArchiveMessage = "Preparing \(pending.count) file\(pending.count == 1 ? "" : "s") for Google Drive..."
        googleDriveArchiveTask = Task { @MainActor in
            var archived = 0
            var failed = 0

            for attachment in pending {
                guard !Task.isCancelled else { break }
                if await archiveInGoogleDrive(attachment) {
                    archived += 1
                } else {
                    failed += 1
                }
            }

            let wasCancelled = Task.isCancelled
            googleDriveArchiveTask = nil
            if wasCancelled {
                googleDriveArchiveMessage = "Archive stopped after \(archived) file\(archived == 1 ? "" : "s"). Reserved IDs remain available for duplicate-safe retry."
            } else if failed == 0 {
                googleDriveArchiveMessage = "Archived \(archived) file\(archived == 1 ? "" : "s") in Google Drive."
            } else {
                googleDriveArchiveMessage = "Archived \(archived); \(failed) file\(failed == 1 ? " needs" : "s need") attention. Open the recovery list for details."
            }
        }
    }

    private func archiveInGoogleDrive(_ attachment: ServiceDocumentAttachment) async -> Bool {
        guard AutomaticGoogleDriveArchive.shared.claim(attachment.id) else { return false }
        defer { AutomaticGoogleDriveArchive.shared.release(attachment.id) }
        var source: ServiceDocumentAttachment.DriveUploadSource?
        var retainedProviderOperation: WorkspaceProviderOperation?
        let workspace = CompanyWorkspaceAccessController.shared
        let originalStamp = workspace.operationStamp
        let originalAttachmentID = attachment.id
        do {
            guard canManageGoogleDriveArchive else {
                throw GoogleDriveAPIError.authorizationChanged
            }
            guard workspace.authorizedContainer === modelContext.container,
                  originalStamp != nil,
                  googleDriveAuthorizationState == .ready else {
                throw GoogleDriveAPIError.authorizationChanged
            }
            let providerOperation = try GoogleAuthManager.shared.captureProviderOperation()
            retainedProviderOperation = providerOperation
            guard attachment.customer != nil || attachment.fleetVehicleID != nil else {
                throw GoogleDriveArchivePreparationError.unresolvedCustomer
            }

            func checkCurrent(_ captured: ServiceDocumentAttachment.DriveUploadSource) throws {
                guard canManageGoogleDriveArchive,
                      googleDriveAuthorizationState == .ready,
                      workspace.authorizedContainer === modelContext.container,
                      workspace.operationStamp == originalStamp,
                      attachment.modelContext?.container === modelContext.container,
                      attachment.matchesDriveUploadSource(captured) else {
                    throw GoogleDriveAPIError.authorizationChanged
                }
                try providerOperation.check()
                var fetch = FetchDescriptor<ServiceDocumentAttachment>(
                    predicate: #Predicate { $0.id == originalAttachmentID })
                fetch.fetchLimit = 2
                let matches = try modelContext.fetch(fetch)
                guard matches.count == 1, matches[0] === attachment else {
                    throw GoogleDriveAPIError.authorizationChanged
                }
            }

            let actorEmail = AppIdentity.currentEmail
            let existingID = attachment.googleDriveFileID?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let preReservationSource = attachment.driveUploadSource(fileID: existingID ?? "")
            let fileID: String
            if let existingID, !existingID.isEmpty {
                fileID = existingID
            } else {
                fileID = try await GoogleDriveAPI.shared.generateFileID()
                guard workspace.authorizedContainer === modelContext.container,
                      workspace.operationStamp == originalStamp,
                      attachment.modelContext?.container === modelContext.container,
                      attachment.driveUploadSource(fileID: "") == preReservationSource,
                      attachment.googleDriveFileID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
                      googleDriveAuthorizationState == .ready,
                      canManageGoogleDriveArchive,
                      (try? providerOperation.check()) != nil else { return false }
                var reservationMembership = FetchDescriptor<ServiceDocumentAttachment>(
                    predicate: #Predicate { $0.id == originalAttachmentID })
                reservationMembership.fetchLimit = 2
                guard let matches = try? modelContext.fetch(reservationMembership),
                      matches.count == 1, matches[0] === attachment else { return false }
                attachment.markGoogleDrivePreparing(fileID: fileID, actorEmail: actorEmail)
                try modelContext.save()
            }
            let capturedSource = attachment.driveUploadSource(fileID: fileID)
            source = capturedSource

            let data = try await googleDriveData(for: attachment)
            guard !Task.isCancelled else { throw CancellationError() }
            try checkCurrent(capturedSource)
            attachment.markGoogleDriveUploading()
            try modelContext.save()

            let file = try await GoogleDriveAPI.shared.uploadFile(
                fileID: fileID,
                displayName: attachment.displayName,
                mimeType: attachment.contentType,
                attachmentID: attachment.id,
                documentKind: attachment.kindRaw,
                data: data
            )
            guard !Task.isCancelled else { throw CancellationError() }
            // An older upload response cannot mark regenerated local bytes as
            // archived. The replacement stays queued with its new file ID.
            try checkCurrent(capturedSource)
            attachment.markGoogleDriveArchived(file, actorEmail: actorEmail)
            try modelContext.save()
            return true
        } catch {
            if let source, !attachment.matchesDriveUploadSource(source) { return false }
            guard workspace.authorizedContainer === modelContext.container,
                  workspace.operationStamp == originalStamp,
                  attachment.modelContext?.container === modelContext.container,
                  googleDriveAuthorizationState == .ready,
                  canManageGoogleDriveArchive,
                  (try? retainedProviderOperation?.check()) != nil else { return false }
            var membership = FetchDescriptor<ServiceDocumentAttachment>(
                predicate: #Predicate { $0.id == originalAttachmentID })
            membership.fetchLimit = 2
            guard let matches = try? modelContext.fetch(membership),
                  matches.count == 1, matches[0] === attachment else { return false }
            let detail = Task.isCancelled
                ? "Archive stopped before completion. Retry uses the same reserved Drive file."
                : error.localizedDescription
            // A malformed, foreign, or trashed reservation is known to be
            // unusable. Clear only that persisted ID so the next explicit retry
            // can reserve a fresh app-owned file. Transient/ambiguous failures
            // retain the exact ID for duplicate-safe reconciliation.
            let discardReservedID = (error as? GoogleDriveAPIError)?
                .discardsReservedFileIDBeforeRetry == true
            attachment.markGoogleDriveArchiveFailed(
                detail,
                discardReservedID: discardReservedID
            )
            try? modelContext.save()
            return false
        }
    }

    private func googleDriveData(for attachment: ServiceDocumentAttachment) async throws -> Data {
        let localURL = attachment.localFileURL
        if FileManager.default.fileExists(atPath: localURL.path) {
            do {
                return try await Task.detached(priority: .utility) {
                    try Data(contentsOf: localURL, options: .mappedIfSafe)
                }.value
            } catch {
                // Do not persist a device path or filesystem error into the
                // CloudKit-visible recovery detail.
                throw GoogleDriveArchivePreparationError.contentUnavailable
            }
        }

        if let (_, retained) = try? await QBODocumentNativeWorkflow.retainedData(for: attachment, context: modelContext) {
            return retained
        }

        if let backendDocumentID = attachment.backendDocumentID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !backendDocumentID.isEmpty,
           GunnAireBackendService.isConfigured {
            return try await GunnAireBackendService.downloadDocument(id: backendDocumentID)
        }

        throw GoogleDriveArchivePreparationError.contentUnavailable
    }

    private func googleDriveRelationshipDetail(for attachment: ServiceDocumentAttachment) -> String {
        var details = [attachment.kind.label]
        if let customerName = attachment.customer?.name.trimmingCharacters(in: .whitespacesAndNewlines),
           !customerName.isEmpty {
            details.append(customerName)
        }
        if let serviceCallID = attachment.serviceCallID {
            details.append("Job \(serviceCallID.uuidString.prefix(8))")
        }
        if let invoiceID = attachment.invoiceID {
            details.append("Invoice \(invoiceID.uuidString.prefix(8))")
        } else if let estimateID = attachment.estimateID {
            details.append("Estimate \(estimateID.uuidString.prefix(8))")
        }
        if let fleetVehicleID = attachment.fleetVehicleID {
            details.append("Fleet \(fleetVehicleID.uuidString.prefix(8))")
        }
        return details.joined(separator: " • ")
    }

    private func googleDriveIcon(for state: GoogleDriveDocumentSyncState) -> String {
        switch state {
        case .notArchived: "doc.badge.arrow.up"
        case .preparing: "doc.badge.clock"
        case .uploading: "arrow.up.doc"
        case .archived: "checkmark.icloud"
        case .needsAttention: "exclamationmark.icloud"
        }
    }

    private func googleDriveTint(for state: GoogleDriveDocumentSyncState) -> Color {
        switch state {
        case .archived: .green
        case .needsAttention: .orange
        case .preparing, .uploading: Color.brandGold
        case .notArchived: .secondary
        }
    }

    private func suiteTint(for score: Int) -> Color {
        switch score {
        case 85...100:
            return .green
        case 70..<85:
            return Color.brandGold
        case 50..<70:
            return .orange
        default:
            return .red
        }
    }

    private func suiteSeverityTint(_ severity: BusinessSuiteSeverity) -> Color {
        switch severity {
        case .stable:
            return .green
        case .notice:
            return Color.brandGold
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }

    private func perform(_ destination: BusinessSuiteDestination) {
        switch destination {
        case .commandCenter:
            GunnAireAppIntentRouter.store(.commandCenter)
        case .schedule(let serviceCallID):
            if let serviceCallID {
                GunnAireAppIntentRouter.storeScheduleCallRoute(serviceCallID)
            } else {
                GunnAireAppIntentRouter.store(.schedule)
            }
        case .documentation(let serviceCallID):
            if let serviceCallID {
                GunnAireAppIntentRouter.storeDocumentationRoute(serviceCallID)
            } else {
                GunnAireAppIntentRouter.store(.documentation)
            }
        case .collectPayment(let invoiceID):
            GunnAireAppIntentRouter.storeFieldPaymentCollectionRoute(invoiceID)
        case .customer(let customerID):
            GunnAireAppIntentRouter.storeCustomerRoute(customerID)
        case .customers:
            GunnAireAppIntentRouter.store(.customers)
        case .payments:
            GunnAireAppIntentRouter.store(.payments)
        case .sync:
            GunnAireAppIntentRouter.store(.sync)
        case .quickBooks:
            GunnAireAppIntentRouter.store(.quickBooks)
        case .quickBooksSales:
            GunnAireAppIntentRouter.storeQuickBooksRoute(workspace: .sales)
        case .estimates:
            GunnAireAppIntentRouter.store(.estimates)
        case .invoices:
            GunnAireAppIntentRouter.store(.invoices)
        case .timeClock:
            GunnAireAppIntentRouter.store(.timeClock)
        case .mail:
            GunnAireAppIntentRouter.store(.mail)
        }
    }

    private func refreshCalendarAccess() {
        guard googleAuth.isAuthenticated else { return }
        loadingCalendars = true
        calendarStatusMessage = "Checking accessible calendars..."
        googleAuth.fetchCalendars { result in
            DispatchQueue.main.async {
                loadingCalendars = false
                switch result {
                case .success(let calendars):
                    availableCalendars = calendars
                    calendarStatusMessage = "Loaded \(calendars.count) accessible calendars."
                case .failure(let error):
                    availableCalendars = []
                    calendarStatusMessage = "Calendar diagnostics failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func calendarSelectionBinding(for technician: Technician) -> Binding<String> {
        Binding(
            get: {
                let value = AppAccess.normalizedEmail(technician.contactInfo)
                return value.isEmpty ? "" : value
            },
            set: { newValue in
                do {
                    let affected = try TechnicianCalendarInvitationRecovery.save(
                        email: newValue, for: technician, calls: serviceCalls, context: modelContext)
                    technicianMessage = newValue.isEmpty
                        ? "Calendar assignment removed for \(technician.name)."
                        : "Calendar assignment updated for \(technician.name)."
                    if affected > 0 {
                        AutomaticOutboundSync.shared.recoverCalendar(context: modelContext, auth: googleAuth)
                    }
                } catch {
                    technicianMessage = "Calendar assignment could not be saved. Try again."
                }
            }
        )
    }

    private func calendarAccessAssessment(for technician: Technician) -> TechnicianCalendarAccessAssessment {
        TechnicianCalendarAccessAssessment.evaluate(
            calendarID: technician.contactInfo,
            availableCalendars: availableCalendars
        )
    }

    private func assignedJobCount(for technician: Technician) -> Int {
        serviceCalls.filter { $0.assignedTechnician?.id == technician.id }.count
    }

    private func addTechnician() {
        let name = newTechnicianName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            technicianMessage = "Enter a technician name first."
            return
        }
        let email = AppAccess.normalizedEmail(newTechnicianCalendarEmail).nilIfBlank
        if let email, technicians.contains(where: { AppAccess.normalizedEmail($0.contactInfo) == email }) {
            technicianMessage = "A technician with that calendar email already exists."
            return
        }
        modelContext.insert(Technician(name: name, contactInfo: email))
        newTechnicianName = ""
        newTechnicianCalendarEmail = ""
        technicianMessage = "Added \(name)."
    }
}

@MainActor
final class OnsiteDocumentExportLifetime {
    private var isVisible = false
    private var activeRequest: UUID?

    func appear() { isVisible = true }
    func disappear() { isVisible = false; activeRequest = nil }
    func invalidateRequest() { activeRequest = nil }

    func begin() -> UUID? {
        guard isVisible, activeRequest == nil else { return nil }
        let request = UUID()
        activeRequest = request
        return request
    }

    func finish(_ request: UUID) {
        if activeRequest == request { activeRequest = nil }
    }

    func check(_ request: UUID) throws {
        try Task.checkCancellation()
        guard isVisible, activeRequest == request else { throw CancellationError() }
    }

    struct Result {
        let url: URL
        let validation: @MainActor () throws -> Void

        func validateCurrent() throws {
            do { try validation() }
            catch {
                // The exporter gives each request a new immutable URL. Only
                // this rejected output is removed; prior attachments survive.
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }

        func readData(load: (@MainActor (URL) async throws -> Data)? = nil) async throws -> Data {
            try validateCurrent()
            let data: Data
            do {
                if let load { data = try await load(url) }
                else {
                    let source = url
                    data = try await Task.detached(priority: .utility) {
                        try Data(contentsOf: source)
                    }.value
                }
            } catch {
                try validateCurrent()
                try? FileManager.default.removeItem(at: url)
                throw error
            }
            try validateCurrent()
            return data
        }
    }

    func export(
        request: UUID,
        validateCurrent: @escaping @MainActor () throws -> Void,
        render: (@escaping @MainActor () throws -> Void) async throws -> URL
    ) async throws -> Result {
        let validate = { @MainActor in
            try self.check(request)
            try validateCurrent()
        }
        try validate()
        let url = try await render(validate)
        let result = Result(url: url, validation: validate)
        try result.validateCurrent()
        return result
    }
}

struct OnsiteDocumentationView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ServiceCall.scheduledDate, order: .forward) private var serviceCalls: [ServiceCall]
    @Query(sort: \Invoice.createdAt, order: .reverse) private var invoices: [Invoice]
    @Query(sort: \Estimate.createdAt, order: .reverse) private var estimates: [Estimate]
    @Query(sort: \Payment.date, order: .reverse) private var payments: [Payment]
    @Query(sort: \ServiceDocumentAttachment.createdAt, order: .reverse) private var documentAttachments: [ServiceDocumentAttachment]
    @Query(sort: \FieldFormTemplate.createdAt, order: .forward) private var fieldFormTemplates: [FieldFormTemplate]
    @Query(sort: \FieldFormResponse.completedAt, order: .reverse) private var fieldFormResponses: [FieldFormResponse]
    @Query(sort: \ServiceCallActivity.occurredAt, order: .reverse) private var serviceCallActivities: [ServiceCallActivity]
    @Query(sort: \TimeEntry.clockIn, order: .reverse) private var timeEntries: [TimeEntry]
    @Query(sort: \Item.name, order: .forward) private var items: [Item]
    @Query(sort: \InventoryMovement.createdAt, order: .reverse) private var inventoryMovements: [InventoryMovement]
    @Query(sort: \ProjectMilestone.plannedDate, order: .forward) private var projectMilestones: [ProjectMilestone]
    @Query(sort: \CustomerEquipment.name, order: .forward) private var equipmentProfiles: [CustomerEquipment]
    @Query(sort: \AppUser.email, order: .forward) private var users: [AppUser]
    @Query(sort: \Technician.name, order: .forward) private var technicians: [Technician]
    @AppStorage("requireWorkPerformedLogForCloseout") private var requireWorkPerformedLogForCloseout = true
    @State private var selectedServiceCallID: UUID?
    @State private var didLoadPendingRoute = false
    @State private var generatedCustomerDocumentURL: URL?
    @State private var documentExportLifetime = OnsiteDocumentExportLifetime()
    @State private var documentExportMessage = ""

    private var quickBooksConnected: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTestForceQuickBooksConnected") {
            return true
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTestForceQuickBooksDisconnected") {
            return false
        }
        #endif
        return QuickBooksDataAPI.shared.isAuthenticated
    }

    private var currentUserEmail: String? {
        AppIdentity.currentEmail
    }

    private var canViewFinancials: Bool {
        AppAccess.canViewBillingFinancialDetails(email: currentUserEmail, users: users)
    }

    private var canCollectFieldPayments: Bool {
        AppAccess.canCollectFieldPayments(email: currentUserEmail, users: users)
    }

    private var canIncludeFinancialsInOnsiteReports: Bool {
        canViewFinancials || canCollectFieldPayments
    }

    private var openJobs: [ServiceCall] {
        visibleServiceCalls.filter { $0.status != .completed && $0.status != .cancelled }
    }

    private var visibleServiceCalls: [ServiceCall] {
        let visibleIDs = AppAccess.visibleServiceCallIDs(
            email: currentUserEmail,
            users: users,
            serviceCalls: serviceCalls,
            technicians: technicians
        )
        return serviceCalls.filter { visibleIDs.contains($0.id) }
    }

    private var jobsNeedingDocumentation: [ServiceCall] {
        openJobs.filter { $0.customer != nil }.filter {
            $0.documentationCompletedAt == nil ||
            $0.linkedEstimateID != nil ||
            $0.linkedInvoiceID != nil
        }
        .sorted(by: { $0.scheduledDate < $1.scheduledDate })
    }

    private var estimateDocumentationCalls: [ServiceCall] {
        jobsNeedingDocumentation.filter { $0.type == .estimate }
    }

    private var invoiceDocumentationCalls: [ServiceCall] {
        jobsNeedingDocumentation.filter { $0.linkedInvoiceID != nil && $0.type != .estimate }
    }

    private var fieldDocumentationCalls: [ServiceCall] {
        jobsNeedingDocumentation.filter { $0.type != .estimate && $0.linkedInvoiceID == nil }
    }

    private var invoicesAwaitingCloseout: [Invoice] {
        BillingMilestoneReconciliation.project(invoices, payments: payments).activeInvoices.filter { invoice in
            guard invoice.customer != nil else { return false }
            if let call = serviceCall(for: invoice) {
                return !closeoutReadiness(for: call, invoice: invoice).isReady
            }
            return canViewFinancials && (invoiceBalanceDue(for: invoice) > 0 || invoice.finalizedAt == nil)
        }
    }

    private var invoiceQueueStatus: DocumentationQueueStatus {
        DocumentationQueueStatus.resolve(invoices: invoices, payments: payments,
            visibleCalls: visibleServiceCalls, includesAllInvoices: canViewFinancials)
    }

    private var selectedServiceCall: ServiceCall? {
        guard let selectedServiceCallID else { return nil }
        return JobBillingDocumentLinks.unique(visibleServiceCalls.filter { $0.id == selectedServiceCallID && $0.customer != nil })
    }

    private func serviceCall(for invoice: Invoice) -> ServiceCall? {
        guard let serviceCallID = invoice.serviceCallID else { return nil }
        return JobBillingDocumentLinks.unique(visibleServiceCalls.filter {
            $0.id == serviceCallID && $0.customer != nil && $0.customer === invoice.customer
        })
    }

    private func estimate(for call: ServiceCall) -> Estimate? {
        JobBillingDocumentLinks.estimate(for: call, in: estimates)
    }

    private func invoice(for call: ServiceCall) -> Invoice? {
        BillingMilestoneReconciliation.documentationInvoice(for: call, in: invoices, payments: payments)
    }

    private func payments(for invoice: Invoice?) -> [Payment] {
        guard let invoice else { return [] }
        return payments.filter { $0.invoice?.id == invoice.id }
    }

    private func invoiceBalanceDue(for invoice: Invoice) -> Double {
        Invoice.outstandingBalance(for: invoice, payments: payments(for: invoice))
    }

    private func closeoutReadiness(for call: ServiceCall, invoice: Invoice?) -> JobCloseoutReadiness {
        call.closeoutReadiness(
            invoice: invoice,
            payments: payments(for: invoice),
            attachments: attachments(for: call),
            fieldFormTemplates: fieldFormTemplates,
            fieldFormResponses: fieldFormResponses,
            timeEntries: timeEntries,
            materialReadiness: JobMaterialCloseoutPolicy.summary(
                for: call,
                invoice: invoice,
                estimates: estimates,
                projectMilestones: projectMilestones,
                items: items,
                movements: inventoryMovements
            ),
            serviceCallActivities: serviceCallActivities,
            requireWorkPerformedLog: requireWorkPerformedLogForCloseout
        )
    }

    private func closeoutSummary(for call: ServiceCall, invoice: Invoice?) -> String {
        let readiness = closeoutReadiness(for: call, invoice: invoice)
        if readiness.isReady {
            return readiness.statusLabel
        }
        return readiness.missingActionSummary(limit: 3)
    }

    private func billingDocumentationSummary(for call: ServiceCall) -> String? {
        call.billingDocumentationPackageSummary(
            invoice: invoice(for: call),
            estimate: estimate(for: call),
            attachments: attachments(for: call)
        )
    }

    private func documentationQueueLabel(for call: ServiceCall) -> String {
        let hasDocumentation = call.linkedInvoiceID != nil || call.linkedEstimateID != nil || call.documentationStartedAt != nil
        switch call.type {
        case .estimate:
            return hasDocumentation ? "Continue Estimate" : "Start Estimate"
        case .install, .replacement, .maintenance, .repair, .service, .meeting, .reminder, .siteVisit, .other:
            if call.linkedInvoiceID != nil {
                return "Continue Invoice"
            }
            return hasDocumentation ? "Continue Documentation" : "Start Documentation"
        }
    }

    private func documentationAccessibilityContext(for call: ServiceCall) -> String {
        "\(call.customer.name), \(call.type.displayName), \(call.scheduledDate.formatted(date: .abbreviated, time: .shortened))"
    }

    private func invoiceAccessibilityContext(for invoice: Invoice) -> String {
        if let linkedCall = serviceCall(for: invoice) {
            return documentationAccessibilityContext(for: linkedCall)
        }
        return "\(invoice.customer.name), invoice from \(invoice.createdAt.formatted(date: .abbreviated, time: .omitted))"
    }

    var body: some View {
        NavigationStack {
            Form {
                        if openJobs.contains(where: { $0.customer == nil }) {
                            Section("Jobs Awaiting Sync") {
                                Text("Customer records are still syncing. Your job files are retained; document actions will be available when those records arrive.")
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("DocumentationJobSyncStatus")
                            }
                        }
                        if jobsNeedingDocumentation.isEmpty && !openJobs.contains(where: { $0.customer == nil }) {
                            Section("Documentation Queue") {
                                Text("No active jobs are waiting for documentation.")
                                    .foregroundColor(.secondary)
                            }
                        } else {
                            documentationQueueSection(title: "Estimate Queue", calls: estimateDocumentationCalls)
                            documentationQueueSection(title: "Invoice Queue", calls: invoiceDocumentationCalls)
                            documentationQueueSection(title: "Field Documentation Queue", calls: fieldDocumentationCalls)
                        }

                        if !documentExportMessage.isEmpty || generatedCustomerDocumentURL != nil {
                            Section("Customer Documents") {
                                if !documentExportMessage.isEmpty {
                                    Text(documentExportMessage)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }

                                if let generatedCustomerDocumentURL {
                                    ShareLink(item: generatedCustomerDocumentURL) {
                                        Label("Share Last Generated Document", systemImage: "square.and.arrow.up")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(Color.brandGold)
                                    .foregroundStyle(Color.primaryBlack)
                                }
                            }
                        }

                        Section("Invoices Awaiting Closeout") {
                            if invoiceQueueStatus == .pendingSync || invoiceQueueStatus == .review {
                                Text(invoiceQueueStatus.message)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("DocumentationInvoiceSyncStatus")
                                if invoiceQueueStatus == .review && canViewFinancials {
                                    Button("Review Invoices") { GunnAireAppIntentRouter.store(.invoices) }
                                        .accessibilityIdentifier("DocumentationReviewInvoices")
                                }
                            }
                            if invoicesAwaitingCloseout.isEmpty {
                                if invoiceQueueStatus == .empty || invoiceQueueStatus == .current {
                                    Text(invoiceQueueStatus.message)
                                        .foregroundColor(.secondary)
                                }
                            } else {
                                ForEach(invoicesAwaitingCloseout) { invoice in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(invoice.customer.name)
                                            .font(.headline)
                                        Text("\(invoice.amount, format: .currency(code: "USD")) • \(Invoice.resolvedStatus(for: invoice, payments: payments(for: invoice)).capitalized)")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                            .accessibilityIdentifier("DocumentationInvoiceStatus-\(invoice.id.uuidString)")
                                        if let linkedCall = serviceCall(for: invoice) {
                                            let readiness = closeoutReadiness(for: linkedCall, invoice: invoice)
                                            Text(closeoutSummary(for: linkedCall, invoice: invoice))
                                                .font(.caption2)
                                                .foregroundColor(readiness.isReady ? .green : .orange)
                                            if let packageSummary = billingDocumentationSummary(for: linkedCall) {
                                                Text(packageSummary)
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }
                                        } else if invoice.finalizedAt == nil {
                                            Text("Invoice finalization missing.")
                                                .font(.caption2)
                                                .foregroundColor(.orange)
                                        }
                                        HStack {
                                            if let linkedCall = serviceCall(for: invoice) {
                                                Button("Open Documents") {
                                                    selectedServiceCallID = linkedCall.id
                                                }
                                                .buttonStyle(.bordered)
                                                .accessibilityLabel("Open documents for \(documentationAccessibilityContext(for: linkedCall))")
                                                .accessibilityIdentifier("InvoiceCloseoutOpenDocuments-\(invoice.id.uuidString)")

                                                Button("Open Schedule") {
                                                    GunnAireAppIntentRouter.storeScheduleCallRoute(linkedCall.id)
                                                }
                                                .buttonStyle(.bordered)
                                                .accessibilityLabel("Open schedule for \(documentationAccessibilityContext(for: linkedCall))")
                                                .accessibilityIdentifier("InvoiceCloseoutOpenSchedule-\(invoice.id.uuidString)")
                                            }

                                            if invoice.isReadyForPaymentCollection && invoiceBalanceDue(for: invoice) > 0.009 {
                                                Button("Collect Payment") {
                                                    GunnAireAppIntentRouter.storeFieldPaymentCollectionRoute(invoice.id)
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .tint(.green)
                                                .accessibilityLabel("Collect payment for \(invoiceAccessibilityContext(for: invoice))")
                                                .accessibilityIdentifier("InvoiceCloseoutCollectPayment-\(invoice.id.uuidString)")
                                            }

                                            Menu {
                                                Button("Generate Invoice PDF") {
                                                    Task { await generateInvoiceDocument(invoice) }
                                                }
                                            } label: {
                                                Label("Documents", systemImage: "doc.on.doc")
                                                    .lineLimit(1)
                                                    .fixedSize()
                                            }
                                            .buttonStyle(.bordered)
                                            .accessibilityLabel("Document actions for \(invoiceAccessibilityContext(for: invoice))")
                                            .accessibilityIdentifier("InvoiceCloseoutDocumentActions-\(invoice.id.uuidString)")
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }

                        Section("Workflow Notes") {
                            Text("Open a scheduled call from Schedule or this queue to start documentation, build the invoice or estimate, and capture closeout details.")
                            Text("Use Receipts & Bills to attach PDFs, photos, and vendor documents.")
                            Text("Use Payments to review or sync recorded payments after invoice closeout.")
                            Text(quickBooksConnected ? "QuickBooks is connected and ready for live billing document workflows." : "Connect QuickBooks in Settings before expecting live billing document sync.")
                        }
                        .foregroundColor(.secondary)
            }
            .navigationTitle("Onsite Documentation")
            .fullScreenCover(isPresented: Binding(
                get: { selectedServiceCall != nil },
                set: { isPresented in
                    if !isPresented {
                        selectedServiceCallID = nil
                    }
                }
            )) {
                if let selectedServiceCall {
                    BillingDocumentsView(
                        initialServiceCall: selectedServiceCall,
                        showsDismissButton: true,
                        dismissButtonTitle: "Back"
                    )
                    .tint(Color.brandGold)
                }
            }
            .onAppear {
                documentExportLifetime.appear()
                applyPendingDocumentationRouteIfNeeded()
            }
            .onDisappear { documentExportLifetime.disappear() }
            .onChange(of: selectedServiceCallID) { _, _ in
                documentExportLifetime.invalidateRequest()
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("GunnAireRouteDidChange"))) { _ in
                applyPendingDocumentationRouteIfNeeded()
            }
        }
    }

    @ViewBuilder
    private func documentationQueueSection(title: String, calls: [ServiceCall]) -> some View {
        if !calls.isEmpty {
            Section(title) {
                ForEach(calls) { call in
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            selectedServiceCallID = call.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(call.customer.name)
                                        .font(.headline)
                                    Text(call.scheduledDate.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    Text(call.type.displayName)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                    Text("Checklist \(call.checklistCompletedCount)/\(call.checklistTotalCount)")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                    if let packageSummary = billingDocumentationSummary(for: call) {
                                        Text(packageSummary)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(2)
                                    }
                                    if call.linkedInvoiceID != nil {
                                        Text(closeoutSummary(for: call, invoice: invoice(for: call)))
                                            .font(.caption2)
                                            .foregroundColor(closeoutReadiness(for: call, invoice: invoice(for: call)).isReady ? .green : .orange)
                                    }
                                }
                                Spacer()
                                Text(documentationQueueLabel(for: call))
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(Color.brandGold)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open documentation for \(documentationAccessibilityContext(for: call))")
                        .accessibilityIdentifier("DocumentationQueueJob-\(call.id.uuidString)")

                        HStack {
                            Button("Open Documents") {
                                selectedServiceCallID = call.id
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Open documents for \(documentationAccessibilityContext(for: call))")
                            .accessibilityIdentifier("DocumentationQueueOpenDocuments-\(call.id.uuidString)")

                            Button("Open Schedule") {
                                GunnAireAppIntentRouter.storeScheduleCallRoute(call.id)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Open schedule for \(documentationAccessibilityContext(for: call))")
                            .accessibilityIdentifier("DocumentationQueueOpenSchedule-\(call.id.uuidString)")

                            Menu {
                                Button("Generate Onsite Report") {
                                    Task { await generateOnsiteReport(for: call) }
                                }

                                if estimate(for: call) != nil {
                                    Button("Generate Estimate PDF") {
                                        Task { await generateEstimateDocument(for: call) }
                                    }
                                }

                                if let invoice = invoice(for: call) {
                                    Button("Generate Invoice PDF") {
                                        Task { await generateInvoiceDocument(invoice) }
                                    }
                                }
                            } label: {
                                Label("Documents", systemImage: "doc.on.doc")
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Document actions for \(documentationAccessibilityContext(for: call))")
                            .accessibilityIdentifier("DocumentationQueueDocumentActions-\(call.id.uuidString)")

                            if call.linkedInvoiceID == nil {
                                Button("Create Invoice") {
                                    GunnAireAppIntentRouter.storeInvoiceBuilderRoute(call.id)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.brandGold)
                                .disabled(!call.canCreateInvoiceDocument)
                                .accessibilityLabel("Create invoice for \(documentationAccessibilityContext(for: call))")
                                .accessibilityIdentifier("DocumentationQueueCreateInvoice-\(call.id.uuidString)")
                            } else if let invoice = invoice(for: call), invoice.isReadyForPaymentCollection,
                                      invoiceBalanceDue(for: invoice) > 0.009 {
                                Button("Collect Payment") {
                                    GunnAireAppIntentRouter.storeFieldPaymentCollectionRoute(invoice.id)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                .accessibilityLabel("Collect payment for \(documentationAccessibilityContext(for: call))")
                                .accessibilityIdentifier("DocumentationQueueCollectPayment-\(call.id.uuidString)")
                            } else {
                                Button("Review Invoice") { selectedServiceCallID = call.id }
                                    .buttonStyle(.bordered)
                                    .accessibilityLabel("Review invoice for \(documentationAccessibilityContext(for: call))")
                                    .accessibilityIdentifier("DocumentationQueueReviewInvoice-\(call.id.uuidString)")
                            }
                        }
                        if call.linkedInvoiceID == nil,
                           let blockedMessage = call.invoiceCreationBlockedMessage {
                            Text(blockedMessage)
                                .font(.caption2)
                                .foregroundColor(.orange)
                        }
                    }
                }
            }
        }
    }

    private func applyPendingDocumentationRouteIfNeeded() {
        if !didLoadPendingRoute {
            didLoadPendingRoute = true
        }
        guard let pendingID = GunnAireAppIntentRouter.consumePendingServiceCallID() else { return }
        guard visibleServiceCalls.contains(where: { $0.id == pendingID }) else { return }
        selectedServiceCallID = pendingID
    }

    @discardableResult
    private func validateDocumentWorkspace(request: UUID) throws -> QuickBooksBillingAccessPolicy.UserCensus {
        try documentExportLifetime.check(request)
        guard GunnAireCloudKit.usesTestDatabase ||
                CompanyWorkspaceAccessController.shared.authorizedContainer === modelContext.container else {
            throw WorkspaceProviderAccessError.unavailable
        }
        let census = try QuickBooksBillingAccessPolicy.userCensus(context: modelContext)
        let currentUsers = census.users
        guard AppAccess.canAccessSidebarItem(.onsiteDocumentation,
            email: currentUserEmail, users: currentUsers) else { throw GmailComposeError.access }
        return census
    }

    private func validateDocumentAccess(
        call: ServiceCall?, document: QuickBooksBillingDocument?, includesFinancials: Bool,
        priorCensus: QuickBooksBillingAccessPolicy.UserCensus? = nil
    ) throws {
        let census: QuickBooksBillingAccessPolicy.UserCensus
        if let priorCensus { census = priorCensus }
        else { census = try QuickBooksBillingAccessPolicy.userCensus(context: modelContext) }
        let currentUsers = census.users
        guard !includesFinancials ||
            AppAccess.canViewBillingFinancialDetails(email: currentUserEmail, users: currentUsers) ||
            AppAccess.canCollectFieldPayments(email: currentUserEmail, users: currentUsers) else {
            throw GmailComposeError.access
        }
        if let document {
            try QuickBooksBillingAccessPolicy.validate(context: modelContext, document: document, census: census)
        }
        if let call {
            guard isCurrentRecord(call), isCurrentRecord(call.customer) else { throw GmailDraftError.businessChanged }
            try CustomerDocumentServiceCallAccess.require(call: call, context: modelContext,
                email: currentUserEmail, users: currentUsers)
        }
    }

    /// The original source and request remain bound through rendering and the
    /// caller's final continuation, before it reads models or persists a link.
    private func exportingCustomerDocument(
        request: UUID,
        customerID: UUID,
        serviceCallID: UUID?,
        invoiceID: UUID?,
        estimateID: UUID?,
        membershipIsIntact: @escaping @MainActor () -> Bool,
        validateAccess: @escaping @MainActor (QuickBooksBillingAccessPolicy.UserCensus) throws -> Void,
        export: (@escaping @MainActor () throws -> Void) async throws -> URL
    ) async throws -> OnsiteDocumentExportLifetime.Result {
        let initialCensus = try validateDocumentWorkspace(request: request)
        let context = modelContext
        let email = AppAccess.normalizedEmail(currentUserEmail)
        let selection = selectedServiceCallID
        let operation = try WorkspaceProviderOperation.capture { true }
        guard membershipIsIntact() else { throw GmailDraftError.businessChanged }
        try validateAccess(initialCensus)
        let business = GmailBusinessContext(customerID: customerID, serviceCallID: serviceCallID,
            invoiceID: invoiceID, estimateID: estimateID, workflow: .customerDocument)
        let origin = try GmailDraftBusinessSnapshot.capture(business, context: context)
        return try await documentExportLifetime.export(request: request, validateCurrent: {
            try operation.check()
            let census = try validateDocumentWorkspace(request: request)
            guard modelContext === context, selectedServiceCallID == selection,
                  AppAccess.normalizedEmail(currentUserEmail) == email,
                  membershipIsIntact() else { throw GmailDraftError.businessChanged }
            try validateAccess(census)
            try GmailDraftBusinessSnapshot.validate(origin, business: business, context: context)
        }, render: export)
    }

    private func isCurrentRecord<T: PersistentModel>(_ model: T?) -> Bool {
        guard let model, model.modelContext === modelContext, !model.isDeleted,
              let registered: T = modelContext.registeredModel(for: model.persistentModelID)
        else { return false }
        return registered === model
    }

    private func generateOnsiteReport(for call: ServiceCall) async {
        guard let request = documentExportLifetime.begin() else { return }
        defer { documentExportLifetime.finish(request) }
        do {
            try validateDocumentWorkspace(request: request)
            guard isCurrentRecord(call), let customer = call.customer, isCurrentRecord(customer) else {
                throw GmailDraftError.businessChanged
            }
            let linkedInvoice = invoice(for: call)
            let linkedEstimate = estimate(for: call)
            let originalInvoiceLink = call.linkedInvoiceID
            let originalEstimateLink = call.linkedEstimateID
            let includesFinancials = canIncludeFinancialsInOnsiteReports
            let result = try await exportingCustomerDocument(
                request: request, customerID: customer.id, serviceCallID: call.id,
                invoiceID: linkedInvoice?.id ?? call.linkedInvoiceID,
                estimateID: linkedEstimate?.id ?? call.linkedEstimateID,
                membershipIsIntact: {
                    isCurrentRecord(call) && isCurrentRecord(customer) &&
                    call.linkedInvoiceID == originalInvoiceLink && call.linkedEstimateID == originalEstimateLink &&
                    (linkedInvoice.map { isCurrentRecord($0) } ?? true) &&
                    (linkedEstimate.map { isCurrentRecord($0) } ?? true)
                },
                validateAccess: { census in
                    try validateDocumentAccess(call: call, document: nil, includesFinancials: includesFinancials,
                        priorCensus: census)
                }
            ) { authorize in
                try await CustomerDocumentExporter.exportOnsiteReportOffMainActor(
                    serviceCall: call, estimate: linkedEstimate, invoice: linkedInvoice,
                    payments: payments(for: linkedInvoice), attachments: reportEvidenceAttachments(for: call),
                    equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls,
                    fieldFormTemplates: fieldFormTemplates,
                    fieldFormResponses: fieldFormResponses.filter { $0.serviceCallID == call.id },
                    timeEntries: timeEntries,
                    materialReadiness: JobMaterialCloseoutPolicy.summary(
                        for: call, invoice: linkedInvoice, estimates: estimates,
                        projectMilestones: projectMilestones, items: items, movements: inventoryMovements),
                    serviceCallActivities: serviceCallActivities,
                    requireWorkPerformedLog: requireWorkPerformedLogForCloseout,
                    includeFinancials: includesFinancials, authorize: authorize)
            }
            try result.validateCurrent()
            let data = try await result.readData()
            try result.validateCurrent()
            generatedCustomerDocumentURL = result.url
            if !call.markDocumentationCompleteIfReady() { call.documentationChecklist = false }
            persistGeneratedOnsiteReport(result.url, data: data, for: call, invoice: linkedInvoice,
                estimate: linkedEstimate, includesFinancials: includesFinancials)
        } catch {
            guard (try? documentExportLifetime.check(request)) != nil else { return }
            documentExportMessage = "Could not generate onsite report: \(error.localizedDescription)"
        }
    }

    private func persistGeneratedOnsiteReport(_ url: URL, data: Data, for call: ServiceCall, invoice: Invoice?, estimate: Estimate?, includesFinancials: Bool) {
        do {
            let invoiceID = invoice?.id ?? call.linkedInvoiceID
            let estimateID = estimate?.id ?? call.linkedEstimateID
            let caption = CustomerDocumentExporter.onsiteReportAttachmentCaption(
                serviceCall: call,
                estimate: estimate,
                invoice: invoice,
                includeFinancials: includesFinancials
            )
            let attachment: ServiceDocumentAttachment
            if let reusable = ServiceDocumentAttachment.reusableGeneratedServiceReport(
                in: documentAttachments,
                serviceCallID: call.id,
                invoiceID: invoiceID,
                estimateID: estimateID
            ) {
                reusable.replaceGeneratedFile(
                    displayName: url.lastPathComponent,
                    localFilePath: url.path,
                    contentType: "application/pdf",
                    fileSizeBytes: data.count,
                    caption: caption
                )
                reusable.customerEquipmentID = call.customerEquipmentID
                attachment = reusable
            } else {
                let generated = ServiceDocumentAttachment(
                    customer: call.customer,
                    serviceCallID: call.id,
                    customerEquipmentID: call.customerEquipmentID,
                    invoiceID: invoiceID,
                    estimateID: estimateID,
                    kind: .serviceReport,
                    displayName: url.lastPathComponent,
                    caption: caption,
                    localFilePath: url.path,
                    contentType: "application/pdf",
                    fileSizeBytes: data.count
                )
                modelContext.insert(generated)
                attachment = generated
            }

            try modelContext.save()
            AutomaticGoogleDriveArchive.shared.wakeAfterSave(attachment, context: modelContext)
            syncGeneratedOnsiteReportToCompanyStorage(attachment, data: data) {
                try validateDocumentAccess(call: call, document: nil, includesFinancials: includesFinancials)
            }
            try QuickBooksInvoiceAttachmentSync.syncPendingServiceReports(
                estimates: estimates,
                invoices: invoices,
                serviceCalls: serviceCalls,
                payments: payments,
                attachments: documentAttachments + [attachment],
                modelContext: modelContext
            )
            let completionNote = call.documentationCompletionBlockedMessage.map { " \($0)" } ?? ""
            if invoice?.quickBooksID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                documentExportMessage = "Onsite report generated and queued for QuickBooks invoice attachment.\(completionNote)"
            } else if call.linkedInvoiceID == nil && call.canCreateInvoiceDocument {
                documentExportMessage = "Onsite report generated and saved to this job. Create the invoice from this job to carry the report into billing.\(completionNote)"
            } else {
                documentExportMessage = "Onsite report generated and saved to this job.\(completionNote)"
            }
        } catch {
            documentExportMessage = "Onsite report generated, but could not save it as a job attachment: \(error.localizedDescription)"
        }
    }

    private func syncGeneratedOnsiteReportToCompanyStorage(
        _ attachment: ServiceDocumentAttachment, data: Data,
        validateAccess: @escaping @MainActor () throws -> Void
    ) {
        syncGeneratedDocumentToCompanyStorage(attachment, data: data,
            failurePrefix: "Onsite report saved locally, but company storage upload failed", validateAccess: validateAccess)
    }

    private func attachments(for call: ServiceCall) -> [ServiceDocumentAttachment] {
        documentAttachments.filter { $0.serviceCallID == call.id }
    }

    private func reportEvidenceAttachments(for call: ServiceCall) -> [ServiceDocumentAttachment] {
        CustomerDocumentExporter.reportEvidenceAttachments(for: documentAttachments, serviceCall: call)
    }

    private func generateEstimateDocument(for call: ServiceCall) async {
        guard let request = documentExportLifetime.begin() else { return }
        defer { documentExportLifetime.finish(request) }
        do {
            try validateDocumentWorkspace(request: request)
            guard isCurrentRecord(call), let customer = call.customer, isCurrentRecord(customer),
                  let estimate = estimate(for: call), isCurrentRecord(estimate), estimate.customer === customer else {
                throw GmailDraftError.businessChanged
            }
            let originalEstimateLink = call.linkedEstimateID
            let result = try await exportingCustomerDocument(
                request: request, customerID: customer.id, serviceCallID: call.id,
                invoiceID: nil, estimateID: estimate.id,
                membershipIsIntact: {
                    isCurrentRecord(call) && isCurrentRecord(estimate) && isCurrentRecord(customer) &&
                    call.linkedEstimateID == originalEstimateLink
                },
                validateAccess: { census in
                    try validateDocumentAccess(call: call, document: .estimate(estimate), includesFinancials: false,
                        priorCensus: census)
                }
            ) { authorize in
                try await CustomerDocumentExporter.exportEstimateOffMainActor(
                    estimate, serviceCall: call, attachments: documentAttachments,
                    equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls, authorize: authorize)
            }
            try result.validateCurrent()
            let data = try await result.readData()
            try result.validateCurrent()
            generatedCustomerDocumentURL = result.url
            persistGeneratedBillingDocument(
                result.url, data: data, customer: customer, serviceCallID: call.id, invoiceID: nil,
                estimateID: estimate.id, kind: .estimateSupport, caption: "Generated estimate PDF",
                successMessage: "Estimate PDF generated and saved to this job.",
                validateUploadAccess: {
                    try validateDocumentAccess(call: call, document: .estimate(estimate), includesFinancials: false)
                })
        } catch {
            guard (try? documentExportLifetime.check(request)) != nil else { return }
            documentExportMessage = "Could not generate estimate PDF: \(error.localizedDescription)"
        }
    }

    private func generateInvoiceDocument(_ invoice: Invoice) async {
        guard let request = documentExportLifetime.begin() else { return }
        defer { documentExportLifetime.finish(request) }
        do {
            try validateDocumentWorkspace(request: request)
            guard isCurrentRecord(invoice), let customer = invoice.customer, isCurrentRecord(customer) else {
                throw GmailDraftError.businessChanged
            }
            let linkedCall = serviceCall(for: invoice)
            let invoicePayments = payments(for: invoice)
            let documentLabel = CustomerDocumentExporter.invoiceDocumentLabel(for: invoice, payments: invoicePayments)
            let documentCaption = CustomerDocumentExporter.invoiceDocumentCaption(for: invoice, payments: invoicePayments)
            let result = try await exportingCustomerDocument(
                request: request, customerID: customer.id, serviceCallID: linkedCall?.id,
                invoiceID: invoice.id, estimateID: nil,
                membershipIsIntact: {
                    isCurrentRecord(invoice) && isCurrentRecord(customer) &&
                    (linkedCall.map { isCurrentRecord($0) } ?? true)
                },
                validateAccess: { census in
                    try validateDocumentAccess(call: linkedCall, document: .invoice(invoice), includesFinancials: true,
                        priorCensus: census)
                }
            ) { authorize in
                try await CustomerDocumentExporter.exportInvoiceOffMainActor(
                    invoice, serviceCall: linkedCall, payments: invoicePayments, attachments: documentAttachments,
                    equipmentProfiles: equipmentProfiles, serviceCalls: serviceCalls, authorize: authorize)
            }
            try result.validateCurrent()
            let data = try await result.readData()
            try result.validateCurrent()
            generatedCustomerDocumentURL = result.url
            persistGeneratedBillingDocument(
                result.url, data: data, customer: customer, serviceCallID: linkedCall?.id, invoiceID: invoice.id,
                estimateID: nil, kind: .invoiceSupport,
                caption: documentCaption,
                successMessage: "\(documentLabel) PDF generated and saved to this job.",
                validateUploadAccess: {
                    try validateDocumentAccess(call: linkedCall, document: .invoice(invoice), includesFinancials: true)
                })
        } catch {
            guard (try? documentExportLifetime.check(request)) != nil else { return }
            documentExportMessage = "Could not generate invoice PDF: \(error.localizedDescription)"
        }
    }

    private func persistGeneratedBillingDocument(
        _ url: URL,
        data: Data,
        customer: Customer,
        serviceCallID: UUID?,
        invoiceID: UUID?,
        estimateID: UUID?,
        kind: ServiceDocumentAttachmentKind,
        caption: String,
        successMessage: String,
        validateUploadAccess: @escaping @MainActor () throws -> Void
    ) {
        do {
            let equipmentID = serviceCallID.flatMap { id in serviceCalls.first { $0.id == id }?.customerEquipmentID }
            let attachment: ServiceDocumentAttachment
            if let reusable = ServiceDocumentAttachment.reusableGeneratedBillingDocument(
                in: documentAttachments,
                kind: kind,
                serviceCallID: serviceCallID,
                invoiceID: invoiceID,
                estimateID: estimateID
            ) {
                reusable.replaceGeneratedFile(
                    displayName: url.lastPathComponent,
                    localFilePath: url.path,
                    contentType: "application/pdf",
                    fileSizeBytes: data.count,
                    caption: caption
                )
                reusable.customerEquipmentID = equipmentID
                attachment = reusable
            } else {
                let generated = ServiceDocumentAttachment(
                    customer: customer,
                    serviceCallID: serviceCallID,
                    customerEquipmentID: equipmentID,
                    invoiceID: invoiceID,
                    estimateID: estimateID,
                    kind: kind,
                    displayName: url.lastPathComponent,
                    caption: caption,
                    localFilePath: url.path,
                    contentType: "application/pdf",
                    fileSizeBytes: data.count
                )
                modelContext.insert(generated)
                attachment = generated
            }
            try modelContext.save()
            AutomaticGoogleDriveArchive.shared.wakeAfterSave(attachment, context: modelContext)
            syncGeneratedBillingDocumentToCompanyStorage(attachment, data: data, validateAccess: validateUploadAccess)
            try QuickBooksInvoiceAttachmentSync.syncPendingServiceReports(
                estimates: estimates,
                invoices: invoices,
                serviceCalls: serviceCalls,
                payments: payments,
                attachments: documentAttachments + [attachment],
                modelContext: modelContext
            )
            documentExportMessage = successMessage
        } catch {
            documentExportMessage = "\(successMessage) Company document history was not updated: \(error.localizedDescription)"
        }
    }

    private func syncGeneratedBillingDocumentToCompanyStorage(
        _ attachment: ServiceDocumentAttachment, data: Data,
        validateAccess: @escaping @MainActor () throws -> Void
    ) {
        syncGeneratedDocumentToCompanyStorage(attachment, data: data,
            failurePrefix: "Billing PDF saved locally, but company storage upload failed", validateAccess: validateAccess)
    }

    /// Own document/history saves have finished. This upload binds only their
    /// resulting attachment and current authority, never the pre-save source
    /// fingerprint or a provider session captured later inside the Task.
    private func syncGeneratedDocumentToCompanyStorage(
        _ attachment: ServiceDocumentAttachment, data: Data, failurePrefix: String,
        validateAccess: @escaping @MainActor () throws -> Void
    ) {
        guard GunnAireBackendService.isConfigured,
              GunnAireCloudKit.usesTestDatabase ||
                CompanyWorkspaceAccessController.shared.authorizedContainer === modelContext.container,
              isCurrentRecord(attachment), let customer = attachment.customer,
              isCurrentRecord(customer) else { return }
        let context = modelContext
        let email = AppAccess.normalizedEmail(currentUserEmail)
        let identifier = attachment.id, persistentID = attachment.persistentModelID
        let filename = attachment.displayName, path = attachment.localFilePath
        let contentType = attachment.contentType, kind = attachment.kindRaw
        let caption = attachment.caption, byteCount = attachment.fileSizeBytes
        let createdAt = attachment.createdAt
        let serviceCallID = attachment.serviceCallID, invoiceID = attachment.invoiceID
        let estimateID = attachment.estimateID, maintenanceContractID = attachment.maintenanceContractID
        let equipmentID = attachment.customerEquipmentID
        let equipmentName = attachment.linkedEquipment(in: equipmentProfiles, serviceCalls: serviceCalls)?.displayName
        let customerName = customer.name
        let check = { @MainActor in
            try Task.checkCancellation()
            guard modelContext === context,
                  GunnAireCloudKit.usesTestDatabase ||
                    CompanyWorkspaceAccessController.shared.authorizedContainer === context.container,
                  AppAccess.normalizedEmail(currentUserEmail) == email,
                  isCurrentRecord(attachment), isCurrentRecord(customer), attachment.customer === customer,
                  attachment.persistentModelID == persistentID, attachment.id == identifier,
                  attachment.displayName == filename, attachment.localFilePath == path,
                  attachment.contentType == contentType, attachment.kindRaw == kind,
                  attachment.caption == caption, attachment.fileSizeBytes == byteCount,
                  attachment.createdAt == createdAt, attachment.serviceCallID == serviceCallID,
                  attachment.invoiceID == invoiceID, attachment.estimateID == estimateID,
                  attachment.maintenanceContractID == maintenanceContractID,
                  attachment.customerEquipmentID == equipmentID, customer.name == customerName else {
                throw GmailDraftError.businessChanged
            }
            let currentUsers = try context.fetch(FetchDescriptor<AppUser>())
            guard AppAccess.canAccessSidebarItem(.onsiteDocumentation, email: currentUserEmail, users: currentUsers) else {
                throw GmailComposeError.access
            }
            try validateAccess()
        }
        let operation: WorkspaceProviderOperation
        do {
            try check()
            operation = try WorkspaceProviderOperation.capture {
                do { try check(); return true } catch { return false }
            }
        } catch { return }
        Task { @MainActor in
            do {
                try operation.check()
                let response = try await GunnAireBackendService.uploadDocument(
                    operationID: try attachment.retainedCompanyUploadOperationID(),
                    data: data, filename: filename, contentType: contentType, kind: kind,
                    serviceCallID: serviceCallID, invoiceID: invoiceID, estimateID: estimateID,
                    maintenanceContractID: maintenanceContractID, customerEquipmentID: equipmentID,
                    equipmentName: equipmentName, customerName: customerName, originatingOperation: operation)
                try operation.check()
                try check()
                attachment.markSharedCompanyStored(id: response.id)
                try context.save()
            } catch {
                guard (try? operation.check()) != nil, (try? check()) != nil else { return }
                attachment.markSharedCompanyUploadFailed(error.localizedDescription)
                try? context.save()
                documentExportMessage = "\(failurePrefix): \(error.localizedDescription)"
            }
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// One upload retains the authority and exact saved output that initiated it.
/// Construct this before scheduling a Task; later work never captures a new login.
@MainActor
final class CustomerDocumentUpload {
    nonisolated struct Payload: Sendable {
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
        let equipmentName: String?
        let customerName: String
    }

    nonisolated private struct Metadata: Equatable, Sendable {
        let id: UUID
        let filename: String
        let path: String
        let contentType: String
        let kind: String
        let caption: String?
        let byteCount: Int
        let createdAt: Date
        let serviceCallID: UUID?
        let invoiceID: UUID?
        let estimateID: UUID?
        let maintenanceContractID: UUID?
        let equipmentID: UUID?
        let backendID: String?
        let syncStatus: String?
        let syncDetail: String?

        @MainActor init(_ attachment: ServiceDocumentAttachment) {
            id = attachment.id
            filename = attachment.displayName
            path = attachment.localFilePath
            contentType = attachment.contentType
            kind = attachment.kindRaw
            caption = attachment.caption
            byteCount = attachment.fileSizeBytes
            createdAt = attachment.createdAt
            serviceCallID = attachment.serviceCallID
            invoiceID = attachment.invoiceID
            estimateID = attachment.estimateID
            maintenanceContractID = attachment.maintenanceContractID
            equipmentID = attachment.customerEquipmentID
            backendID = attachment.backendDocumentID
            syncStatus = attachment.sharedCompanySyncStatus
            syncDetail = attachment.sharedCompanySyncDetail
        }
    }

    typealias Upload = @MainActor (Payload, WorkspaceProviderOperation) async throws -> String
    private let payload: Payload
    private let attachment: ServiceDocumentAttachment
    private let context: ModelContext
    private let operation: WorkspaceProviderOperation
    private let validateCurrent: @MainActor () throws -> Void
    private let validateAuthority: @MainActor () throws -> Void

    init(attachment: ServiceDocumentAttachment, customer: Customer, context: ModelContext,
         data: Data, equipmentName: String? = nil, operation originalOperation: WorkspaceProviderOperation? = nil,
         validateAccess: @escaping @MainActor () throws -> Void) throws {
        try Task.checkCancellation()
        try validateAccess()
        let original = try originalOperation ?? WorkspaceProviderOperation.capture { true }
        try original.check()
        guard Self.isCurrentRecord(attachment, in: context), Self.isCurrentRecord(customer, in: context),
              attachment.customer === customer else { throw GmailDraftError.businessChanged }
        let metadata = Metadata(attachment)
        let attachmentID = attachment.persistentModelID
        let customerID = customer.id, customerPersistentID = customer.persistentModelID
        let customerName = customer.name
        guard metadata.byteCount == data.count else { throw GmailDraftError.businessChanged }
        let check = { @MainActor in
            try Task.checkCancellation()
            try original.check()
            try validateAccess()
            guard Self.isCurrentRecord(attachment, in: context), Self.isCurrentRecord(customer, in: context),
                  attachment.persistentModelID == attachmentID,
                  customer.persistentModelID == customerPersistentID, customer.id == customerID,
                  attachment.customer === customer, customer.name == customerName,
                  Metadata(attachment) == metadata else { throw GmailDraftError.businessChanged }
        }
        try check()
        self.attachment = attachment
        self.context = context
        payload = Payload(operationID: try attachment.retainedCompanyUploadOperationID(), data: data, filename: metadata.filename, contentType: metadata.contentType,
            kind: metadata.kind, serviceCallID: metadata.serviceCallID, invoiceID: metadata.invoiceID,
            estimateID: metadata.estimateID, maintenanceContractID: metadata.maintenanceContractID,
            customerEquipmentID: metadata.equipmentID, equipmentName: equipmentName, customerName: customerName)
        validateCurrent = check
        validateAuthority = {
            try Task.checkCancellation()
            try original.check()
            try validateAccess()
        }
        operation = WorkspaceProviderOperation(parent: original) {
            do { try check(); return true } catch { return false }
        }
    }

    static func isCurrentRecord<T: PersistentModel>(_ model: T?, in context: ModelContext) -> Bool {
        guard let model, model.modelContext === context, !model.isDeleted,
              let registered: T = context.registeredModel(for: model.persistentModelID) else { return false }
        return registered === model
    }

    func perform(upload: Upload? = nil, onFailure: @escaping @MainActor (String) -> Void) async {
        let identifier: String
        do {
            try validateCurrent()
            try operation.check()
            identifier = try await (upload ?? Self.upload)(payload, operation)
            try validateCurrent()
            try operation.check()
        } catch {
            guard (try? validateCurrent()) != nil, (try? operation.check()) != nil else { return }
            attachment.markSharedCompanyUploadFailed(error.localizedDescription)
            try? context.save()
            guard (try? validateAuthority()) != nil else { return }
            onFailure("Upload failed: \(error.localizedDescription)")
            return
        }
        // Do not recheck the old metadata after this intentional state change or
        // turn a failed local save into a false claim that the upload failed.
        attachment.markSharedCompanyStored(id: identifier)
        do { try context.save() }
        catch {
            guard (try? validateAuthority()) != nil else { return }
            onFailure("Upload completed, but its local confirmation could not be saved: \(error.localizedDescription)")
        }
    }

    private static func upload(_ payload: Payload, operation: WorkspaceProviderOperation) async throws -> String {
        let response = try await GunnAireBackendService.uploadDocument(
            operationID: payload.operationID,
            data: payload.data, filename: payload.filename, contentType: payload.contentType, kind: payload.kind,
            serviceCallID: payload.serviceCallID, invoiceID: payload.invoiceID, estimateID: payload.estimateID,
            maintenanceContractID: payload.maintenanceContractID, customerEquipmentID: payload.customerEquipmentID,
            equipmentName: payload.equipmentName, customerName: payload.customerName, originatingOperation: operation)
        return response.id
    }
}

enum CustomerProfileWorkspace: String, CaseIterable, Identifiable {
    case overview
    case systems
    case files
    case history

    var id: String { rawValue }

    var label: String {
        switch self {
        case .overview: "Overview"
        case .systems: "Systems"
        case .files: "Files"
        case .history: "History"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: "person.crop.rectangle"
        case .systems: "wrench.and.screwdriver"
        case .files: "folder"
        case .history: "clock.arrow.circlepath"
        }
    }

    var guidance: String {
        switch self {
        case .overview:
            "Maintain contact and consent details, review account health, and resolve open balances."
        case .systems:
            "Maintain installed equipment, warranty context, service trends, and maintenance agreements."
        case .files:
            "Capture and review customer, equipment, service, estimate, invoice, and receipt files."
        case .history:
            "Review recent jobs and the customer-facing email and document delivery trail."
        }
    }
}

private struct CustomerEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ServiceCall.scheduledDate, order: .reverse) private var serviceCalls: [ServiceCall]
    @Query(sort: \Invoice.createdAt, order: .reverse) private var invoices: [Invoice]
    @Query(sort: \Estimate.createdAt, order: .reverse) private var estimates: [Estimate]
    @Query(sort: \Payment.date, order: .reverse) private var payments: [Payment]
    @Query(sort: \RecurringMaintenanceContract.nextDate, order: .forward) private var recurringContracts: [RecurringMaintenanceContract]
    @Query(sort: \TimeEntry.clockIn, order: .reverse) private var timeEntries: [TimeEntry]
    @Query(sort: \AppUser.email, order: .forward) private var users: [AppUser]
    @Query(sort: \Technician.name, order: .forward) private var technicians: [Technician]
    @Query(sort: \ServiceDocumentAttachment.createdAt, order: .reverse) private var documentAttachments: [ServiceDocumentAttachment]
    @Query(sort: \CustomerEquipment.name, order: .forward) private var equipmentProfiles: [CustomerEquipment]
    @Query(sort: \CustomerCommunication.createdAt, order: .reverse) private var customerCommunications: [CustomerCommunication]
    @Query(sort: \CustomerServiceLocation.name, order: .forward) private var serviceLocations: [CustomerServiceLocation]
    @Query(sort: \Item.name, order: .forward) private var items: [Item]
    @Query(sort: \CustomerOperationalAlert.createdAt, order: .reverse) private var operationalAlerts: [CustomerOperationalAlert]
    @Query(sort: \BusinessTask.dueAt, order: .forward) private var businessTasks: [BusinessTask]
    @Query(sort: \BusinessTaskEvent.occurredAt, order: .reverse) private var businessTaskEvents: [BusinessTaskEvent]

    let customer: Customer

    @State private var name: String
    @State private var address: String
    @State private var email: String
    @State private var phone: String
    @State private var allowsTransactionalEmail: Bool
    @State private var allowsServiceText: Bool
    @State private var allowsMarketing: Bool
    @State private var preferredContactMethod: CustomerContactMethod
    @State private var showingMaintenanceAgreementOffer = false
    @State private var maintenanceAgreementPendingRenewal: RecurringMaintenanceContract?
    @State private var selectedMaintenanceAgreementForApproval: RecurringMaintenanceContract?
    @State private var maintenanceAgreementPendingCancellation: RecurringMaintenanceContract?
    @State private var maintenanceAgreementCancellationReason = ""
    @State private var customerActionMessage: String?
    @State private var serviceLocationNeedingChoice: CustomerServiceLocation?
    @State private var customerSaveFailure: String?
    @State private var isSyncingCustomer = false
    @State private var customerPublicationOwner: CustomerPublicationWorkflow?
    @State private var showingDeleteConfirmation = false
    @State private var equipmentPendingDeletion: CustomerEquipment?
    @State private var showingCustomerFileImporter = false
    @State private var showingCustomerCamera = false
    @State private var customerAttachmentKind: ServiceDocumentAttachmentKind = .customerDocument
    @State private var forcedCustomerAttachmentKind: ServiceDocumentAttachmentKind?
    @State private var customerAttachmentCaption = ""
    @State private var selectedCustomerAttachmentEquipmentID: UUID?
    @State private var customerAttachmentMessage: String?
    @State private var customerCommunicationReviewMessage: String?
    @State private var showsAllCustomerCommunications = false
    @State private var customerAttachmentSearchText = ""
    @State private var customerAttachmentPreviewURL: URL?
    @State private var sharedCustomerDocuments: [BackendDocumentRecord] = []
    @State private var sharedCustomerDocumentsMessage: String?
    @State private var isLoadingSharedCustomerDocuments = false
    @State private var downloadingSharedDocumentID: String?
    @State private var editingEquipmentID: UUID?
    @State private var isEquipmentEditorPresented = false
    @State private var newEquipmentType: HVACEquipmentType = .splitSystemAC
    @State private var newEquipmentName = ""
    @State private var newEquipmentManufacturer = ""
    @State private var newEquipmentModel = ""
    @State private var newEquipmentSerial = ""
    @State private var newEquipmentLocation = ""
    @State private var newEquipmentFilterSize = ""
    @State private var newEquipmentNotes = ""
    @State private var equipmentLookupText = ""
    @State private var equipmentLookupMessage: String?
    @State private var locatedEquipmentID: UUID?
    @State private var showingEquipmentScanner = false
    @State private var showingEquipmentNameplateCapture = false
    @State private var equipmentAssetLabel: CustomerEquipment?
    @State private var warrantyClaimsEquipment: CustomerEquipment?
    @State private var expandedEquipmentEvidenceIDs: Set<UUID> = []
    @State private var includeNewEquipmentInstallDate = false
    @State private var newEquipmentInstallDate = Date()
    @State private var includeNewEquipmentWarranty = false
    @State private var newEquipmentWarranty = Date()
    @State private var selectedWorkspace: CustomerProfileWorkspace = .overview
    @State private var editingServiceLocationID: UUID?
    @State private var newServiceLocationName = ""
    @State private var newServiceLocationAddress = ""
    @State private var newServiceLocationContactName = ""
    @State private var newServiceLocationContactPhone = ""
    @State private var newServiceLocationAccessNotes = ""
    @State private var newServiceLocationIsPrimary = false
    @State private var selectedEquipmentServiceLocationID: UUID?
    @State private var showingOperationalAlerts = false
    @State private var showingBusinessTasks = false

    private var customerServiceCalls: [ServiceCall] {
        serviceCalls.filter { $0.customer.id == customer.id }
    }

    private var recentCustomerServiceCalls: [ServiceCall] {
        Array(customerServiceCalls.prefix(5))
    }

    private var customerAttachments: [ServiceDocumentAttachment] {
        documentAttachments.filter { $0.customer?.id == customer.id }
    }

    private var visibleCustomerAttachments: [ServiceDocumentAttachment] {
        ServiceDocumentAttachment.visibleCustomerProfileAttachments(
            in: customerAttachments,
            canViewFinancials: canViewFinancials
        )
    }

    private var filteredCustomerAttachments: [ServiceDocumentAttachment] {
        let query = customerAttachmentSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return visibleCustomerAttachments }
        return visibleCustomerAttachments.filter {
            $0.matchesCustomerProfileSearch(
                query,
                serviceCalls: serviceCalls,
                invoices: invoices,
                estimates: estimates,
                equipmentProfiles: equipmentProfiles,
                canViewFinancials: canViewFinancials
            )
        }
    }

    private var generatedServiceReportAttachments: [ServiceDocumentAttachment] {
        customerLevelFilteredAttachments.filter { $0.kind.customerProfileGroupTitle == "Service Reports" }
    }

    private var customerPhotoAttachments: [ServiceDocumentAttachment] {
        customerLevelFilteredAttachments.filter { $0.kind.customerProfileGroupTitle == "Photos" }
    }

    private var estimateDocumentAttachments: [ServiceDocumentAttachment] {
        customerLevelFilteredAttachments.filter { $0.kind.customerProfileGroupTitle == "Estimate Documents" }
    }

    private var invoiceDocumentAttachments: [ServiceDocumentAttachment] {
        customerLevelFilteredAttachments.filter { $0.kind.customerProfileGroupTitle == "Invoice Documents" }
    }

    private var receiptDocumentAttachments: [ServiceDocumentAttachment] {
        customerLevelFilteredAttachments.filter { $0.kind.customerProfileGroupTitle == "Receipts & Bills" }
    }

    private var maintenanceAgreementDocumentAttachments: [ServiceDocumentAttachment] {
        customerLevelFilteredAttachments.filter { $0.kind.customerProfileGroupTitle == "Maintenance Agreements" }
    }

    private var generalCustomerAttachments: [ServiceDocumentAttachment] {
        customerLevelFilteredAttachments.filter { attachment in
            attachment.kind.customerProfileGroupTitle == "Customer Files" && !attachment.isGeneratedAccountStatement
        }
    }

    private var accountStatementAttachments: [ServiceDocumentAttachment] {
        customerLevelFilteredAttachments.filter {
            $0.isGeneratedAccountStatement
        }
    }

    private var customerLevelFilteredAttachments: [ServiceDocumentAttachment] {
        ServiceDocumentAttachment.customerLevelAttachments(
            in: filteredCustomerAttachments,
            equipmentProfiles: customerEquipmentProfiles,
            serviceCalls: customerServiceCalls
        )
    }

    private var equipmentAttachmentGroups: [EquipmentAttachmentGroup] {
        ServiceDocumentAttachment.groupedEquipmentAttachments(
            equipmentProfiles: customerEquipmentProfiles,
            attachments: filteredCustomerAttachments,
            serviceCalls: customerServiceCalls
        )
    }

    private var customerEquipmentProfiles: [CustomerEquipment] {
        equipmentProfiles.filter { $0.customer?.id == customer.id }
    }

    private var orderedCustomerEquipmentProfiles: [CustomerEquipment] {
        customerEquipmentProfiles.sorted { lhs, rhs in
            let lhsIsLocated = lhs.id == locatedEquipmentID
            let rhsIsLocated = rhs.id == locatedEquipmentID
            if lhsIsLocated != rhsIsLocated { return lhsIsLocated }
            if lhs.isActive != rhs.isActive { return lhs.isActive }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private var customerServiceLocations: [CustomerServiceLocation] {
        CustomerServiceLocationPolicy.locations(
            for: customer.id,
            in: serviceLocations,
            includeInactive: true
        )
    }

    private var activeCustomerServiceLocations: [CustomerServiceLocation] {
        customerServiceLocations.filter(\.isActive)
    }

    private var customerCommunicationsForCustomer: [CustomerCommunication] {
        customerCommunications.filter { $0.customer.id == customer.id }
    }

    private func equipmentFileSummary(for equipment: CustomerEquipment) -> String? {
        let attachments = ServiceDocumentAttachment.equipmentAttachments(
            for: equipment,
            in: visibleCustomerAttachments,
            serviceCalls: customerServiceCalls
        )
        guard !attachments.isEmpty else { return nil }
        return EquipmentAttachmentGroup(equipment: equipment, attachments: attachments).summary
    }

    private var matchingSharedCustomerDocuments: [BackendDocumentRecord] {
        let customerName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !customerName.isEmpty else { return [] }
        let query = customerAttachmentSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sharedCustomerDocuments.filter { document in
            document.matchesCustomerName(customerName) &&
                document.matchesCustomerDocumentSearch(query)
        }
    }

    private var customerEquipmentDropdownOptions: [SearchableDropdownOption] {
        customerEquipmentProfiles
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            .map { equipment in
                SearchableDropdownOption(
                    id: equipment.id.uuidString,
                    title: equipment.name,
                    subtitle: equipment.displayName == equipment.name ? nil : equipment.displayName
                )
            }
    }

    private var selectedCustomerAttachmentEquipmentDropdownID: Binding<String?> {
        Binding(
            get: { selectedCustomerAttachmentEquipmentID?.uuidString },
            set: { selectedCustomerAttachmentEquipmentID = $0.flatMap(UUID.init(uuidString:)) }
        )
    }

    private var openCustomerInvoiceBalances: [(invoice: Invoice, balance: Double)] {
        BillingMilestoneReconciliation.project(invoices, payments: payments).activeInvoices.filter {
            $0.customer.id == customer.id
        }
        .compactMap { invoice in
            let balance = CustomerIntelligence.outstandingBalance(for: invoice, payments: payments)
            guard balance > 0 else { return nil }
            return (invoice, balance)
        }
    }

    private var customerAccountStatementSnapshot: CustomerAccountStatementSnapshot {
        CustomerDocumentExporter.accountStatementSnapshot(
            for: customer,
            invoices: invoices,
            payments: payments
        )
    }

    private var customerSnapshot: CustomerIntelligenceSnapshot {
        CustomerIntelligence.snapshot(
            for: customer,
            serviceCalls: serviceCalls,
            invoices: invoices,
            estimates: estimates,
            payments: payments,
            contracts: recurringContracts
        )
    }

    private var isCustomerAttachmentPreviewPresented: Binding<Bool> {
        Binding(
            get: { customerAttachmentPreviewURL != nil },
            set: { isPresented in
                if !isPresented {
                    customerAttachmentPreviewURL = nil
                }
            }
        )
    }

    private var canViewFinancials: Bool {
        AppAccess.canViewBillingFinancialDetails(
            email: AppIdentity.currentEmail,
            users: users
        )
    }

    private var currentEmail: String? {
        AppIdentity.currentEmail
    }

    private var canEditCustomerRecords: Bool {
        AppAccess.canManageCustomerRecords(email: currentEmail, users: users)
    }

    private var canDeleteCustomerRecords: Bool {
        AppAccess.canDeleteCustomerRecords(email: currentEmail, users: users)
    }

    private var canSyncCustomerRecords: Bool {
        AppAccess.canSyncCustomerRecordsWithAccounting(email: currentEmail, users: users)
    }

    private var customerAccountStatementSection: some View {
        let statement = customerAccountStatementSnapshot
        return Section("Account Statement") {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(statement.exportBlockingMessage == nil
                         ? statement.totalBalance.formatted(.currency(code: "USD")) : "Review needed")
                        .font(.title3.weight(.semibold))
                    Text(statement.exportBlockingMessage == nil
                         ? "\(statement.openInvoiceCount) open invoice\(statement.openInvoiceCount == 1 ? "" : "s")"
                         : "Reconciliation required")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "doc.text")
                    .foregroundStyle(Color.brandGold)
                    .accessibilityHidden(true)
            }

            if statement.exportBlockingMessage == nil {
                Text(statement.agingSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(statement.exportBlockingMessage ?? statement.balanceSourceSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("CustomerAccountStatementSource")

            if statement.exportBlockingMessage != nil {
                Button {
                    GunnAireAppIntentRouter.store(.invoices)
                    dismiss()
                } label: {
                    Label("Review Invoices", systemImage: "doc.text.magnifyingglass")
                }
                .accessibilityIdentifier("ReviewCustomerStatementInvoices")
            }

            ViewThatFits(in: .horizontal) {
                HStack {
                    accountStatementPreviewButton
                    accountStatementEmailButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    accountStatementPreviewButton
                    accountStatementEmailButton
                }
            }

            if customer.email?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                Label("Add a customer email before emailing the statement.", systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if !customer.allowsTransactionalEmail {
                Label("Service and billing email is disabled in Contact Preferences.", systemImage: "envelope.badge.shield.half.filled")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var accountStatementPreviewButton: some View {
        Button {
            generateCustomerAccountStatement(emailAfterGeneration: false)
        } label: {
            Label("Generate & Preview", systemImage: "doc.text.magnifyingglass")
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.brandGold)
        .foregroundStyle(Color.primaryBlack)
        .disabled(customerAccountStatementSnapshot.exportBlockingMessage != nil)
        .accessibilityIdentifier("GenerateCustomerAccountStatement")
    }

    private var accountStatementEmailButton: some View {
        Button {
            generateCustomerAccountStatement(emailAfterGeneration: true)
        } label: {
            Label("Email Statement", systemImage: "envelope")
        }
        .buttonStyle(.bordered)
        .disabled(!canEmailCustomerAccountStatement)
        .accessibilityIdentifier("EmailCustomerAccountStatement")
    }

    private var canEmailCustomerAccountStatement: Bool {
        customerAccountStatementSnapshot.exportBlockingMessage == nil &&
            customer.email?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false &&
            customer.allowsTransactionalEmail &&
            invoices.contains { $0.customer.id == customer.id }
    }

    private var activeCustomerOperationalAlerts: [CustomerOperationalAlert] {
        CustomerOperationalAlertPolicy.allAlerts(
            customerID: customer.id,
            in: operationalAlerts
        ).filter(\.isActive)
    }

    private var canManageOperationalAlerts: Bool {
        CustomerOperationalAlertKind.allCases.contains { kind in
            AppAccess.canPerformCustomerOperationalAlertAction(
                .create,
                kind: kind,
                email: currentEmail,
                users: users
            )
        }
    }

    private var visibleCustomerBusinessTasks: [BusinessTask] {
        let visibleCallIDs = AppAccess.visibleServiceCallIDs(
            email: currentEmail,
            users: users,
            serviceCalls: serviceCalls,
            technicians: technicians
        )
        return BusinessTaskPolicy.visibleTasks(
            from: businessTasks,
            email: currentEmail,
            users: users,
            visibleServiceCallIDs: visibleCallIDs
        ).filter { $0.customerID == customer.id }
    }

    private var openCustomerBusinessTasks: [BusinessTask] {
        visibleCustomerBusinessTasks.filter(\.isOpen)
    }

    @ViewBuilder
    private var customerTeamTaskSection: some View {
        Section("Team Tasks") {
            if openCustomerBusinessTasks.isEmpty {
                Label("No open customer tasks", systemImage: "checkmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(openCustomerBusinessTasks.prefix(3)) { task in
                    BusinessTaskCompactRow(task: task)
                }
                if openCustomerBusinessTasks.count > 3 {
                    Text("+ \(openCustomerBusinessTasks.count - 3) more open task\(openCustomerBusinessTasks.count - 3 == 1 ? "" : "s")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                showingBusinessTasks = true
            } label: {
                Label("Manage Team Tasks", systemImage: "checklist")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("ManageCustomerBusinessTasks")
        }
    }

    private var customerFileImporterContentTypes: [UTType] {
        forcedCustomerAttachmentKind == .customerProfilePhoto
            ? [.image]
            : [.image, .pdf, .plainText, .data]
    }

    init(customer: Customer) {
        self.customer = customer
        _name = State(initialValue: customer.name)
        _address = State(initialValue: customer.address ?? "")
        _email = State(initialValue: customer.email ?? "")
        _phone = State(initialValue: customer.phone ?? "")
        _allowsTransactionalEmail = State(initialValue: customer.allowsTransactionalEmail)
        _allowsServiceText = State(initialValue: customer.allowsServiceText)
        _allowsMarketing = State(initialValue: customer.allowsMarketing)
        _preferredContactMethod = State(initialValue: customer.preferredContactMethod)
    }

    private var customerHealthTint: Color {
        switch customerSnapshot.healthScore {
        case 85...100:
            return .green
        case 70..<85:
            return Color.brandGold
        case 50..<70:
            return .orange
        default:
            return .red
        }
    }

    private var customerHealthIcon: String {
        if customerSnapshot.overdueInvoiceCount > 0 {
            return "creditcard.trianglebadge.exclamationmark"
        }
        if customerSnapshot.syncAttentionCount > 0 {
            return "arrow.triangle.2.circlepath.circle"
        }
        if customerSnapshot.readyToBillCount > 0 {
            return "doc.badge.plus"
        }
        if customerSnapshot.followUpCount > 0 {
            return "arrow.uturn.forward.circle"
        }
        return customerSnapshot.healthScore >= 70 ? "checkmark.seal" : "exclamationmark.triangle"
    }

    private var shouldShowExternalAccountAction: Bool {
        switch customerSnapshot.primaryAction {
        case .completeProfile, .openCustomer:
            return false
        default:
            return true
        }
    }

    var body: some View {
        Form {
                Section("Customer Workspace") {
                    Picker("Workspace", selection: $selectedWorkspace) {
                        ForEach(CustomerProfileWorkspace.allCases) { workspace in
                            Text(workspace.label).tag(workspace)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("CustomerProfileWorkspacePicker")

                    Label(selectedWorkspace.guidance, systemImage: selectedWorkspace.systemImage)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !canEditCustomerRecords {
                        Label("Read-only customer record for this account role.", systemImage: "lock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("CustomerRecordReadOnlyNotice")
                    }
                }

                if selectedWorkspace == .overview {
                Section("Profile Photo") {
                    if let profilePhoto = ServiceDocumentAttachment.primaryCustomerPhoto(for: customer, in: customerAttachments) {
                        customerAttachmentRow(profilePhoto)
                    }
                    if canEditCustomerRecords {
                    HStack {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button {
                                beginDirectProfilePhotoCapture()
                            } label: {
                                Label("Take Profile Photo", systemImage: "camera")
                            }
                            .buttonStyle(.bordered)
                        }

                        Button {
                            beginDirectProfilePhotoImport()
                        } label: {
                            Label("Import Profile Photo", systemImage: "photo")
                        }
                        .buttonStyle(.bordered)
                    }
                    }
                }

                TextField("Customer Name", text: $name)
                    .disabled(!canEditCustomerRecords)
                TextField("Billing / Default Address", text: $address, axis: .vertical)
                    .lineLimit(2...3)
                    .disabled(!canEditCustomerRecords)
                    .accessibilityIdentifier("CustomerRecordAddress")
                TextField("Email", text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .disabled(!canEditCustomerRecords)
                TextField("Phone", text: $phone)
                    .keyboardType(.phonePad)
                    .disabled(!canEditCustomerRecords)
                    .accessibilityIdentifier("CustomerRecordPhone")
                Section("Contact Preferences") {
                    Picker("Preferred Contact", selection: $preferredContactMethod) {
                        ForEach(CustomerContactMethod.allCases) { method in
                            Text(method.displayName).tag(method)
                        }
                    }
                    Toggle("Allow service and billing email", isOn: $allowsTransactionalEmail)
                    Toggle("Allow service text messages", isOn: $allowsServiceText)
                    Toggle("Allow marketing email", isOn: $allowsMarketing)

                    Text("Service and billing email covers appointments, estimates, invoices, and reports. Service texts open as staff-reviewed Apple Messages drafts on a configured iPhone or iPad. Marketing email is separate and optional. Automated SMS requires an approved provider and separate consent.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .accessibilityIdentifier("CustomerCommunicationConsentGuidance")
                }
                .disabled(!canEditCustomerRecords)
                if canViewFinancials, let quickBooksID = customer.quickBooksID, !quickBooksID.isEmpty {
                    Text("QuickBooks ID: \(quickBooksID)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                if let customerActionMessage {
                    Text(customerActionMessage)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section {
                    if activeCustomerOperationalAlerts.isEmpty {
                        Label("No active customer or site alerts", systemImage: "checkmark.shield")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(activeCustomerOperationalAlerts.prefix(3)) { alert in
                            CustomerOperationalAlertCompactRow(alert: alert)
                        }
                        if activeCustomerOperationalAlerts.count > 3 {
                            Text("+ \(activeCustomerOperationalAlerts.count - 3) more active alert\(activeCustomerOperationalAlerts.count - 3 == 1 ? "" : "s")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if canManageOperationalAlerts {
                        Button {
                            showingOperationalAlerts = true
                        } label: {
                            Label("Manage Operational Alerts", systemImage: "tag")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("ManageCustomerOperationalAlerts")
                    }
                } header: {
                    Text("Operational Alerts")
                        .accessibilityIdentifier("CustomerOperationalAlertSummary")
                }

                customerTeamTaskSection

                Section("Account Intelligence") {
                    if canViewFinancials {
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: customerHealthIcon)
                                .font(.title2)
                                .foregroundColor(customerHealthTint)
                                .frame(width: 34)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(customerSnapshot.healthScore) • \(customerSnapshot.healthLabel)")
                                    .font(.headline)
                                Text(customerSnapshot.actionDetail)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()
                        }

                        HStack {
                            metricPill("\(customerServiceCalls.count)", label: "jobs")
                            metricPill(customerSnapshot.billingReviewMessage != nil ? "Review" : openCustomerInvoiceBalances.reduce(0) { $0 + $1.balance }.formatted(.currency(code: "USD")), label: "balance")
                            metricPill("\(customerSnapshot.activeContractCount)", label: "agreements")
                        }
                    } else {
                        HStack {
                            metricPill("\(customerServiceCalls.count)", label: "jobs")
                            metricPill("\(customerSnapshot.activeContractCount)", label: "agreements")
                        }
                    }

                    if canViewFinancials && customerSnapshot.openEstimateTotal > 0 {
                        Text("Open estimate pipeline: \(customerSnapshot.openEstimateTotal.formatted(.currency(code: "USD"))) across \(customerSnapshot.openEstimateCount) estimate\(customerSnapshot.openEstimateCount == 1 ? "" : "s").")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if canViewFinancials && customerSnapshot.syncAttentionCount > 0 {
                        Text("\(customerSnapshot.syncAttentionCount) payment sync item\(customerSnapshot.syncAttentionCount == 1 ? "" : "s") need review.")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    if canViewFinancials && shouldShowExternalAccountAction {
                        Button {
                            perform(customerSnapshot.primaryAction)
                        } label: {
                            Label(customerSnapshot.primaryAction.title, systemImage: customerSnapshot.primaryAction.systemImage)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(customerHealthTint)
                    }
                }
                }

                if selectedWorkspace == .systems {
                Section("Service Locations") {
                    Text("Billing stays on the customer record for QuickBooks. Locations identify the physical properties where GunnAire performs work.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if customerServiceLocations.isEmpty {
                        Text("No reusable service locations saved. Existing jobs still retain their address snapshots.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(customerServiceLocations) { location in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(location.displayName)
                                        .font(.headline)
                                    if location.isPrimary {
                                        Label("Primary", systemImage: "star.fill")
                                            .font(.caption2)
                                            .foregroundStyle(Color.brandGold)
                                    }
                                    Spacer()
                                    Text(location.isActive ? "Active" : "Inactive")
                                        .font(.caption)
                                        .foregroundStyle(location.isActive ? .green : .secondary)
                                }
                                Text(location.address)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let contactSummary = location.contactSummary {
                                    Text("Site contact: \(contactSummary)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if location.accessNotes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                                    Label("Access instructions on file", systemImage: "key")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                let jobCount = customerServiceCalls.filter { $0.serviceLocationID == location.id }.count
                                let equipmentCount = customerEquipmentProfiles.filter { $0.serviceLocationID == location.id }.count
                                Text("\(jobCount) job\(jobCount == 1 ? "" : "s") • \(equipmentCount) system\(equipmentCount == 1 ? "" : "s")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)

                                if canEditCustomerRecords {
                                    HStack {
                                        Button("Edit") { beginEditingServiceLocation(location) }
                                            .buttonStyle(.bordered)
                                            .accessibilityIdentifier("EditServiceLocation-\(location.id.uuidString)")
                                        if !location.isPrimary {
                                            Button("Make Primary") {
                                                CustomerServiceLocationPolicy.setPrimary(location, among: customerServiceLocations)
                                                try? modelContext.save()
                                            }
                                            .buttonStyle(.bordered)
                                        }
                                        Button(location.isActive ? "Deactivate" : "Reactivate") {
                                            setServiceLocation(location, active: !location.isActive)
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }

                    if canEditCustomerRecords {
                        DisclosureGroup(editingServiceLocationID == nil ? "Add Service Location" : "Edit Service Location") {
                            TextField("Location name", text: $newServiceLocationName)
                            TextField("Service address", text: $newServiceLocationAddress, axis: .vertical)
                                .lineLimit(2...3)
                            TextField("Site contact name (optional)", text: $newServiceLocationContactName)
                            TextField("Site contact phone (optional)", text: $newServiceLocationContactPhone)
                                .keyboardType(.phonePad)
                            TextField("Access instructions (optional)", text: $newServiceLocationAccessNotes, axis: .vertical)
                                .lineLimit(2...4)
                            Toggle("Primary service location", isOn: $newServiceLocationIsPrimary)
                            HStack {
                                Button("Use Billing Address") {
                                    newServiceLocationAddress = address
                                }
                                .buttonStyle(.bordered)
                                Button(editingServiceLocationID == nil ? "Add Location" : "Save Location") {
                                    saveServiceLocation()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.brandGold)
                                .foregroundStyle(Color.primaryBlack)
                                .disabled(newServiceLocationAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            if editingServiceLocationID != nil {
                                Button("Cancel Location Edit") { resetServiceLocationEditor() }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }

                Section("Equipment Profiles") {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            equipmentLookupField
                            equipmentLookupActions
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            equipmentLookupField
                            equipmentLookupActions
                        }
                    }

                    if let equipmentLookupMessage {
                        Text(equipmentLookupMessage)
                            .font(.caption)
                            .foregroundStyle(locatedEquipmentID == nil ? .orange : .secondary)
                            .accessibilityIdentifier("EquipmentLookupMessage")
                    }

                    if customerEquipmentProfiles.isEmpty {
                        Text("No equipment profiles saved for this customer.")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(orderedCustomerEquipmentProfiles) { equipment in
                            equipmentProfileRow(for: equipment)
                        }
                    }

                    if canEditCustomerRecords {
                        if !isEquipmentEditorPresented {
                            Button {
                                beginAddingEquipment()
                            } label: {
                                Label("Add Equipment", systemImage: "plus.circle")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("StartAddEquipmentProfile")
                        } else {
                            Divider()

                            Label(
                                editingEquipmentID == nil ? "New Equipment" : "Edit Equipment",
                                systemImage: "wrench.and.screwdriver"
                            )
                            .font(.headline)
                            .accessibilityIdentifier("EquipmentProfileEditor")

                            if !activeCustomerServiceLocations.isEmpty {
                                Picker("Service Location", selection: $selectedEquipmentServiceLocationID) {
                                    Text("No linked location").tag(UUID?.none)
                                    ForEach(activeCustomerServiceLocations) { location in
                                        Text(location.displayName).tag(UUID?.some(location.id))
                                    }
                                }
                            }
                            Picker("Type", selection: $newEquipmentType) {
                                ForEach(HVACEquipmentType.allCases) { type in
                                    Text(type.displayName).tag(type)
                                }
                            }
                            TextField("Equipment Name", text: $newEquipmentName)
                            Button {
                                showingEquipmentNameplateCapture = true
                            } label: {
                                Label("Read Equipment Data Plate", systemImage: "text.viewfinder")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("ReadCustomerEquipmentNameplate")
                            Text("Use an iPad or iPhone camera, import an image on Mac, or enter plate text. Review the values before they are copied here.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Manufacturer", text: $newEquipmentManufacturer)
                            TextField("Model", text: $newEquipmentModel)
                            TextField("Serial Number", text: $newEquipmentSerial)
                            TextField("Location", text: $newEquipmentLocation)
                            TextField("Filter Size", text: $newEquipmentFilterSize)
                            TextField("Equipment Notes", text: $newEquipmentNotes, axis: .vertical)
                                .lineLimit(2...4)
                            Toggle("Track Install Date", isOn: $includeNewEquipmentInstallDate)
                            if includeNewEquipmentInstallDate {
                                DatePicker("Install Date", selection: $newEquipmentInstallDate, displayedComponents: .date)
                            }
                            Toggle("Track Warranty Expiration", isOn: $includeNewEquipmentWarranty)
                            if includeNewEquipmentWarranty {
                                DatePicker("Warranty Expiration", selection: $newEquipmentWarranty, displayedComponents: .date)
                            }
                            if let validationMessage = newEquipmentLifecycleSnapshot.validationMessage {
                                Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .accessibilityIdentifier("EquipmentDateValidationMessage")
                            }

                            ViewThatFits(in: .horizontal) {
                                HStack {
                                    saveEquipmentButton
                                    cancelEquipmentButton
                                }
                                VStack(alignment: .leading, spacing: 8) {
                                    saveEquipmentButton
                                    cancelEquipmentButton
                                }
                            }
                        }
                    }
                }
                }

                if selectedWorkspace == .files {
                if canViewFinancials {
                customerAccountStatementSection
                }

                Section("Documents & Photos") {
                    if canEditCustomerRecords {
                    Picker("Attachment Type", selection: $customerAttachmentKind) {
                        Text(ServiceDocumentAttachmentKind.customerProfilePhoto.label).tag(ServiceDocumentAttachmentKind.customerProfilePhoto)
                        Text(ServiceDocumentAttachmentKind.customerDocument.label).tag(ServiceDocumentAttachmentKind.customerDocument)
                        Text(ServiceDocumentAttachmentKind.diagnosticPhoto.label).tag(ServiceDocumentAttachmentKind.diagnosticPhoto)
                        Text(ServiceDocumentAttachmentKind.equipmentDataPlatePhoto.label).tag(ServiceDocumentAttachmentKind.equipmentDataPlatePhoto)
                        Text(ServiceDocumentAttachmentKind.warrantyEvidence.label).tag(ServiceDocumentAttachmentKind.warrantyEvidence)
                        if canViewFinancials {
                            Text(ServiceDocumentAttachmentKind.receipt.label).tag(ServiceDocumentAttachmentKind.receipt)
                        }
                        Text(ServiceDocumentAttachmentKind.other.label).tag(ServiceDocumentAttachmentKind.other)
                    }

                    TextField("Caption or notes", text: $customerAttachmentCaption, axis: .vertical)
                        .lineLimit(2...4)

                    if !customerEquipmentDropdownOptions.isEmpty {
                        SearchableDropdownPicker(
                            title: "Linked Equipment",
                            options: customerEquipmentDropdownOptions,
                            selectedID: selectedCustomerAttachmentEquipmentDropdownID,
                            placeholder: "No linked equipment",
                            showsClearButton: true
                        )
                    }

                    HStack {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button {
                                showingCustomerCamera = true
                            } label: {
                                Label("Camera", systemImage: "camera")
                            }
                            .buttonStyle(.bordered)
                        }

                        Button {
                            showingCustomerFileImporter = true
                        } label: {
                            Label("Files", systemImage: "paperclip")
                        }
                        .buttonStyle(.bordered)
                    }
                    }

                    if let customerAttachmentMessage {
                        Text(customerAttachmentMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if visibleCustomerAttachments.isEmpty {
                        Text("No customer documents or photos saved yet.")
                            .foregroundColor(.secondary)
                    } else {
                        TextField("Search documents and photos", text: $customerAttachmentSearchText)
                            .textInputAutocapitalization(.never)

                        if filteredCustomerAttachments.isEmpty {
                            Text("No saved customer documents or photos match that search.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            customerEquipmentAttachmentHistory()
                            customerAttachmentGroup("Service Reports", attachments: generatedServiceReportAttachments)
                            if canViewFinancials {
                                customerAttachmentGroup("Account Statements", attachments: accountStatementAttachments)
                                customerAttachmentGroup("Maintenance Agreements", attachments: maintenanceAgreementDocumentAttachments)
                                customerAttachmentGroup("Estimate Documents", attachments: estimateDocumentAttachments)
                                customerAttachmentGroup("Invoice Documents", attachments: invoiceDocumentAttachments)
                                customerAttachmentGroup("Receipts & Bills", attachments: receiptDocumentAttachments)
                            }
                            customerAttachmentGroup("Photos", attachments: customerPhotoAttachments)
                            customerAttachmentGroup("Customer Files", attachments: generalCustomerAttachments)
                        }
                    }

                    if canViewFinancials {
                        Divider()
                        HStack {
                            Text("Shared Company Storage")
                                .font(.headline)
                            Spacer()
                            Button(isLoadingSharedCustomerDocuments ? "Refreshing..." : "Refresh") {
                                Task {
                                    await refreshSharedCustomerDocuments()
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isLoadingSharedCustomerDocuments || !GunnAireBackendService.isConfigured)
                        }

                        if !GunnAireBackendService.isConfigured {
                            Text("Shared company storage is not configured for this build.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else if matchingSharedCustomerDocuments.isEmpty {
                            Text(sharedCustomerDocumentsMessage ?? "No shared company documents loaded for this customer.")
                                .font(.caption)
                                .foregroundColor((sharedCustomerDocumentsMessage ?? "").localizedCaseInsensitiveContains("failed") ? .orange : .secondary)
                        } else {
                            ForEach(matchingSharedCustomerDocuments.prefix(8)) { document in
                                sharedCustomerDocumentRow(document)
                            }
                            if let sharedCustomerDocumentsMessage {
                                Text(sharedCustomerDocumentsMessage)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
                }

                if selectedWorkspace == .history,
                   !customerCommunicationsForCustomer.isEmpty {
                    Section("Sent Documents & Emails") {
                        Text("A delivery record is kept for customer-facing email. Full message content remains in the connected Gmail mailbox.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if let customerCommunicationReviewMessage {
                            Text(customerCommunicationReviewMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        ForEach(showsAllCustomerCommunications ?
                            customerCommunicationsForCustomer : Array(customerCommunicationsForCustomer.prefix(12))) { communication in
                            customerCommunicationRow(communication)
                        }
                        if customerCommunicationsForCustomer.count > 12 {
                            Button(showsAllCustomerCommunications ? "Show Recent" : "Show All Email History") {
                                showsAllCustomerCommunications.toggle()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                if selectedWorkspace == .history,
                   !recentCustomerServiceCalls.isEmpty {
                    Section("Recent Jobs") {
                        ForEach(recentCustomerServiceCalls) { call in
                            recentCustomerJobRow(for: call)
                        }
                    }
                }

                if selectedWorkspace == .overview,
                   canViewFinancials,
                   !openCustomerInvoiceBalances.isEmpty {
                    Section("Open Invoices") {
                        ForEach(openCustomerInvoiceBalances.prefix(5), id: \.invoice.id) { entry in
                            openInvoiceBalanceRow(for: entry)
                        }
                    }
                }

                if selectedWorkspace == .systems {
                Section("Service Agreements") {
                    Text("Draft and pending agreements never create recurring work. Customer approval activates scheduling and produces a signed agreement PDF in Files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("MaintenanceAgreementLifecycleGuidance")

                    if customer.recurringContracts.isEmpty {
                        Text("No service agreements on file.")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(customer.recurringContracts.sorted(by: { $0.nextDate < $1.nextDate })) { contract in
                            maintenanceAgreementRow(for: contract)
                        }
                    }

                    if canEditCustomerRecords {
                        Button {
                            showingMaintenanceAgreementOffer = true
                        } label: {
                            Label("Create Service Agreement", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.brandGold)
                        .foregroundStyle(Color.primaryBlack)
                        .accessibilityIdentifier("CreateMaintenanceAgreementButton")
                    }

                    if let customerActionMessage,
                       customerActionMessage.localizedCaseInsensitiveContains("agreement") {
                        Text(customerActionMessage)
                            .font(.caption)
                            .foregroundStyle(customerActionMessage.localizedCaseInsensitiveContains("failed") ? .orange : .secondary)
                    }
                }

                if canViewFinancials, !customer.activeStoredPaymentMethods.isEmpty {
                    Section("Payment Method on File") {
                        DisclosureGroup("\(customer.activeStoredPaymentMethods.count) QuickBooks payment method\(customer.activeStoredPaymentMethods.count == 1 ? "" : "s")") {
                            ForEach(customer.activeStoredPaymentMethods) { method in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(method.displayLabel)
                                    if let expirationLabel = method.expirationLabel {
                                        Text(expirationLabel)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        Text("QuickBooks retains the payment credentials. GunnAire keeps only masked operational references; recurring charges remain disabled until customer authorization and accounting approval are recorded.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .accessibilityIdentifier("CustomerStoredPaymentMethods")
                }
                }

                if selectedWorkspace == .overview,
                   canSyncCustomerRecords || canDeleteCustomerRecords {
                Section("Customer Actions") {
                    if canSyncCustomerRecords {
                        Button {
                            syncCustomerToQuickBooks()
                        } label: {
                            Label(isSyncingCustomer ? "Syncing Customer" : "Sync Customer to QuickBooks", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(isSyncingCustomer || !QuickBooksDataAPI.shared.isAuthenticated)
                        NavigationLink {
                            CustomerPublicationReviewView(customer: customer, context: modelContext)
                        } label: {
                            Label("Customer sync review", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                        }
                        .disabled(isSyncingCustomer)
                        .accessibilityIdentifier("OpenCustomerPublicationReview")
                    }

                    if canDeleteCustomerRecords {
                        Button(role: .destructive) {
                            showingDeleteConfirmation = true
                        } label: {
                            Label("Remove Customer from App", systemImage: "trash")
                        }

                        Text("This removes the customer and related local app records. It does not delete QuickBooks records.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                }
            }
            .navigationTitle(canEditCustomerRecords ? "Edit Customer" : "Customer Record")
            .onDisappear { customerPublicationOwner?.cancel() }
            .onAppear {
                if selectedWorkspace == .files,
                   canViewFinancials,
                   GunnAireBackendService.isConfigured,
                   sharedCustomerDocuments.isEmpty {
                    Task {
                        await refreshSharedCustomerDocuments()
                    }
                }
            }
            .onChange(of: selectedWorkspace) { _, workspace in
                if workspace == .files,
                   canViewFinancials,
                   GunnAireBackendService.isConfigured,
                   sharedCustomerDocuments.isEmpty {
                    Task {
                        await refreshSharedCustomerDocuments()
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if canEditCustomerRecords {
                        Button("Cancel") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if canEditCustomerRecords {
                    Button("Save") { requestCustomerSave() }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .modifier(CustomerRecordSaveAlerts(
                locationInQuestion: $serviceLocationNeedingChoice,
                failure: $customerSaveFailure,
                onChoice: saveCustomerRecord(updating:)
            ))
            .confirmationDialog("Remove this customer from the app?", isPresented: $showingDeleteConfirmation, titleVisibility: .visible) {
                Button("Remove Customer and Local Records", role: .destructive) {
                    deleteCustomer()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes this customer, local jobs, estimates, invoices, payments, service agreements, files, and delivery records tied to the customer. QuickBooks and retained company-server audit records are not deleted.")
            }
            .confirmationDialog(
                equipmentPendingDeletion.map { "Delete \($0.name)?" } ?? "Delete equipment profile?",
                isPresented: Binding(
                    get: { equipmentPendingDeletion != nil },
                    set: { isPresented in
                        if !isPresented {
                            equipmentPendingDeletion = nil
                        }
                    }
                ),
                titleVisibility: .visible
            ) {
                if let equipmentPendingDeletion {
                    Button("Delete Equipment Profile", role: .destructive) {
                        removeEquipmentProfile(equipmentPendingDeletion)
                        self.equipmentPendingDeletion = nil
                    }
                    .accessibilityIdentifier("ConfirmDeleteEquipment")
                }
                Button("Cancel", role: .cancel) {
                    equipmentPendingDeletion = nil
                }
            } message: {
                Text("This removes the installed-system profile from this customer. Linked job history and files remain preserved under the customer, but the equipment profile cannot be restored.")
            }
            .sheet(isPresented: $showingCustomerCamera) {
                CustomerAttachmentCameraPicker(sourceType: .camera) { image in
                    handleCapturedCustomerImage(image)
                }
            }
            .sheet(isPresented: $showingOperationalAlerts) {
                CustomerOperationalAlertManagementView(customer: customer)
            }
            .sheet(isPresented: $showingBusinessTasks) {
                BusinessTaskWorkspaceView(initialCustomerID: customer.id)
                    .tint(Color.brandGold)
            }
            .fullScreenCover(isPresented: $showingEquipmentScanner) {
                EquipmentBarcodeScannerSheet { payload in
                    equipmentLookupText = payload
                    resolveEquipmentLookup(payload)
                }
            }
            .sheet(isPresented: $showingEquipmentNameplateCapture) {
                EquipmentNameplateCaptureSheet { draft in
                    applyEquipmentNameplateDraft(draft)
                }
            }
            .sheet(item: $equipmentAssetLabel) { equipment in
                EquipmentAssetLabelSheet(
                    content: EquipmentAssetLabelContent(
                        equipmentID: equipment.id,
                        systemName: equipment.name,
                        equipmentSummary: equipment.displayName,
                        serialNumber: equipment.serialNumber,
                        location: equipment.location
                    )
                )
            }
            .sheet(item: $warrantyClaimsEquipment) { equipment in
                EquipmentWarrantyClaimsSheet(equipment: equipment)
                    .tint(Color.brandGold)
            }
            .sheet(isPresented: $showingMaintenanceAgreementOffer) {
                MaintenanceAgreementOfferSheet(
                    customer: customer,
                    equipmentProfiles: customerEquipmentProfiles,
                    billingItems: items
                ) { submission in
                    createMaintenanceAgreement(submission)
                }
            }
            .sheet(item: $maintenanceAgreementPendingRenewal) { source in
                MaintenanceAgreementOfferSheet(
                    customer: customer,
                    equipmentProfiles: customerEquipmentProfiles,
                    billingItems: items,
                    renewalSource: source
                ) { submission in
                    createMaintenanceAgreement(submission, renewing: source)
                }
            }
            .sheet(item: $selectedMaintenanceAgreementForApproval) { agreement in
                MaintenanceAgreementApprovalSheet(agreement: agreement) { approval in
                    approveMaintenanceAgreement(agreement, approval: approval)
                }
            }
            .alert(
                "Cancel Service Agreement",
                isPresented: Binding(
                    get: { maintenanceAgreementPendingCancellation != nil },
                    set: { isPresented in
                        if !isPresented {
                            maintenanceAgreementPendingCancellation = nil
                            maintenanceAgreementCancellationReason = ""
                        }
                    }
                )
            ) {
                TextField("Cancellation reason", text: $maintenanceAgreementCancellationReason)
                Button("Cancel Agreement", role: .destructive) {
                    if let agreement = maintenanceAgreementPendingCancellation {
                        cancelMaintenanceAgreement(agreement)
                    }
                    maintenanceAgreementPendingCancellation = nil
                }
                Button("Keep Agreement", role: .cancel) {}
            } message: {
                Text("This stops future agreement visits without deleting the customer, visit history, or approval evidence.")
            }
            .fileImporter(
                isPresented: $showingCustomerFileImporter,
                allowedContentTypes: customerFileImporterContentTypes,
                allowsMultipleSelection: true
            ) { result in
                handleImportedCustomerFiles(result)
            }
            .fullScreenCover(isPresented: isCustomerAttachmentPreviewPresented) {
                if let customerAttachmentPreviewURL {
                    AttachmentPreviewScreen(url: customerAttachmentPreviewURL)
                        .tint(Color.brandGold)
                }
            }
        .tint(Color.brandGold)
    }

    private func metricPill(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.caption.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private func equipmentProfileRow(for equipment: CustomerEquipment) -> some View {
        let isLocated = locatedEquipmentID == equipment.id

        VStack(alignment: .leading, spacing: 4) {
            if let equipmentPhoto = ServiceDocumentAttachment.primaryEquipmentPhoto(
                for: equipment,
                in: visibleCustomerAttachments,
                serviceCalls: customerServiceCalls
            ) {
                customerAttachmentThumbnail(for: equipmentPhoto)
            }
            HStack {
                Text(equipment.name)
                    .font(.headline)
                if isLocated {
                    Label("Found", systemImage: "viewfinder.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.brandGold)
                }
                Spacer()
                Text(equipment.isActive ? "Active" : "Inactive")
                    .font(.caption)
                    .foregroundColor(equipment.isActive ? .green : .secondary)
            }
            Text(equipment.displayName)
                .font(.caption)
                .foregroundColor(.secondary)
            if let location = equipment.location, !location.isEmpty {
                Text("Equipment area: \(location)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            if let serviceLocation = CustomerServiceLocationPolicy.location(
                id: equipment.serviceLocationID,
                customerID: customer.id,
                in: serviceLocations,
                includeInactive: true
            ) {
                Text("Property: \(serviceLocation.displayName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            let lifecycle = equipment.lifecycleSnapshot()
            if let lifecycleSummary = lifecycle.summary {
                Text(lifecycleSummary)
                    .font(.caption2)
                    .foregroundColor(
                        lifecycle.attention == .invalidDates
                            ? .red
                            : lifecycle.attention == .none ? .secondary : .orange
                    )
                    .accessibilityIdentifier("EquipmentLifecycle-\(equipment.id.uuidString)")
            }
            let planning = equipment.servicePlanningSnapshot(in: customerServiceCalls)
            if planning.needsAttention,
               let planningTitle = planning.title,
               let planningSummary = planning.summary {
                let planningTint: Color = switch planning.attention {
                case .none: .secondary
                case .followUp: planning.overdueFollowUpCount > 0 ? .red : .orange
                case .repeatedService, .replacementEvaluation: .orange
                }
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(planningTitle)
                            .font(.caption.weight(.semibold))
                        Text(planningSummary)
                            .font(.caption2)
                        Text("Planning cue—not an automatic replacement recommendation.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: planning.attention == .replacementEvaluation ? "arrow.triangle.2.circlepath" : "wrench.adjustable")
                }
                .foregroundStyle(planningTint)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(planningTint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(planningTitle). \(planningSummary). Planning cue only; confirm before presenting options.")
                .accessibilityIdentifier("EquipmentServicePlanning-\(equipment.id.uuidString)")
            }

            if let warrantySummary = equipment.warrantyClaimAttentionSummary {
                Button {
                    warrantyClaimsEquipment = equipment
                } label: {
                    HStack(spacing: 8) {
                        Label(warrantySummary, systemImage: "checkmark.shield")
                            .font(.caption.weight(.semibold))
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.orange)
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityIdentifier("OpenEquipmentWarrantyClaims-\(equipment.id.uuidString)")
            }

            let history = equipment.serviceHistorySummary(in: customerServiceCalls)
            let followUp = equipment.openFollowUpSummary(in: customerServiceCalls)
            let concerns = equipment.unresolvedServiceConcernSummary(in: customerServiceCalls)
            let readings = equipment.latestTechnicalReadingsSummary(in: customerServiceCalls)
            let trends = equipment.recentTechnicalTrendSummary(in: customerServiceCalls)
            let fileSummary = equipmentFileSummary(for: equipment)
            if history != nil || followUp != nil || concerns != nil || readings != nil || trends != nil || fileSummary != nil {
                let isEvidenceExpanded = expandedEquipmentEvidenceIDs.contains(equipment.id)
                VStack(alignment: .leading, spacing: 5) {
                    Button {
                        if isEvidenceExpanded {
                            expandedEquipmentEvidenceIDs.remove(equipment.id)
                        } else {
                            expandedEquipmentEvidenceIDs.insert(equipment.id)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Service evidence")
                                    .font(.caption.weight(.semibold))
                                if let history {
                                    Text(history)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            Image(systemName: isEvidenceExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Service evidence. \(history ?? "No recorded visits"). \(isEvidenceExpanded ? "Collapse" : "Expand")")
                    .accessibilityIdentifier("EquipmentServiceEvidence-\(equipment.id.uuidString)")

                    if isEvidenceExpanded {
                        VStack(alignment: .leading, spacing: 5) {
                            if let history {
                                Text("Recorded visits: \(history)")
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("EquipmentServiceHistoryDetails-\(equipment.id.uuidString)")
                            }
                            if let followUp {
                                Text("Follow-up: \(followUp)")
                                    .foregroundStyle(followUp.localizedCaseInsensitiveContains("overdue") ? .red : .orange)
                            }
                            if let concerns {
                                Text("Open concerns: \(concerns)")
                                    .foregroundStyle(.orange)
                            }
                            if let readings {
                                Text("Last readings: \(readings)")
                                    .foregroundStyle(.secondary)
                            }
                            if let trends {
                                Text("Reading trends: \(trends)")
                                    .foregroundStyle(.orange)
                            }
                            if let fileSummary {
                                Text("Files: \(fileSummary)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption2)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("EquipmentServiceEvidenceDetails-\(equipment.id.uuidString)")
                    }
                }
            }
            if canEditCustomerRecords {
                equipmentActions(for: equipment)
            }
        }
        .padding(isLocated ? 10 : 0)
        .padding(.vertical, 3)
        .background(
            isLocated ? Color.brandGold.opacity(0.12) : Color.clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            if isLocated {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.brandGold.opacity(0.7), lineWidth: 1)
            }
        }
    }

    @ViewBuilder
    private func maintenanceAgreementRow(for contract: RecurringMaintenanceContract) -> some View {
        let agreementVisits = customer.serviceCalls.filter { $0.maintenanceAgreementID == contract.id }
        let completedVisitCount = agreementVisits.filter { [.completed, .invoiced].contains($0.status) }.count
        let openVisitCount = agreementVisits.filter { [.scheduled, .inProgress].contains($0.status) }.count
        let coveredEquipment = customerEquipmentProfiles.filter { contract.coveredEquipmentIDs.contains($0.id) }

        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(contract.displayName)
                    .font(.headline)
                Spacer()
                Text(contract.lifecycleStatusDisplayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(maintenanceAgreementStatusColor(contract))
            }
            Text(contract.schedulePattern)
                .font(.caption)
                .foregroundColor(.secondary)
            if !agreementVisits.isEmpty {
                Text("Visit history: \(completedVisitCount) completed • \(openVisitCount) scheduled")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Text("Next visit: \(contract.nextDate.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption)
                .foregroundColor(.secondary)
            if let termEndsOn = contract.termEndsOn {
                Text("Term ends: \(termEndsOn.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption2)
                    .foregroundColor(contract.needsRenewalAttention || contract.isExpired ? .orange : .secondary)
            }
            if let pricePerVisit = contract.pricePerVisit {
                Text("Member visit price: \(pricePerVisit, format: .currency(code: "USD"))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            if let agreementPrice = contract.agreementPrice {
                Text("Agreement price: \(agreementPrice, format: .currency(code: "USD")) • \(contract.billingInterval.displayName)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                if contract.requiresBillingConfiguration {
                    Label("Billing setup required in Invoices", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                } else if contract.billingInterval == .perVisit {
                    Text("Billing releases after each completed agreement visit • \(contract.billingEvents.count) issued")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if let billingAnchorDate = contract.billingAnchorDate {
                    Text("First billing: \(billingAnchorDate.formatted(date: .abbreviated, time: .omitted)) • \(contract.billingEvents.count) issued")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if let discount = contract.memberDiscountPercent {
                Text("Member repair discount: \(discount.formatted(.number.precision(.fractionLength(0...2))))%")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            if let includedVisits = contract.includedVisitsPerTerm {
                Text("Included visits per term: \(includedVisits)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            if !coveredEquipment.isEmpty {
                Text("Covered: \(coveredEquipment.map(\.displayName).joined(separator: ", "))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Text("Reminder: \(contract.reminderDate.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption2)
                .foregroundColor(.secondary)

            maintenanceAgreementLifecycle(for: contract)
            maintenanceAgreementActions(for: contract)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func maintenanceAgreementLifecycle(for contract: RecurringMaintenanceContract) -> some View {
        if let lifecycle = contract.lifecycle {
            if let offeredAt = lifecycle.offeredAt {
                Text("Offered \(offeredAt.formatted(date: .abbreviated, time: .shortened)) by \(lifecycle.offeredByEmail ?? "unknown account")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let approvedAt = lifecycle.approvedAt,
               let approvedBy = lifecycle.approvedByName {
                Text("Approved by \(approvedBy) • \(approvedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
            if lifecycle.renewalOfContractID != nil {
                Text("Renewal of a prior service agreement")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if lifecycle.pendingRenewalContractID != nil {
                Label("Renewal draft started — current coverage remains active", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            if let renewedAt = lifecycle.renewedAt {
                Text("Renewed \(renewedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let terms = lifecycle.termsSummary {
                DisclosureGroup("Agreement Terms") {
                    Text(terms)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            Label("Historical agreement — approval predates in-app evidence", systemImage: "clock.arrow.circlepath")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func maintenanceAgreementActions(for contract: RecurringMaintenanceContract) -> some View {
        if canEditCustomerRecords {
            HStack {
                if [.draft, .declined].contains(contract.lifecycleStatus) {
                    Button("Mark Pending") {
                        markMaintenanceAgreementPending(contract)
                    }
                    .buttonStyle(.bordered)
                }

                if [.draft, .pendingApproval, .declined].contains(contract.lifecycleStatus) {
                    Button("Record Approval") {
                        selectedMaintenanceAgreementForApproval = contract
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.brandGold)
                    .foregroundStyle(Color.primaryBlack)
                    .accessibilityIdentifier("RecordMaintenanceAgreementApprovalButton")
                }

                if contract.lifecycleStatus == .active && !contract.isExpired {
                    Button("Cancel Agreement", role: .destructive) {
                        maintenanceAgreementCancellationReason = ""
                        maintenanceAgreementPendingCancellation = contract
                    }
                    .buttonStyle(.bordered)
                }

                if contract.lifecycleStatus == .active,
                   contract.termEndsOn != nil,
                   (contract.needsRenewalAttention || contract.isExpired),
                   contract.lifecycle?.pendingRenewalContractID == nil {
                    Button("Renew Agreement") {
                        maintenanceAgreementPendingRenewal = contract
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("RenewMaintenanceAgreementButton")
                }
            }
        }
    }

    @ViewBuilder
    private func equipmentActions(for equipment: CustomerEquipment) -> some View {
        equipmentCompactActions(for: equipment)
            .controlSize(.small)
    }

    private func equipmentCompactActions(for equipment: CustomerEquipment) -> some View {
        HStack(spacing: 8) {
            equipmentEditAction(for: equipment)
            equipmentAssetLabelAction(for: equipment)

            Menu {
                Button {
                    warrantyClaimsEquipment = equipment
                } label: {
                    Label("Warranty Claims", systemImage: "checkmark.shield")
                }
                .accessibilityIdentifier("EquipmentWarranty-\(equipment.id.uuidString)")

                Divider()

                Button {
                    toggleEquipmentStatus(equipment)
                } label: {
                    Label(
                        equipment.isActive ? "Deactivate Equipment" : "Reactivate Equipment",
                        systemImage: equipment.isActive ? "pause.circle" : "play.circle"
                    )
                }
                .accessibilityIdentifier("EquipmentStatus-\(equipment.id.uuidString)")

                Divider()

                Button(role: .destructive) {
                    equipmentPendingDeletion = equipment
                } label: {
                    Label("Delete Equipment", systemImage: "trash")
                }
                .accessibilityIdentifier("DeleteEquipment-\(equipment.id.uuidString)")
            } label: {
                Label("More", systemImage: "ellipsis.circle")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("EquipmentActionsMenu-\(equipment.id.uuidString)")
            .accessibilityLabel("More actions for \(equipment.name)")
        }
    }

    private func equipmentEditAction(for equipment: CustomerEquipment) -> some View {
        Button("Edit") {
            beginEditingEquipment(equipment)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("EditEquipment-\(equipment.id.uuidString)")
    }

    private func equipmentAssetLabelAction(for equipment: CustomerEquipment) -> some View {
        Button {
            equipmentAssetLabel = equipment
        } label: {
            Label("QR Label", systemImage: "qrcode")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("EquipmentAssetLabel-\(equipment.id.uuidString)")
    }

    private var newEquipmentLifecycleSnapshot: EquipmentLifecycleSnapshot {
        EquipmentLifecyclePolicy.snapshot(
            installDate: includeNewEquipmentInstallDate ? newEquipmentInstallDate : nil,
            warrantyExpiration: includeNewEquipmentWarranty ? newEquipmentWarranty : nil
        )
    }

    private var saveEquipmentButton: some View {
        Button {
            addCustomerEquipmentProfile()
        } label: {
            Label(
                editingEquipmentID == nil ? "Add Equipment Profile" : "Update Equipment Profile",
                systemImage: "checkmark.circle"
            )
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.brandGold)
        .foregroundStyle(Color.primaryBlack)
        .disabled(
            newEquipmentName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                newEquipmentLifecycleSnapshot.validationMessage != nil
        )
    }

    private var cancelEquipmentButton: some View {
        Button("Cancel") {
            resetEquipmentEditor()
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("CancelEquipmentProfileEdit")
    }

    private func toggleEquipmentStatus(_ equipment: CustomerEquipment) {
        equipment.isActive.toggle()
        try? modelContext.save()
    }

    private var equipmentLookupField: some View {
        TextField("Serial number or equipment QR", text: $equipmentLookupText)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .onSubmit { resolveEquipmentLookup(equipmentLookupText) }
            .accessibilityIdentifier("EquipmentLookupField")
    }

    private var equipmentLookupActions: some View {
        HStack(spacing: 8) {
            Button {
                resolveEquipmentLookup(equipmentLookupText)
            } label: {
                Label("Find", systemImage: "magnifyingglass")
            }
            .buttonStyle(.bordered)
            .disabled(equipmentLookupText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("FindEquipmentButton")

            if EquipmentBarcodeScannerAvailability.isSupported {
                Button {
                    showingEquipmentScanner = true
                } label: {
                    Label("Scan", systemImage: "barcode.viewfinder")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("ScanEquipmentButton")
            }

            if locatedEquipmentID != nil || equipmentLookupMessage != nil {
                Button("Clear") {
                    equipmentLookupText = ""
                    equipmentLookupMessage = nil
                    locatedEquipmentID = nil
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func resolveEquipmentLookup(_ rawValue: String) {
        let candidates = equipmentProfiles.map {
            EquipmentCodeCandidate(
                id: $0.id,
                customerID: $0.customer?.id,
                serialNumber: $0.serialNumber
            )
        }

        switch EquipmentCodeLookup.resolve(rawValue, customerID: customer.id, candidates: candidates) {
        case .matched(let equipmentID):
            guard let equipment = customerEquipmentProfiles.first(where: { $0.id == equipmentID }) else {
                locatedEquipmentID = nil
                equipmentLookupMessage = "That equipment record is not available in this customer workspace."
                return
            }
            locatedEquipmentID = equipment.id
            equipmentLookupMessage = "Found \(equipment.displayName). It is shown first below."
        case .ambiguous(let serial, let equipmentIDs):
            locatedEquipmentID = nil
            equipmentLookupMessage = "\(equipmentIDs.count) systems use \(serial). Compare their model and location details, then correct the duplicate serial before relying on a scan."
        case .outsideCustomer:
            locatedEquipmentID = nil
            equipmentLookupMessage = "That code does not belong to this customer. Open the correct customer record before continuing."
        case .notFound:
            locatedEquipmentID = nil
            equipmentLookupMessage = "No system on this customer matches that code. Confirm the serial or add the equipment profile."
        case .empty:
            locatedEquipmentID = nil
            equipmentLookupMessage = "Enter a serial number or scan a code."
        }
    }

    private func maintenanceAgreementStatusColor(_ agreement: RecurringMaintenanceContract) -> Color {
        if agreement.lifecycleStatus == .active && agreement.isExpired { return .orange }
        switch agreement.lifecycleStatus {
        case .draft: return .secondary
        case .pendingApproval: return .orange
        case .active: return .green
        case .renewed: return .secondary
        case .declined, .cancelled: return .red
        }
    }

    private func createMaintenanceAgreement(
        _ submission: MaintenanceAgreementOfferSubmission,
        renewing source: RecurringMaintenanceContract? = nil
    ) {
        guard canEditCustomerRecords else {
            customerActionMessage = "This account can review service agreements but cannot create them."
            return
        }

        let agreement = RecurringMaintenanceContract(
            customer: customer,
            planName: submission.planName,
            schedulePattern: submission.schedulePattern,
            nextDate: submission.nextDate,
            active: false,
            termEndsOn: submission.termEndsOn,
            pricePerVisit: submission.pricePerVisit,
            includedVisitsPerTerm: submission.includedVisitsPerTerm,
            coveredEquipmentIDs: submission.coveredEquipmentIDs
        )
        agreement.configureDraft(
            agreementPrice: submission.agreementPrice,
            billingInterval: submission.billingInterval,
            billingCatalogItemID: submission.billingCatalogItemID,
            billingAnchorDate: submission.billingAnchorDate,
            memberDiscountPercent: submission.memberDiscountPercent,
            autoRenews: submission.autoRenews,
            termsSummary: submission.termsSummary,
            createdByEmail: currentEmail,
            sourceServiceCallID: nil,
            renewalOfContractID: source?.id
        )

        let sourceLifecycleJSON = source?.lifecycleJSON
        let sourceActive = source?.active
        var insertedAgreement = false
        do {
            if let approval = submission.approval {
                agreement.markPendingApproval(offeredByEmail: currentEmail)
                try agreement.recordCustomerApproval(
                    customerName: approval.customerName,
                    method: approval.method,
                    reference: approval.reference,
                    signatureImageBase64: approval.signatureImageBase64,
                    recordedByEmail: currentEmail
                )
            }
            if let source {
                try source.beginRenewal(with: agreement.id, byEmail: currentEmail)
                if submission.approval != nil {
                    try source.markRenewed(by: agreement.id, byEmail: currentEmail)
                }
            }
            modelContext.insert(agreement)
            insertedAgreement = true
            try modelContext.save()
            generateMaintenanceAgreementDocument(agreement)
            if let source {
                generateMaintenanceAgreementDocument(source)
                customerActionMessage = submission.approval == nil
                    ? "Saved renewal draft for \(source.displayName); current coverage remains active until approval."
                    : "Renewed \(source.displayName) with customer approval evidence."
            } else {
                customerActionMessage = submission.approval == nil
                    ? "Saved draft service agreement for \(customer.name)."
                    : "Activated service agreement for \(customer.name) with customer approval evidence."
            }
        } catch {
            if let source {
                source.lifecycleJSON = sourceLifecycleJSON
                source.active = sourceActive ?? source.active
            }
            if insertedAgreement {
                modelContext.delete(agreement)
            }
            customerActionMessage = "Service agreement save failed: \(error.localizedDescription)"
        }
    }

    private func markMaintenanceAgreementPending(_ agreement: RecurringMaintenanceContract) {
        guard canEditCustomerRecords else { return }
        agreement.markPendingApproval(offeredByEmail: currentEmail)
        do {
            try modelContext.save()
            generateMaintenanceAgreementDocument(agreement)
            customerActionMessage = "Marked \(agreement.displayName) pending customer approval."
        } catch {
            customerActionMessage = "Service agreement update failed: \(error.localizedDescription)"
        }
    }

    private func approveMaintenanceAgreement(
        _ agreement: RecurringMaintenanceContract,
        approval: MaintenanceAgreementApprovalSubmission
    ) {
        guard canEditCustomerRecords else { return }
        let agreementLifecycleJSON = agreement.lifecycleJSON
        let agreementActive = agreement.active
        var source: RecurringMaintenanceContract?
        var sourceLifecycleJSON: String?
        var sourceActive: Bool?
        do {
            source = try renewalSource(for: agreement)
            if let source {
                sourceLifecycleJSON = source.lifecycleJSON
                sourceActive = source.active
                try source.validateRenewalCompletion(by: agreement.id)
            }
            if agreement.lifecycleStatus != .pendingApproval {
                agreement.markPendingApproval(offeredByEmail: currentEmail)
            }
            try agreement.recordCustomerApproval(
                customerName: approval.customerName,
                method: approval.method,
                reference: approval.reference,
                signatureImageBase64: approval.signatureImageBase64,
                recordedByEmail: currentEmail
            )
            try source?.markRenewed(by: agreement.id, byEmail: currentEmail)
            try modelContext.save()
            generateMaintenanceAgreementDocument(agreement)
            if let source {
                generateMaintenanceAgreementDocument(source)
                customerActionMessage = "Renewed \(source.displayName) with customer approval evidence."
            } else {
                customerActionMessage = "Activated \(agreement.displayName) with customer approval evidence."
            }
        } catch {
            agreement.lifecycleJSON = agreementLifecycleJSON
            agreement.active = agreementActive
            if let source {
                source.lifecycleJSON = sourceLifecycleJSON
                source.active = sourceActive ?? source.active
            }
            customerActionMessage = "Service agreement approval failed: \(error.localizedDescription)"
        }
    }

    private func cancelMaintenanceAgreement(_ agreement: RecurringMaintenanceContract) {
        guard canEditCustomerRecords else { return }
        let agreementLifecycleJSON = agreement.lifecycleJSON
        let agreementActive = agreement.active
        var source: RecurringMaintenanceContract?
        var sourceLifecycleJSON: String?
        var sourceActive: Bool?
        do {
            source = try renewalSource(for: agreement)
            if let source {
                sourceLifecycleJSON = source.lifecycleJSON
                sourceActive = source.active
                _ = source.clearPendingRenewal(successorID: agreement.id)
            }
            agreement.cancel(byEmail: currentEmail, reason: maintenanceAgreementCancellationReason)
            try modelContext.save()
            generateMaintenanceAgreementDocument(agreement)
            if let source {
                generateMaintenanceAgreementDocument(source)
                customerActionMessage = "Cancelled the renewal draft; \(source.displayName) remains active."
            } else {
                customerActionMessage = "Cancelled \(agreement.displayName) without deleting its visit or approval history."
            }
        } catch {
            agreement.lifecycleJSON = agreementLifecycleJSON
            agreement.active = agreementActive
            if let source {
                source.lifecycleJSON = sourceLifecycleJSON
                source.active = sourceActive ?? source.active
            }
            customerActionMessage = "Service agreement cancellation failed: \(error.localizedDescription)"
        }
        maintenanceAgreementCancellationReason = ""
    }

    private func renewalSource(
        for agreement: RecurringMaintenanceContract
    ) throws -> RecurringMaintenanceContract? {
        guard let sourceID = agreement.lifecycle?.renewalOfContractID else { return nil }
        guard let source = recurringContracts.first(where: {
            $0.id == sourceID && $0.customer.id == customer.id
        }) else {
            throw MaintenanceAgreementLifecycleError.renewalSourceUnavailable
        }
        return source
    }

    private func generateMaintenanceAgreementDocument(_ agreement: RecurringMaintenanceContract) {
        do {
            let url = try CustomerDocumentExporter.exportMaintenanceAgreement(
                agreement,
                equipmentProfiles: customerEquipmentProfiles
            )
            let data = try Data(contentsOf: url)
            let attachment = ServiceDocumentAttachment(
                customer: customer,
                serviceCallID: agreement.lifecycle?.sourceServiceCallID,
                maintenanceContractID: agreement.id,
                kind: .maintenanceAgreement,
                displayName: url.lastPathComponent,
                caption: "Generated \(agreement.lifecycleStatusDisplayName.lowercased()) maintenance agreement PDF",
                localFilePath: url.path,
                contentType: "application/pdf",
                fileSizeBytes: data.count,
                sharedCompanySyncStatus: GunnAireBackendService.isConfigured ? "needs_attention" : nil,
                sharedCompanySyncDetail: GunnAireBackendService.isConfigured
                    ? "Waiting for shared company storage upload."
                    : "Shared company storage is not configured for this build."
            )
            modelContext.insert(attachment)
            agreement.linkGeneratedDocument(attachment.id)
            try modelContext.save()
            AutomaticGoogleDriveArchive.shared.wakeAfterSave(attachment, context: modelContext)
            syncMaintenanceAgreementDocumentIfPossible(attachment, data: data)
        } catch {
            customerActionMessage = "Agreement saved, but its PDF could not be generated: \(error.localizedDescription)"
        }
    }

    private func syncMaintenanceAgreementDocumentIfPossible(
        _ attachment: ServiceDocumentAttachment,
        data: Data
    ) {
        guard GunnAireBackendService.isConfigured else { return }
        let context = modelContext
        let email = AppAccess.normalizedEmail(currentEmail)
        do {
            let upload = try CustomerDocumentUpload(attachment: attachment, customer: customer,
                context: context, data: data) {
                guard modelContext === context,
                      GunnAireCloudKit.usesTestDatabase ||
                        CompanyWorkspaceAccessController.shared.authorizedContainer === context.container,
                      AppAccess.normalizedEmail(currentEmail) == email else { throw GmailDraftError.businessChanged }
                let currentUsers = try context.fetch(FetchDescriptor<AppUser>())
                guard AppAccess.canManageCustomerRecords(email: currentEmail, users: currentUsers) else {
                    throw GmailComposeError.access
                }
            }
            Task { @MainActor in
                await upload.perform { detail in
                    customerActionMessage = "Agreement saved locally. Company storage: \(detail)"
                }
            }
        } catch { return }
    }

    private func recentCustomerJobRow(for call: ServiceCall) -> some View {
        let title = "\(call.type.displayName) • \(call.status.rawValue.capitalized)"
        let scheduled = call.scheduledDate.formatted(date: .abbreviated, time: .shortened)
        let trimmedNotes = call.notes?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
            Text(scheduled)
                .font(.caption)
                .foregroundColor(.secondary)
            if let trimmedNotes, !trimmedNotes.isEmpty {
                Text(trimmedNotes)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            HStack {
                if canViewFinancials {
                    Button("Open Job") {
                        GunnAireAppIntentRouter.storeDocumentationRoute(call.id)
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                }

                Button("Open Schedule") {
                    GunnAireAppIntentRouter.storeScheduleCallRoute(call.id)
                    dismiss()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 2)
    }

    private func openInvoiceBalanceRow(for entry: (invoice: Invoice, balance: Double)) -> some View {
        let invoice = entry.invoice
        let summary = invoice.lineItemSummary.isEmpty
            ? "Invoice \(String(invoice.id.uuidString.prefix(8)))"
            : invoice.lineItemSummary
        let serviceCall = invoice.serviceCallID.flatMap { serviceCallID in
            customerServiceCalls.first { $0.id == serviceCallID }
        }

        return VStack(alignment: .leading, spacing: 4) {
            Text(entry.balance.formatted(.currency(code: "USD")))
                .font(.headline)
            Text("\(invoice.status.capitalized) • \(invoice.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundColor(.secondary)
            Text(summary)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(2)
            HStack {
                Button("Collect Payment") {
                    GunnAireAppIntentRouter.storeFieldPaymentCollectionRoute(invoice.id)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)

                if let serviceCall {
                    Button("Open Job") {
                        GunnAireAppIntentRouter.storeDocumentationRoute(serviceCall.id)
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func customerCommunicationRow(_ communication: CustomerCommunication) -> some View {
        let linkedInvoice = communication.invoiceID.flatMap { id in invoices.first { $0.id == id } }
        let linkedEstimate = communication.estimateID.flatMap { id in estimates.first { $0.id == id } }
        let linkedCall = communication.serviceCallID.flatMap { id in customerServiceCalls.first { $0.id == id } }
        let wasSent = communication.normalizedDeliveryStatus == "sent"
        let needsQuickBooksReview = communication.needsQuickBooksEmailReview()

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Label(needsQuickBooksReview ? "Needs attention" :
                    (communication.normalizedDeliveryStatus == "reviewed_unconfirmed" ?
                        "Reviewed • unconfirmed" : communication.deliveryStatus.capitalized),
                      systemImage: wasSent ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(wasSent ? .green : .orange)
                Text(communication.workflow.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text((communication.deliveredAt ?? communication.createdAt).formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Text(communication.subject)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Text("To: \(communication.recipient)")
                .font(.caption)
                .foregroundColor(.secondary)
            if let actorEmail = communication.actorEmail {
                Text("By \(actorEmail) • \(communication.templateVersion)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if needsQuickBooksReview {
                Text("QuickBooks email acceptance is unconfirmed. Review the original document and its QuickBooks email history before attempting another send.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                if canReviewQuickBooksEmailHistory {
                    Button("I Checked QBO History • Dismiss Alert") {
                        reviewQuickBooksEmailHistory(communication)
                    }
                    .buttonStyle(.bordered)
                    .font(.caption)
                }
            } else if let providerStatusDetail = communication.providerStatusDetail, !wasSent {
                Text(providerStatusDetail)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            if communication.needsSharedCompanySync, GunnAireBackendService.isConfigured {
                Label("Company history sync will retry", systemImage: "arrow.clockwise.circle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            if let providerMessageID = communication.providerMessageID, !providerMessageID.isEmpty {
                Text("Gmail ID: \(providerMessageID)")
                    .font(.caption2.monospaced())
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }
            if !communication.attachmentFileNames.isEmpty {
                Label(communication.attachmentFileNames.joined(separator: ", "), systemImage: "paperclip")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            HStack {
                if linkedInvoice != nil {
                    Button("Invoice") {
                        GunnAireAppIntentRouter.store(.invoices)
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                }
                if linkedEstimate != nil {
                    Button("Estimate") {
                        GunnAireAppIntentRouter.store(.estimates)
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                }
                if let linkedCall {
                    Button("Job") {
                        GunnAireAppIntentRouter.storeDocumentationRoute(linkedCall.id)
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var canReviewQuickBooksEmailHistory: Bool {
        let workspace = CompanyWorkspaceAccessController.shared
        let email = AppAccess.normalizedEmail(currentEmail)
        return !email.isEmpty && workspace.authorizedContainer === modelContext.container &&
            workspace.operationStamp != nil && workspace.verifiedCompanyID != nil &&
            workspace.verifiedRole == .admin &&
            AppAccess.normalizedEmail(workspace.verifiedUser?.email) == email &&
            AppAccess.canAccessSidebarItem(.quickBooksManagement, email: email, users: users)
    }

    private func reviewQuickBooksEmailHistory(_ communication: CustomerCommunication) {
        let workspace = CompanyWorkspaceAccessController.shared
        guard canReviewQuickBooksEmailHistory, let stamp = workspace.operationStamp,
              CustomerDocumentUpload.isCurrentRecord(communication, in: modelContext),
              CustomerDocumentUpload.isCurrentRecord(customer, in: modelContext),
              communication.customer === customer else {
            customerCommunicationReviewMessage = "QuickBooks email review requires the current company administrator session."
            return
        }
        let id = communication.id
        let customerID = customer.id
        let originalStatus = communication.deliveryStatus
        let originalDetail = communication.providerStatusDetail
        let originalDeliveredAt = communication.deliveredAt
        do {
            let rows = try modelContext.fetch(FetchDescriptor<CustomerCommunication>(predicate: #Predicate { $0.id == id }))
            let customers = try modelContext.fetch(FetchDescriptor<Customer>(predicate: #Predicate { $0.id == customerID }))
            guard rows.count == 1, rows.first === communication,
                  customers.count == 1, customers.first === customer,
                  workspace.operationStamp == stamp,
                  canReviewQuickBooksEmailHistory,
                  communication.customer === customer,
                  communication.needsQuickBooksEmailReview(),
                  communication.markQuickBooksEmailReviewed(by: AppAccess.normalizedEmail(currentEmail)) else {
                customerCommunicationReviewMessage = "QuickBooks email history changed. Reopen the customer and review the original attempt."
                return
            }
            do {
                try modelContext.save()
                customerCommunicationReviewMessage = "Review recorded locally. QuickBooks email acceptance remains unconfirmed."
            } catch {
                communication.deliveryStatus = originalStatus
                communication.providerStatusDetail = originalDetail
                communication.deliveredAt = originalDeliveredAt
                customerCommunicationReviewMessage = "QuickBooks email review could not be saved: \(error.localizedDescription)"
            }
        } catch {
            customerCommunicationReviewMessage = "QuickBooks email review could not be loaded: \(error.localizedDescription)"
        }
    }

    private func handleCapturedCustomerImage(_ image: UIImage) {
        let quality: CGFloat = forcedCustomerAttachmentKind?.isDocumentationCritical == true ? 0.95 : 0.84
        guard let data = image.jpegData(compressionQuality: quality) else {
            customerAttachmentMessage = "Could not save the captured photo."
            forcedCustomerAttachmentKind = nil
            return
        }
        saveCustomerAttachment(
            data: data,
            filename: "customer-photo-\(UUID().uuidString).jpg",
            contentType: "image/jpeg"
        )
        forcedCustomerAttachmentKind = nil
    }

    private func handleImportedCustomerFiles(_ result: Result<[URL], Error>) {
        defer { forcedCustomerAttachmentKind = nil }
        switch result {
        case .failure(let error):
            customerAttachmentMessage = "File import failed: \(error.localizedDescription)"
        case .success(let urls):
            guard !urls.isEmpty else { return }
            for url in urls {
                let didStartAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didStartAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                do {
                    let data = try Data(contentsOf: url)
                    saveCustomerAttachment(
                        data: data,
                        filename: url.lastPathComponent.isEmpty ? "customer-document-\(UUID().uuidString)" : url.lastPathComponent,
                        contentType: contentType(for: url)
                    )
                } catch {
                    customerAttachmentMessage = "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
                }
            }
        }
    }

    private func saveCustomerAttachment(data: Data, filename: String, contentType: String) {
        guard canEditCustomerRecords else {
            customerAttachmentMessage = "This account can review customer files but cannot add them."
            return
        }
        do {
            let storedURL = try persistCustomerAttachmentData(data, filename: filename)
            let requestedKind = forcedCustomerAttachmentKind ?? customerAttachmentKind
            let safeRequestedKind = canViewFinancials || !requestedKind.isFinancialCustomerProfileAttachment
                ? requestedKind
                : .customerDocument
            let isImage = contentType.lowercased().hasPrefix("image/")
            let attachmentKind = safeRequestedKind == .customerProfilePhoto && !isImage
                ? .customerDocument
                : safeRequestedKind
            let isProfilePhoto = attachmentKind == .customerProfilePhoto
            let attachment = ServiceDocumentAttachment(
                customer: customer,
                serviceCallID: nil,
                customerEquipmentID: isProfilePhoto ? nil : selectedCustomerAttachmentEquipmentID,
                invoiceID: nil,
                estimateID: nil,
                kind: attachmentKind,
                displayName: filename,
                caption: isProfilePhoto
                    ? (customerAttachmentCaption.nilIfBlank ?? "Customer profile photo")
                    : customerAttachmentCaption.nilIfBlank,
                localFilePath: storedURL.path,
                contentType: contentType,
                fileSizeBytes: data.count
            )
            modelContext.insert(attachment)
            try modelContext.save()
            AutomaticGoogleDriveArchive.shared.wakeAfterSave(attachment, context: modelContext)
            customerAttachmentCaption = ""
            if isProfilePhoto {
                selectedCustomerAttachmentEquipmentID = nil
                customerAttachmentMessage = "Updated profile photo for \(customer.name)."
            } else {
                selectedCustomerAttachmentEquipmentID = nil
                customerAttachmentMessage = "Saved \(filename) to \(customer.name)."
            }
            syncCustomerAttachmentIfPossible(attachment, data: data)
        } catch {
            customerAttachmentMessage = "Attachment save failed: \(error.localizedDescription)"
        }
    }

    private func generateCustomerAccountStatement(emailAfterGeneration: Bool) {
        guard canViewFinancials else {
            customerAttachmentMessage = "This account cannot create customer financial documents."
            return
        }

        do {
            let origin = try GmailDraftBusinessSnapshot.prepareAccountStatement(customer: customer, context: modelContext)
            let statement = origin.statement
            let url = try CustomerDocumentExporter.exportAccountStatement(
                customer: customer,
                snapshot: statement
            )
            let data = try Data(contentsOf: url)
            let statementDate = statement.asOf.formatted(date: .abbreviated, time: .shortened)
            let attachment = ServiceDocumentAttachment(
                customer: customer,
                serviceCallID: nil,
                kind: .customerDocument,
                displayName: url.lastPathComponent,
                caption: "Customer account statement as of \(statementDate)",
                localFilePath: url.path,
                contentType: "application/pdf",
                fileSizeBytes: data.count,
                sharedCompanySyncStatus: GunnAireBackendService.isConfigured ? "needs_attention" : nil,
                sharedCompanySyncDetail: GunnAireBackendService.isConfigured
                    ? "Waiting for shared company storage upload."
                    : "Shared company storage is not configured for this build."
            )
            modelContext.insert(attachment)
            try modelContext.save()
            AutomaticGoogleDriveArchive.shared.wakeAfterSave(attachment, context: modelContext)
            syncCustomerAttachmentIfPossible(attachment, data: data, isAccountStatement: true)

            if emailAfterGeneration {
                guard let recipient = customer.email?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !recipient.isEmpty else {
                    customerAttachmentMessage = "Statement saved. Add a customer email before emailing it."
                    customerAttachmentPreviewURL = url
                    return
                }
                guard customer.allowsTransactionalEmail else {
                    customerAttachmentMessage = "Statement saved. Service and billing email is disabled in Contact Preferences."
                    customerAttachmentPreviewURL = url
                    return
                }
                let business = GmailBusinessContext(customerID: customer.id, workflow: .accountStatement)
                try GmailDraftBusinessSnapshot.validate(origin.sourceSnapshot, business: business, context: modelContext)
                let balance = statement.totalBalance.formatted(.currency(code: "USD"))
                GunnAireAppIntentRouter.storeMailDraftRoute(
                    to: recipient,
                    subject: "GunnAire account statement - \(customer.name)",
                    body: """
                    Hello \(customer.name),

                    Attached is your GunnAire statement showing a recorded open-invoice balance of \(balance) as of \(statementDate).

                    The statement includes its balance sources and scope. Please let us know if you have a payment or credit that is not reflected.

                    Please reply with any questions.

                    Thank you,
                    GunnAire
                    """,
                    attachmentPaths: [url.path],
                    customerID: customer.id,
                    workflow: .accountStatement,
                    sourceSnapshot: origin.sourceSnapshot
                )
                dismiss()
            } else {
                customerAttachmentPreviewURL = url
                customerAttachmentMessage = "Generated and saved the current account statement."
            }
        } catch {
            customerAttachmentMessage = "Account statement could not be generated: \(error.localizedDescription)"
        }
    }

    private func beginDirectProfilePhotoCapture() {
        forcedCustomerAttachmentKind = .customerProfilePhoto
        selectedCustomerAttachmentEquipmentID = nil
        showingCustomerCamera = true
    }

    private func beginDirectProfilePhotoImport() {
        forcedCustomerAttachmentKind = .customerProfilePhoto
        selectedCustomerAttachmentEquipmentID = nil
        showingCustomerFileImporter = true
    }

    private func persistCustomerAttachmentData(_ data: Data, filename: String) throws -> URL {
        let documentsURL = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let folderURL = documentsURL.appendingPathComponent("GunnAire Attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let fileURL = folderURL.appendingPathComponent("\(UUID().uuidString)-\(sanitizeAttachmentFilename(filename))")
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private func sanitizeAttachmentFilename(_ filename: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._- "))
        let sanitized = filename.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let value = String(sanitized).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "customer-attachment" : value
    }

    private func syncCustomerAttachmentIfPossible(
        _ attachment: ServiceDocumentAttachment, data: Data, isAccountStatement: Bool = false
    ) {
        let context = modelContext
        guard GunnAireBackendService.isConfigured,
              GunnAireCloudKit.usesTestDatabase ||
                CompanyWorkspaceAccessController.shared.authorizedContainer === context.container,
              CustomerDocumentUpload.isCurrentRecord(attachment, in: context),
              CustomerDocumentUpload.isCurrentRecord(customer, in: context) else { return }
        let email = AppAccess.normalizedEmail(currentEmail)
        let requiresFinancialAccess = isAccountStatement || attachment.kind.isFinancialCustomerProfileAttachment
        do {
            let validateAccess = { @MainActor in
                guard modelContext === context,
                      GunnAireCloudKit.usesTestDatabase ||
                        CompanyWorkspaceAccessController.shared.authorizedContainer === context.container,
                      AppAccess.normalizedEmail(currentEmail) == email else { throw GmailDraftError.businessChanged }
                let currentUsers = try context.fetch(FetchDescriptor<AppUser>())
                guard (isAccountStatement || AppAccess.canManageCustomerRecords(email: currentEmail, users: currentUsers)),
                      (!requiresFinancialAccess || AppAccess.canViewBillingFinancialDetails(email: currentEmail, users: currentUsers)) else {
                    throw GmailComposeError.access
                }
            }
            try validateAccess()
            let linkedCallID = attachment.serviceCallID
            let matchingCalls = linkedCallID.map { id in
                serviceCalls.filter { CustomerDocumentUpload.isCurrentRecord($0, in: context) && $0.id == id }
            } ?? []
            guard linkedCallID == nil || matchingCalls.count == 1 else { return }
            let linkedCall = matchingCalls.first
            guard linkedCall == nil || linkedCall?.customer === customer else { return }
            let linkedCallPersistentID = linkedCall?.persistentModelID
            let linkedCallEquipmentID = linkedCall?.customerEquipmentID
            let equipmentID = attachment.customerEquipmentID ?? linkedCallEquipmentID
            let matchingEquipment = equipmentID.map { id in
                equipmentProfiles.filter { CustomerDocumentUpload.isCurrentRecord($0, in: context) && $0.id == id }
            } ?? []
            guard equipmentID == nil || matchingEquipment.count == 1 else { return }
            let equipment = matchingEquipment.first
            guard equipment == nil || equipment?.customer === customer else { return }
            let equipmentPersistentID = equipment?.persistentModelID
            let equipmentName = equipment?.displayName
            let upload = try CustomerDocumentUpload(attachment: attachment, customer: customer,
                context: context, data: data, equipmentName: equipmentName) {
                try validateAccess()
                if let linkedCall {
                    guard CustomerDocumentUpload.isCurrentRecord(linkedCall, in: context),
                          linkedCall.persistentModelID == linkedCallPersistentID, linkedCall.id == linkedCallID,
                          linkedCall.customer === customer, linkedCall.customerEquipmentID == linkedCallEquipmentID else {
                        throw GmailDraftError.businessChanged
                    }
                }
                if let equipment {
                    guard CustomerDocumentUpload.isCurrentRecord(equipment, in: context),
                          equipment.persistentModelID == equipmentPersistentID, equipment.id == equipmentID,
                          equipment.customer === customer, equipment.displayName == equipmentName else {
                        throw GmailDraftError.businessChanged
                    }
                }
            }
            Task { @MainActor in
                await upload.perform { detail in
                    customerAttachmentMessage = "Attachment saved locally. Company storage: \(detail)"
                }
            }
        } catch { return }
    }

    private func refreshSharedCustomerDocuments() async {
        guard GunnAireBackendService.isConfigured else {
            sharedCustomerDocumentsMessage = "Shared company storage is not configured."
            return
        }
        isLoadingSharedCustomerDocuments = true
        defer { isLoadingSharedCustomerDocuments = false }
        do {
            sharedCustomerDocuments = try await GunnAireBackendService.fetchDocuments()
            sharedCustomerDocumentsMessage = "Loaded \(matchingSharedCustomerDocuments.count) shared company document\(matchingSharedCustomerDocuments.count == 1 ? "" : "s") for this customer."
        } catch {
            sharedCustomerDocumentsMessage = "Shared document refresh failed: \(error.localizedDescription)"
        }
    }

    private func removeCustomerAttachment(_ attachment: ServiceDocumentAttachment) {
        guard canEditCustomerRecords else {
            customerAttachmentMessage = "This account can review customer files but cannot remove them."
            return
        }
        let fileURL = attachment.localFileURL
        modelContext.delete(attachment)
        try? modelContext.save()
        try? FileManager.default.removeItem(at: fileURL)
        customerAttachmentMessage = "Removed attachment from \(customer.name)."
    }

    private func contentType(for url: URL) -> String {
        if let type = UTType(filenameExtension: url.pathExtension),
           let mimeType = type.preferredMIMEType {
            return mimeType
        }
        return "application/octet-stream"
    }

    @ViewBuilder
    private func customerAttachmentGroup(_ title: String, attachments: [ServiceDocumentAttachment]) -> some View {
        if !attachments.isEmpty {
            DisclosureGroup("\(title) (\(attachments.count))") {
                ForEach(attachments) { attachment in
                    customerAttachmentRow(attachment)
                }
            }
        }
    }

    @ViewBuilder
    private func customerEquipmentAttachmentHistory() -> some View {
        if !equipmentAttachmentGroups.isEmpty {
            DisclosureGroup("Equipment File History (\(equipmentAttachmentGroups.count))") {
                ForEach(equipmentAttachmentGroups) { group in
                    DisclosureGroup {
                        Text(group.summary)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if let latestDate = group.latestAttachmentDate {
                            Text("Latest file: \(latestDate.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        ForEach(group.attachments) { attachment in
                            customerAttachmentRow(attachment)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(group.equipment.displayName) (\(group.attachments.count))")
                            Text(group.summary)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func sharedCustomerDocumentRow(_ document: BackendDocumentRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: document.contentType.lowercased().hasPrefix("image/") ? "photo" : "externaldrive.badge.checkmark")
                .foregroundColor(Color.brandGold)
                .frame(width: 42, height: 42)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(document.filename)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(sharedDocumentKindLabel(document.kind))
                    .font(.caption)
                    .foregroundColor(.secondary)
                if let createdAt = document.createdAt, !createdAt.isEmpty {
                    Text("Uploaded: \(sharedDocumentDisplayDate(createdAt))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                if let serviceCallID = document.serviceCallID, !serviceCallID.isEmpty {
                    Text("Job file: \(serviceCallID.prefix(8))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                if let invoiceID = document.invoiceID?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !invoiceID.isEmpty {
                    Text("Invoice file: \(invoiceID.prefix(8))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                if let estimateID = document.estimateID?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !estimateID.isEmpty {
                    Text("Estimate file: \(estimateID.prefix(8))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                if let equipmentLabel = sharedDocumentEquipmentLabel(document) {
                    Text(equipmentLabel)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Text("Synced to company storage")
                    .font(.caption2)
                    .foregroundColor(.green)
                Button(downloadingSharedDocumentID == document.id ? "Downloading..." : "Download & Open") {
                    Task {
                        await downloadSharedCustomerDocument(document)
                    }
                }
                .buttonStyle(.bordered)
                .font(.caption)
                .disabled(downloadingSharedDocumentID != nil)
            }
            Spacer()
        }
        .padding(.vertical, 3)
    }

    private func downloadSharedCustomerDocument(_ document: BackendDocumentRecord) async {
        downloadingSharedDocumentID = document.id
        defer { downloadingSharedDocumentID = nil }
        do {
            let data = try await GunnAireBackendService.downloadDocument(id: document.id)
            let cachedURL = try persistSharedCustomerDocument(data, document: document)
            hydrateSharedCustomerDocumentAttachment(document, cachedURL: cachedURL, fileSizeBytes: data.count)
            customerAttachmentPreviewURL = cachedURL
            sharedCustomerDocumentsMessage = "Downloaded \(document.filename)."
        } catch {
            sharedCustomerDocumentsMessage = "Shared document download failed: \(error.localizedDescription)"
        }
    }

    private func persistSharedCustomerDocument(_ data: Data, document: BackendDocumentRecord) throws -> URL {
        let documentsURL = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let folderURL = documentsURL.appendingPathComponent("GunnAire Shared Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let fileURL = folderURL.appendingPathComponent("\(document.id)-\(sanitizeAttachmentFilename(document.filename))")
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private func hydrateSharedCustomerDocumentAttachment(
        _ document: BackendDocumentRecord,
        cachedURL: URL,
        fileSizeBytes: Int
    ) {
        let attachment = ServiceDocumentAttachment.localAttachment(
            from: document,
            existingAttachments: documentAttachments,
            customer: customer,
            serviceCallID: document.serviceCallUUID,
            customerEquipmentID: document.customerEquipmentUUID,
            localFilePath: cachedURL.path,
            fileSizeBytes: fileSizeBytes
        )
        if attachment.modelContext == nil {
            modelContext.insert(attachment)
        }
        try? modelContext.save()
    }

    private func sharedDocumentKindLabel(_ kind: String) -> String {
        ServiceDocumentAttachmentKind(rawValue: kind)?.label ??
            kind.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private func sharedDocumentEquipmentLabel(_ document: BackendDocumentRecord) -> String? {
        if let equipmentName = document.equipmentName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !equipmentName.isEmpty {
            return "Equipment: \(equipmentName)"
        }
        if let equipmentID = document.customerEquipmentID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !equipmentID.isEmpty {
            return "Equipment ID: \(equipmentID.prefix(8))"
        }
        return nil
    }

    private func sharedDocumentDisplayDate(_ value: String) -> String {
        let date = ISO8601DateFormatter().date(from: value) ?? Date(timeIntervalSince1970: 0)
        return Self.sharedDocumentDateFormatter.string(from: date)
    }

    private static let sharedDocumentDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private func customerAttachmentRow(_ attachment: ServiceDocumentAttachment) -> some View {
        HStack(alignment: .top, spacing: 10) {
            customerAttachmentThumbnail(for: attachment)
            VStack(alignment: .leading, spacing: 3) {
                Text(attachment.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(attachment.kind.label)
                    .font(.caption)
                    .foregroundColor(.secondary)
                ForEach(attachment.customerProfileDetailLines(
                    serviceCalls: serviceCalls,
                    invoices: invoices,
                    estimates: estimates,
                    equipmentProfiles: equipmentProfiles,
                    canViewFinancials: canViewFinancials
                ), id: \.self) { line in
                    Text(line)
                        .font(.caption2)
                        .foregroundColor(line.localizedCaseInsensitiveContains("failed") ? .orange : .secondary)
                        .lineLimit(2)
                }
                if let caption = attachment.caption, !caption.isEmpty {
                    Text(caption)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 12) {
                    Button {
                        previewCustomerAttachment(attachment)
                    } label: {
                        Label("Preview", systemImage: attachment.isImage ? "photo" : "doc.text.magnifyingglass")
                    }

                    if FileManager.default.fileExists(atPath: attachment.localFileURL.path) {
                        ShareLink(item: attachment.localFileURL) { Label("Share", systemImage: "square.and.arrow.up") }
                    } else {
                        Button { previewCustomerAttachment(attachment) } label: {
                            Label("Open to Share", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                .font(.caption)
            }
            Spacer()
            if canEditCustomerRecords {
                Button(role: .destructive) {
                    removeCustomerAttachment(attachment)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Delete attachment")
            }
        }
        .padding(.vertical, 3)
    }

    private func previewCustomerAttachment(_ attachment: ServiceDocumentAttachment) {
        // A retained original is read, verified and staged off the main actor.
        Task { @MainActor in
            do {
                customerAttachmentPreviewURL = try await QBODocumentNativeWorkflow.previewURL(for: attachment, context: modelContext)
                customerAttachmentMessage = nil
            } catch { customerAttachmentMessage = QBODocumentNativeWorkflow.message(error) }
        }
    }

    @ViewBuilder
    private func customerAttachmentThumbnail(for attachment: ServiceDocumentAttachment) -> some View {
        if attachment.isImage,
           let image = UIImage(contentsOfFile: attachment.localFilePath) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color(.separator), lineWidth: 0.5)
                )
                .accessibilityLabel("Attachment preview")
        } else {
            Image(systemName: attachment.isImage ? "photo" : "doc")
                .foregroundColor(Color.brandGold)
                .frame(width: 56, height: 56)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel(attachment.isImage ? "Photo attachment" : "Document attachment")
        }
    }

    private var customerRecordEdit: CustomerRecordEdit {
        CustomerRecordEdit(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            address: address.nilIfBlank,
            email: email.nilIfBlank,
            phone: phone.nilIfBlank,
            allowsTransactionalEmail: allowsTransactionalEmail,
            allowsServiceText: allowsServiceText,
            allowsMarketing: allowsMarketing,
            preferredContactMethod: preferredContactMethod
        )
    }

    private func requestCustomerSave() {
        guard canEditCustomerRecords else { return }
        if let location = customerRecordEdit.outdatedPrimaryLocation(for: customer, in: serviceLocations) {
            serviceLocationNeedingChoice = location
        } else {
            saveCustomerRecord(updating: nil)
        }
    }

    private func saveCustomerRecord(updating location: CustomerServiceLocation?) {
        guard canEditCustomerRecords else { return }
        do {
            try customerRecordEdit.save(to: customer, updating: location, context: modelContext)
            dismiss()
        } catch {
            customerActionMessage = "Your last changes were not saved."
            customerSaveFailure = "Your changes are still on this screen. Try Save again. \(error.localizedDescription)"
        }
    }

    private func saveServiceLocation() {
        guard canEditCustomerRecords else { return }
        let trimmedAddress = newServiceLocationAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty else { return }

        if let duplicate = CustomerServiceLocationPolicy.matchingLocation(
            address: trimmedAddress,
            customerID: customer.id,
            in: serviceLocations
        ), duplicate.id != editingServiceLocationID {
            customerActionMessage = "That service address is already saved as \(duplicate.displayName)."
            return
        }

        let location: CustomerServiceLocation
        if let editingServiceLocationID,
           let existing = customerServiceLocations.first(where: { $0.id == editingServiceLocationID }) {
            location = existing
        } else {
            location = CustomerServiceLocation(
                customer: customer,
                name: "",
                address: trimmedAddress
            )
            modelContext.insert(location)
        }

        let trimmedName = newServiceLocationName.trimmingCharacters(in: .whitespacesAndNewlines)
        location.name = trimmedName.isEmpty
            ? (customerServiceLocations.isEmpty ? "Primary Service Location" : "Service Location")
            : trimmedName
        location.address = trimmedAddress
        location.contactName = newServiceLocationContactName.nilIfBlank
        location.contactPhone = newServiceLocationContactPhone.nilIfBlank
        location.accessNotes = newServiceLocationAccessNotes.nilIfBlank
        location.isActive = true
        location.updatedAt = Date()

        if newServiceLocationIsPrimary || customerServiceLocations.filter({ $0.id != location.id && $0.isActive }).isEmpty {
            CustomerServiceLocationPolicy.setPrimary(location, among: customerServiceLocations + [location])
        }
        do {
            try modelContext.save()
        } catch {
            // Keep the editor open on this same location, so another attempt
            // saves it instead of finding a duplicate address.
            editingServiceLocationID = location.id
            customerActionMessage = "Could not save this service location. Try again. \(error.localizedDescription)"
            return
        }
        customerActionMessage = "Saved service location \(location.displayName)."
        resetServiceLocationEditor()
    }

    private func beginEditingServiceLocation(_ location: CustomerServiceLocation) {
        editingServiceLocationID = location.id
        newServiceLocationName = location.name
        newServiceLocationAddress = location.address
        newServiceLocationContactName = location.contactName ?? ""
        newServiceLocationContactPhone = location.contactPhone ?? ""
        newServiceLocationAccessNotes = location.accessNotes ?? ""
        newServiceLocationIsPrimary = location.isPrimary
        customerActionMessage = "Editing \(location.displayName)."
    }

    private func resetServiceLocationEditor() {
        editingServiceLocationID = nil
        newServiceLocationName = ""
        newServiceLocationAddress = ""
        newServiceLocationContactName = ""
        newServiceLocationContactPhone = ""
        newServiceLocationAccessNotes = ""
        newServiceLocationIsPrimary = false
    }

    private func setServiceLocation(_ location: CustomerServiceLocation, active: Bool) {
        guard canEditCustomerRecords else { return }
        location.isActive = active
        location.updatedAt = Date()
        if !active, location.isPrimary,
           let replacement = customerServiceLocations.first(where: { $0.id != location.id && $0.isActive }) {
            CustomerServiceLocationPolicy.setPrimary(replacement, among: customerServiceLocations)
        } else if active,
                  customerServiceLocations.first(where: { $0.isActive && $0.isPrimary }) == nil {
            CustomerServiceLocationPolicy.setPrimary(location, among: customerServiceLocations)
        }
        try? modelContext.save()
        customerActionMessage = "\(active ? "Reactivated" : "Deactivated") \(location.displayName). Existing jobs keep their saved address."
    }

    private func addCustomerEquipmentProfile() {
        guard canEditCustomerRecords else {
            customerActionMessage = "This account can review installed systems but cannot change them."
            return
        }
        let trimmedName = newEquipmentName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        if let validationMessage = newEquipmentLifecycleSnapshot.validationMessage {
            customerActionMessage = validationMessage
            return
        }
        let equipment: CustomerEquipment
        if let editingEquipmentID,
           let existing = equipmentProfiles.first(where: { $0.id == editingEquipmentID && $0.customer?.id == customer.id }) {
            equipment = existing
        } else {
            equipment = CustomerEquipment(customer: customer, name: trimmedName)
            modelContext.insert(equipment)
        }

        equipment.updateFrom(
            serviceLocationID: selectedEquipmentServiceLocationID,
            equipmentType: newEquipmentType,
            name: trimmedName,
            manufacturer: newEquipmentManufacturer.nilIfBlank,
            modelNumber: newEquipmentModel.nilIfBlank,
            serialNumber: newEquipmentSerial.nilIfBlank,
            location: newEquipmentLocation.nilIfBlank,
            installDate: includeNewEquipmentInstallDate ? newEquipmentInstallDate : nil,
            warrantyExpiration: includeNewEquipmentWarranty ? newEquipmentWarranty : nil,
            filterSize: newEquipmentFilterSize.nilIfBlank,
            notes: newEquipmentNotes.nilIfBlank,
            isActive: true
        )
        try? modelContext.save()
        let action = editingEquipmentID == nil ? "Added" : "Updated"
        resetEquipmentEditor()
        customerActionMessage = "\(action) equipment profile for \(customer.name)."
    }

    private func beginAddingEquipment() {
        resetEquipmentEditor()
        isEquipmentEditorPresented = true
        customerActionMessage = "Add the installed-system details, then save the equipment profile."
    }

    private func beginEditingEquipment(_ equipment: CustomerEquipment) {
        isEquipmentEditorPresented = true
        editingEquipmentID = equipment.id
        newEquipmentType = equipment.equipmentType ?? .splitSystemAC
        newEquipmentName = equipment.name
        newEquipmentManufacturer = equipment.manufacturer ?? ""
        newEquipmentModel = equipment.modelNumber ?? ""
        newEquipmentSerial = equipment.serialNumber ?? ""
        newEquipmentLocation = equipment.location ?? ""
        selectedEquipmentServiceLocationID = equipment.serviceLocationID
        newEquipmentFilterSize = equipment.filterSize ?? ""
        newEquipmentNotes = equipment.notes ?? ""
        if let installDate = equipment.installDate {
            includeNewEquipmentInstallDate = true
            newEquipmentInstallDate = installDate
        } else {
            includeNewEquipmentInstallDate = false
            newEquipmentInstallDate = Date()
        }
        if let warrantyExpiration = equipment.warrantyExpiration {
            includeNewEquipmentWarranty = true
            newEquipmentWarranty = warrantyExpiration
        } else {
            includeNewEquipmentWarranty = false
            newEquipmentWarranty = Date()
        }
        customerActionMessage = "Editing \(equipment.name)."
    }

    private func applyEquipmentNameplateDraft(_ draft: EquipmentNameplateDraft) {
        let manufacturer = draft.manufacturer.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = draft.modelNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let serial = draft.serialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manufacturer.isEmpty { newEquipmentManufacturer = manufacturer }
        if !model.isEmpty { newEquipmentModel = model }
        if !serial.isEmpty { newEquipmentSerial = serial }
        customerActionMessage = "Applied \(draft.suggestedValueCount) reviewed data-plate value\(draft.suggestedValueCount == 1 ? "" : "s") to the equipment editor. Save the profile when the remaining details are correct."
    }

    private func resetEquipmentEditor() {
        isEquipmentEditorPresented = false
        editingEquipmentID = nil
        newEquipmentType = .splitSystemAC
        newEquipmentName = ""
        newEquipmentManufacturer = ""
        newEquipmentModel = ""
        newEquipmentSerial = ""
        newEquipmentLocation = ""
        selectedEquipmentServiceLocationID = nil
        newEquipmentFilterSize = ""
        newEquipmentNotes = ""
        includeNewEquipmentInstallDate = false
        newEquipmentInstallDate = Date()
        includeNewEquipmentWarranty = false
        newEquipmentWarranty = Date()
    }

    private func removeEquipmentProfile(_ equipment: CustomerEquipment) {
        guard canEditCustomerRecords else {
            customerActionMessage = "This account can review installed systems but cannot remove them."
            return
        }
        let preservedAttachmentCount = ServiceDocumentAttachment.equipmentAttachments(
            for: equipment,
            in: documentAttachments,
            serviceCalls: serviceCalls
        ).count
        ServiceDocumentAttachment.detachEquipmentProfileLinks(
            for: equipment,
            from: documentAttachments,
            serviceCalls: serviceCalls
        )
        for call in serviceCalls where call.customerEquipmentID == equipment.id {
            call.customerEquipmentID = nil
        }
        modelContext.delete(equipment)
        try? modelContext.save()
        if editingEquipmentID == equipment.id {
            resetEquipmentEditor()
        }
        customerActionMessage = preservedAttachmentCount > 0
            ? "Deleted equipment profile from \(customer.name). Preserved \(preservedAttachmentCount) linked file\(preservedAttachmentCount == 1 ? "" : "s") under the customer."
            : "Deleted equipment profile from \(customer.name)."
    }

    private func deleteCustomer() {
        guard canDeleteCustomerRecords else {
            customerActionMessage = "Only an administrator can remove a customer record."
            return
        }
        _ = CustomerDataMaintenance.deleteCustomer(
            customer,
            modelContext: modelContext,
            serviceCalls: serviceCalls,
            estimates: estimates,
            invoices: invoices,
            payments: payments,
            contracts: recurringContracts,
            timeEntries: timeEntries,
            documentAttachments: documentAttachments,
            equipmentProfiles: equipmentProfiles,
            serviceLocations: serviceLocations,
            customerCommunications: customerCommunications,
            operationalAlerts: operationalAlerts,
            businessTasks: businessTasks,
            businessTaskEvents: businessTaskEvents
        )
        try? modelContext.save()
        dismiss()
    }

    private func syncCustomerToQuickBooks() {
        guard canSyncCustomerRecords else {
            customerActionMessage = "Only an administrator can sync customer records to QuickBooks."
            return
        }
        guard QuickBooksDataAPI.shared.isAuthenticated else {
            customerActionMessage = "Connect QuickBooks before syncing this customer."
            return
        }
        guard !isSyncingCustomer else { return }
        do {
            let owner = try CustomerPublicationWorkflow(customer: customer, context: modelContext, api: .shared)
            customerPublicationOwner = owner
            isSyncingCustomer = true
            customerActionMessage = "Reconciling the saved customer with QuickBooks…"
            Task { @MainActor in
                defer { isSyncingCustomer = false; customerPublicationOwner = nil }
                do {
                    try await owner.publish()
                    customerActionMessage = "Customer linked to QuickBooks. Saved contact details were kept."
                } catch { customerActionMessage = error.localizedDescription }
            }
        } catch { customerActionMessage = error.localizedDescription }
    }

    private func perform(_ action: CustomerIntelligenceAction) {
        switch action {
        case .collectPayment(let invoiceID):
            GunnAireAppIntentRouter.storeFieldPaymentCollectionRoute(invoiceID)
            dismiss()
        case .openDocumentation(let serviceCallID):
            GunnAireAppIntentRouter.storeDocumentationRoute(serviceCallID)
            dismiss()
        case .openSchedule(let serviceCallID):
            GunnAireAppIntentRouter.storeScheduleCallRoute(serviceCallID)
            dismiss()
        case .reviewInvoices:
            GunnAireAppIntentRouter.store(.invoices)
        case .openPayments:
            GunnAireAppIntentRouter.store(.payments)
            dismiss()
        case .completeProfile, .openCustomer:
            break
        }
    }
}

private struct CustomerAttachmentCameraPicker: UIViewControllerRepresentable {
    let sourceType: UIImagePickerController.SourceType
    let onImagePicked: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = sourceType
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let parent: CustomerAttachmentCameraPicker

        init(_ parent: CustomerAttachmentCameraPicker) {
            self.parent = parent
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImagePicked(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

private struct TechnicianEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let technician: Technician
    let serviceCalls: [ServiceCall]

    @State private var name: String
    @State private var calendarEmail: String
    @State private var supportedEquipmentTypes: Set<HVACEquipmentType>
    @State private var qualificationNotes: String
    @State private var tracksQualificationReview: Bool
    @State private var qualificationReviewedAt: Date
    @State private var qualificationReviewDueAt: Date
    @State private var qualificationReviewedByEmail: String
    @State private var serviceAreas: String
    @State private var laborCostPerHour: String
    @State private var saveError: String?

    private let reviewerEmail: String

    init(technician: Technician, reviewerEmail: String, serviceCalls: [ServiceCall]) {
        let review = technician.qualificationReview
        let today = Calendar.current.startOfDay(for: Date())
        self.technician = technician
        self.serviceCalls = serviceCalls
        self.reviewerEmail = AppAccess.normalizedEmail(reviewerEmail)
        _name = State(initialValue: technician.name)
        _calendarEmail = State(initialValue: technician.contactInfo ?? "")
        _supportedEquipmentTypes = State(initialValue: technician.supportedEquipmentTypes)
        _qualificationNotes = State(initialValue: technician.qualificationNotes ?? "")
        _tracksQualificationReview = State(initialValue: review.isTracked)
        _qualificationReviewedAt = State(initialValue: review.reviewedAt ?? today)
        _qualificationReviewDueAt = State(
            initialValue: review.reviewDueAt ?? Calendar.current.date(byAdding: .year, value: 1, to: today) ?? today
        )
        _qualificationReviewedByEmail = State(initialValue: review.reviewedByEmail ?? AppAccess.normalizedEmail(reviewerEmail))
        _serviceAreas = State(initialValue: technician.serviceAreas.joined(separator: ", "))
        _laborCostPerHour = State(initialValue: technician.laborCostPerHour.map { String(format: "%.2f", $0) } ?? "")
        _saveError = State(initialValue: nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Technician name", text: $name)
                TextField("Calendar ID or email", text: $calendarEmail)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                Section("Internal Job Costing") {
                    TextField("Loaded labor cost per hour", text: $laborCostPerHour)
                        .keyboardType(.decimalPad)
                    Text("Used only in internal job-cost reporting after completed time is recorded. It is never shown on customer estimates or invoices.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("QuickBooks Time") {
                    NavigationLink("Review QuickBooks Worker") {
                        SharedTimeWorkerReview(
                            workerEmail: AppAccess.normalizedEmail(technician.contactInfo), workerName: technician.name,
                            suggestedKind: technician.quickBooksTimeEntityKind == .vendor ? "Vendor" : "Employee",
                            suggestedID: technician.quickBooksTimeEntityRef ?? "", technician: technician)
                    }
                    .disabled(!canReviewSavedWorker)
                    .accessibilityIdentifier("TechnicianQBOTimeWorkerReview")
                    Text(canReviewSavedWorker
                         ? "An administrator checks the worker in the business QuickBooks account. Saved legacy IDs are suggestions, not confirmed mappings."
                         : "Save the technician's name and business email before reviewing the QuickBooks worker.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Equipment Qualifications") {
                    Text("Leave all unchecked when qualifications have not yet been verified. Dispatch will show a review cue rather than block assignment.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(HVACEquipmentType.allCases) { type in
                        Toggle(type.displayName, isOn: Binding(
                            get: { supportedEquipmentTypes.contains(type) },
                            set: { isSupported in
                                if isSupported {
                                    supportedEquipmentTypes.insert(type)
                                } else {
                                    supportedEquipmentTypes.remove(type)
                                }
                            }
                        ))
                    }
                    TextField("Qualification notes", text: $qualificationNotes, axis: .vertical)
                        .lineLimit(2...4)

                    DisclosureGroup {
                        Toggle("Track qualification review", isOn: $tracksQualificationReview)
                            .accessibilityIdentifier("QualificationReviewToggle")
                        if tracksQualificationReview {
                            DatePicker(
                                "Reviewed",
                                selection: $qualificationReviewedAt,
                                displayedComponents: .date
                            )
                            .accessibilityIdentifier("QualificationReviewedAt")
                            DatePicker(
                                "Review due",
                                selection: $qualificationReviewDueAt,
                                displayedComponents: .date
                            )
                            .accessibilityIdentifier("QualificationReviewDueAt")
                            if !qualificationReviewedByEmail.isEmpty {
                                LabeledContent("Reviewed by", value: qualificationReviewedByEmail)
                                    .font(.caption)
                            }
                            Text("This records when the equipment selections were reviewed. It does not replace licensing or manufacturer certification.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Optional review dates prevent an old equipment-skill profile from silently ranking as current in Dispatch.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Qualification Review")
                            Text(qualificationReviewStatus)
                                .font(.caption)
                                .foregroundStyle(qualificationReviewNeedsAttention ? .orange : .secondary)
                                .accessibilityIdentifier("QualificationReviewStatus")
                        }
                    }
                    .onChange(of: tracksQualificationReview) { _, isTracked in
                        if isTracked && qualificationReviewedByEmail.isEmpty {
                            qualificationReviewedByEmail = reviewerEmail
                        }
                    }
                }
                Section("Dispatch Service Areas") {
                    TextField("Cities, ZIP codes, or territories", text: $serviceAreas, axis: .vertical)
                        .lineLimit(2...3)
                    Text("Separate entries with commas. Dispatch uses these as a visible recommendation only; office staff can always assign outside an area.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let saveError {
                    Section {
                        Text(saveError)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("TechnicianSaveError")
                    }
                }
            }
            .navigationTitle("Edit Technician")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let previousName = technician.name
                        let previousEquipmentTypes = technician.supportedEquipmentTypes
                        let previousReview = technician.qualificationReview
                        let previousNotes = technician.qualificationNotes
                        let previousServiceAreas = technician.serviceAreas
                        let previousLaborCost = technician.laborCostPerHour
                        technician.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        technician.updateEquipmentQualifications(
                            supportedEquipmentTypes,
                            reviewedAt: tracksQualificationReview ? qualificationReviewedAt : nil,
                            reviewDueAt: tracksQualificationReview ? qualificationReviewDueAt : nil,
                            reviewedByEmail: tracksQualificationReview ? qualificationReviewedByEmail : nil
                        )
                        technician.qualificationNotes = qualificationNotes.nilIfBlank
                        technician.serviceAreas = Technician.serviceAreas(from: serviceAreas)
                        technician.laborCostPerHour = Double(laborCostPerHour.trimmingCharacters(in: .whitespacesAndNewlines))
                        do {
                            let affected = try TechnicianCalendarInvitationRecovery.save(
                                email: calendarEmail,
                                for: technician,
                                calls: serviceCalls,
                                context: modelContext
                            )
                            saveError = nil
                            if affected > 0 {
                                AutomaticOutboundSync.shared.recoverCalendar(
                                    context: modelContext, auth: GoogleAuthManager.shared)
                            }
                            dismiss()
                        } catch {
                            technician.name = previousName
                            technician.updateEquipmentQualifications(
                                previousEquipmentTypes,
                                reviewedAt: previousReview.reviewedAt,
                                reviewDueAt: previousReview.reviewDueAt,
                                reviewedByEmail: previousReview.reviewedByEmail
                            )
                            technician.qualificationNotes = previousNotes
                            technician.serviceAreas = previousServiceAreas
                            technician.laborCostPerHour = previousLaborCost
                            saveError = "Technician changes could not be saved. Try again."
                        }
                    }
                    .disabled(
                        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        qualificationReviewValidationMessage != nil
                    )
                }
            }
        }
        .tint(Color.brandGold)
    }

    private var draftQualificationReview: TechnicianQualificationReview {
        TechnicianQualificationReview(
            reviewedAt: tracksQualificationReview ? qualificationReviewedAt : nil,
            reviewDueAt: tracksQualificationReview ? qualificationReviewDueAt : nil,
            reviewedByEmail: tracksQualificationReview ? qualificationReviewedByEmail : nil
        )
    }

    private var canReviewSavedWorker: Bool {
        SharedTimeError.validEmail(AppAccess.normalizedEmail(technician.contactInfo)) &&
        AppAccess.normalizedEmail(calendarEmail) == AppAccess.normalizedEmail(technician.contactInfo) &&
        name.trimmingCharacters(in: .whitespacesAndNewlines) == technician.name
    }

    private var qualificationReviewValidationMessage: String? {
        guard tracksQualificationReview else { return nil }
        guard !supportedEquipmentTypes.isEmpty else {
            return "Select at least one equipment qualification before tracking its review."
        }
        return draftQualificationReview.validationMessage()
    }

    private var qualificationReviewStatus: String {
        if let qualificationReviewValidationMessage {
            return qualificationReviewValidationMessage
        }
        guard tracksQualificationReview else {
            return supportedEquipmentTypes.isEmpty ? "Not configured" : "Review dates not tracked"
        }
        let today = Calendar.current.startOfDay(for: Date())
        let due = Calendar.current.startOfDay(for: qualificationReviewDueAt)
        if due < today {
            return "Expired \(qualificationReviewDueAt.formatted(date: .abbreviated, time: .omitted))"
        }
        let warningHorizon = Calendar.current.date(byAdding: .day, value: 30, to: today) ?? today
        if due <= warningHorizon {
            return "Due soon · \(qualificationReviewDueAt.formatted(date: .abbreviated, time: .omitted))"
        }
        return "Current through \(qualificationReviewDueAt.formatted(date: .abbreviated, time: .omitted))"
    }

    private var qualificationReviewNeedsAttention: Bool {
        if qualificationReviewValidationMessage != nil { return true }
        guard tracksQualificationReview else { return false }
        let today = Calendar.current.startOfDay(for: Date())
        let warningHorizon = Calendar.current.date(byAdding: .day, value: 30, to: today) ?? today
        return Calendar.current.startOfDay(for: qualificationReviewDueAt) <= warningHorizon
    }
}
