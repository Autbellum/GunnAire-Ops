import SwiftUI
import SwiftData

private struct ScheduleDocumentationPresentation: Identifiable {
    enum Destination {
        case recommended
        case closeout
        case collectPayment
        case tapToPay
    }

    let call: ServiceCall
    let destination: Destination

    var id: UUID { call.id }
}

private struct LegacyGooglePublicationConfirmation: ViewModifier {
    @Binding var review: GoogleCalendarScheduleSync.UnlinkedPublishReview?
    let onPublish: (GoogleCalendarScheduleSync.UnlinkedPublishReview) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Publish a new Google event?",
            isPresented: Binding(
                get: { review != nil },
                set: { if !$0 { review = nil } }
            ),
            titleVisibility: .visible,
            presenting: review
        ) { current in
            Button("Publish New Google Event") {
                review = nil
                onPublish(current)
            }
            Button("Cancel", role: .cancel) { review = nil }
        } message: { current in
            Text("A read-only search of \(current.searchedCalendarCount) accessible calendars for \(current.accountEmail) found no matching event near this appointment. An event may still exist in another account or time slot. Check Google Calendar before confirming; creating a new event may notify assigned staff. The app will repeat the complete search before sending anything.")
        }
    }
}

enum ScheduleGoogleLinkStatus {
    static func selectedPendingRouteLabel(_ call: ServiceCall) -> String? {
        guard call.googleEventManagedByApp,
              call.googleCalendarPendingAt != nil,
              call.status == .scheduled || call.status == .inProgress,
              call.googleEventID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else {
            return nil
        }
        let route = call.googleCalendarID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if route.isEmpty || route.caseInsensitiveCompare("primary") == .orderedSame {
            return "Selected Google calendar: Primary (pending)"
        }
        return "Selected Google calendar: \(route) (pending)"
    }

    static func shouldWakePendingCalendar(canManageDispatch: Bool, sceneIsActive: Bool,
                                          authorization: GoogleCalendarAuthorizationState) -> Bool {
        canManageDispatch && sceneIsActive && authorization == .ready
    }

    static func needsUnlinkedReview(_ call: ServiceCall, now: Date = Date()) -> Bool {
        guard call.status == .scheduled || call.status == .inProgress,
              call.googleEventID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else {
            return false
        }
        return !GoogleCalendarScheduleSync.needsOutboundSync(call, now: now)
    }

    static func unlinkedReviewGuidance(_ call: ServiceCall, connectedGoogleEmail: String?) -> String? {
        guard needsUnlinkedReview(call), !call.googleEventManagedByApp else { return nil }
        let account = AppAccess.normalizedEmail(connectedGoogleEmail)
        let accountDetail = account.isEmpty ? "" : " The app currently lists \(account) as its Google account."
        return "This appointment has no Google event link or app-managed publication record. Sync Google and saving this job will not publish it. Check your intended Google account and calendar for a matching event.\(accountDetail) Review Google publication to inspect possible matches before choosing whether to create a new event. The review itself sends no event or invitation."
    }

    static func verificationCalls(selectedDay: [ServiceCall], upcoming: [ServiceCall]) -> [ServiceCall] {
        var seen: Set<UUID> = []
        return (selectedDay + upcoming).filter { seen.insert($0.id).inserted }
    }

    static func unlinkedReviewCount(selectedDay: [ServiceCall], upcoming: [ServiceCall]) -> Int {
        verificationCalls(selectedDay: selectedDay, upcoming: upcoming).filter {
            !$0.googleEventManagedByApp && needsUnlinkedReview($0)
        }.count
    }

    static func reconciledMissingIDs(existing: [UUID: String], verifiedNotFoundIDs: [UUID: String],
                                     visibleCalls: [ServiceCall]) -> [UUID: String] {
        var result = existing
        for call in visibleCalls {
            if call.googleEventConfirmedAt != nil {
                result.removeValue(forKey: call.id)
            }
        }
        for (callID, eventID) in verifiedNotFoundIDs {
            guard visibleCalls.contains(where: { $0.id == callID && $0.googleEventID == eventID }) else { continue }
            result[callID] = eventID
        }
        return result
    }
}

struct ScheduleView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(\.gunnaireReduceMotion) private var reduceMotion
    @Query(sort: [SortDescriptor(\ServiceCall.scheduledDate)]) private var serviceCalls: [ServiceCall]
    @Query(sort: \Technician.name, order: .forward) private var technicians: [Technician]
    @Query(sort: \TechnicianAvailabilityBlock.startsAt, order: .forward) private var technicianAvailabilityBlocks: [TechnicianAvailabilityBlock]
    @Query(sort: \TechnicianWorkShift.createdAt, order: .reverse) private var technicianWorkShifts: [TechnicianWorkShift]
    @Query(sort: \TechnicianTimeOffRequest.createdAt, order: .reverse) private var technicianTimeOffRequests: [TechnicianTimeOffRequest]
    @Query private var recurringContracts: [RecurringMaintenanceContract]
    @Query(sort: \Estimate.createdAt, order: .reverse) private var estimates: [Estimate]
    @Query(sort: \Invoice.createdAt, order: .reverse) private var invoices: [Invoice]
    @Query(sort: \Payment.date, order: .reverse) private var payments: [Payment]
    @Query(sort: \ServiceDocumentAttachment.createdAt, order: .reverse) private var attachments: [ServiceDocumentAttachment]
    @Query(sort: \FieldFormTemplate.createdAt, order: .forward) private var fieldFormTemplates: [FieldFormTemplate]
    @Query(sort: \FieldFormResponse.completedAt, order: .reverse) private var fieldFormResponses: [FieldFormResponse]
    @Query(sort: \ServiceCallActivity.occurredAt, order: .reverse) private var serviceCallActivities: [ServiceCallActivity]
    @Query(sort: \TimeEntry.clockIn, order: .reverse) private var timeEntries: [TimeEntry]
    @Query(sort: \Item.name, order: .forward) private var items: [Item]
    @Query(sort: \InventoryMovement.createdAt, order: .reverse) private var inventoryMovements: [InventoryMovement]
    @Query(sort: \ProjectMilestone.plannedDate, order: .forward) private var projectMilestones: [ProjectMilestone]
    @Query(sort: \CustomerEquipment.name, order: .forward) private var equipmentProfiles: [CustomerEquipment]
    @Query(sort: \AppUser.email, order: .forward) private var users: [AppUser]
    @Query(sort: \ServiceRequest.createdAt, order: .forward) private var serviceRequests: [ServiceRequest]
    @Query(sort: \Customer.name, order: .forward) private var customers: [Customer]
    @Query(sort: \CustomerServiceLocation.name, order: .forward) private var serviceLocations: [CustomerServiceLocation]
    @Query(sort: \CustomerCommunication.createdAt, order: .reverse) private var customerCommunications: [CustomerCommunication]
    @Query(sort: \CustomerOperationalAlert.createdAt, order: .reverse) private var operationalAlerts: [CustomerOperationalAlert]
    @ObservedObject private var googleAuth = GoogleAuthManager.shared
    @AppStorage("enableOnsitePayments") private var enableOnsitePayments = false
    @AppStorage("onsitePaymentProcessor") private var onsitePaymentProcessor = OnsitePaymentProcessor.none.rawValue
    @AppStorage("onsitePaymentProcessorReady") private var onsitePaymentProcessorReady = false
    @AppStorage("requireWorkPerformedLogForCloseout") private var requireWorkPerformedLogForCloseout = true

    @State private var selectedDate: Date = Calendar.current.startOfDay(for: Date())
    @State private var showingAddCallSheet = false
    @State private var editingCall: ServiceCall?
    @State private var documentationPresentation: ScheduleDocumentationPresentation?
    @State private var navigationPath = NavigationPath()
    @State private var isSyncingGoogleCalendar = false
    @State private var syncMessage: String?
    @State private var checkingGoogleLinkID: UUID?
    @State private var repairingGoogleLinkID: UUID?
    @State private var publishingUnlinkedGoogleID: UUID?
    @State private var googleLinkCheckMessages: [UUID: String] = [:]
    @State private var verifiedGoogleEventLinks: [UUID: GoogleCalendarScheduleSync.VerifiedGoogleEventLink] = [:]
    @State private var googleLinkCheckAlertMessage: String?
    @State private var missingGoogleEventIDs: [UUID: String] = [:]
    @State private var missingGoogleEventReview: GoogleCalendarScheduleSync.MissingEventReview?
    @State private var unlinkedGoogleEventReview: GoogleCalendarScheduleSync.UnlinkedEventLinkReview?
    @State private var unlinkedPublishReview: GoogleCalendarScheduleSync.UnlinkedPublishReview?
    @State private var deleteConfirmationCall: ScheduleDeletionConfirmation?
    @State private var jobSearchText = ""
    @State private var showingNewRequestSheet = false
    @State private var showingCalendarPicker = false
    @State private var showingAvailabilityBlocks = false
    @State private var showingDispatchWeekBoard = false
    @State private var showingWorkQueue = false
    @State private var requestForQualification: ServiceRequest?
    @State private var requestForDecline: ServiceRequest?
    @State private var requestMessage: String?
    @State private var highlightedBackendRequestID: String?
    @State private var maintenanceMessage: String?
    @State private var approvedWorkMessage: String?
    @State private var selectedEstimateForScheduling: Estimate?
    @State private var isImportingOnlineRequests = false

    private var selectedDayCalls: [ServiceCall] {
        callsForSignedInUser
            .filter { Calendar.current.isDate($0.scheduledDate, inSameDayAs: selectedDate) }
            .sorted { $0.scheduledDate < $1.scheduledDate }
    }

    private var upcomingJobs: [ServiceCall] {
        let now = Date()
        let calendar = Calendar.current
        let sevenDaysAhead = calendar.date(byAdding: .day, value: 7, to: now) ?? now
        return callsForSignedInUser.filter { $0.scheduledDate >= now && $0.scheduledDate <= sevenDaysAhead }
            .sorted { $0.scheduledDate < $1.scheduledDate }
    }

    private var unlinkedGoogleReviewCount: Int {
        ScheduleGoogleLinkStatus.unlinkedReviewCount(selectedDay: selectedDayCalls, upcoming: upcomingJobs)
    }

    private var unlinkedGoogleReviewTitle: String {
        let count = unlinkedGoogleReviewCount
        return "\(count) \(count == 1 ? "appointment needs" : "appointments need") Google publication review"
    }

    private var snapshotCalls: [ServiceCall] {
        guard let nextFieldRouteCall else {
            return Array(upcomingJobs.prefix(3))
        }
        return Array(
            ([nextFieldRouteCall] + upcomingJobs.filter { $0.id != nextFieldRouteCall.id })
                .prefix(3)
        )
    }

    private var searchedJobs: [ServiceCall] {
        let query = jobSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return callsForSignedInUser
            .filter { $0.matchesOperationalSearch(query) }
            .sorted { lhs, rhs in
                let lhsOpen = lhs.status != .completed && lhs.status != .cancelled
                let rhsOpen = rhs.status != .completed && rhs.status != .cancelled
                if lhsOpen != rhsOpen { return lhsOpen && !rhsOpen }
                return lhs.scheduledDate > rhs.scheduledDate
            }
    }

    private var followUpCalls: [ServiceCall] {
        callsForSignedInUser
            .filter { call in
                call.followUpRequired ||
                (call.type == .estimate && call.linkedInvoiceID == nil) ||
                isCollectionOverdue(for: call)
            }
            .sorted {
                let lhsDueDate = $0.followUpDueDate ?? $0.scheduledDate
                let rhsDueDate = $1.followUpDueDate ?? $1.scheduledDate
                if lhsDueDate != rhsDueDate {
                    return lhsDueDate < rhsDueDate
                }
                if $0.followUpRequired != $1.followUpRequired {
                    return $0.followUpRequired && !$1.followUpRequired
                }
                return $0.scheduledDate > $1.scheduledDate
            }
    }

    private var approvedEstimateCalls: [ServiceCall] {
        callsForSignedInUser
            .filter { call in
                guard let estimate = estimate(for: call) else { return false }
                return estimate.status == "accepted" &&
                    call.linkedInvoiceID == nil &&
                    ApprovedEstimateScheduling.existingWorkOrder(for: estimate, in: serviceCalls) == nil
            }
            .sorted { $0.scheduledDate > $1.scheduledDate }
    }

    private var signedInTechnician: Technician? {
        guard let email = AppIdentity.currentEmail else {
            return nil
        }
        return technicians.first { technician in
            technician.contactInfo?.localizedCaseInsensitiveContains(email) == true ||
            email.localizedCaseInsensitiveContains(technician.name)
        }
    }

    private var assignableTechnicians: [Technician] {
        AppAccess.schedulableTechnicians(technicians, users: users)
    }

    private var unassignedUpcomingCalls: [ServiceCall] {
        let now = Date()
        let sevenDaysAhead = Calendar.current.date(byAdding: .day, value: 7, to: now) ?? now
        return AppAccess.visibleUnassignedServiceCalls(
            email: AppIdentity.currentEmail,
            users: users,
            serviceCalls: serviceCalls,
            technicians: technicians
        )
            .filter { call in
                call.status != .cancelled &&
                call.scheduledDate >= now &&
                call.scheduledDate <= sevenDaysAhead
            }
            .sorted {
                if $0.dispatchUrgency.dispatchSortRank != $1.dispatchUrgency.dispatchSortRank {
                    return $0.dispatchUrgency.dispatchSortRank < $1.dispatchUrgency.dispatchSortRank
                }
                return $0.scheduledDate < $1.scheduledDate
            }
    }

    private var readyToInvoiceCalls: [ServiceCall] {
        callsForSignedInUser
            .filter(\.isReadyToCreateBillingDocument)
            .sorted { $0.scheduledDate > $1.scheduledDate }
    }

    private var needsCloseoutCalls: [ServiceCall] {
        callsForSignedInUser
            .filter { call in
                guard let invoice = invoice(for: call) else { return false }
                return !closeoutReadiness(for: call, invoice: invoice).isReady
            }
            .sorted { $0.scheduledDate > $1.scheduledDate }
    }

    private var openServiceRequests: [ServiceRequest] {
        let requests = ServiceRequestPipelinePolicy.sortedOpenRequests(serviceRequests)
        guard let highlightedBackendRequestID,
              let highlighted = requests.first(where: { $0.backendRequestID?.lowercased() == highlightedBackendRequestID }) else {
            return requests
        }
        return [highlighted] + requests.filter { $0.id != highlighted.id }
    }

    private var quickBooksAttentionPayments: [Payment] {
        payments
            .filter { payment in
                guard payment.needsQuickBooksAttention, let invoiceID = payment.invoice?.id else { return false }
                return callsForSignedInUser.contains { invoice(for: $0)?.id == invoiceID }
            }
            .sorted { $0.date > $1.date }
    }

    private var workQueueSummary: ScheduleWorkQueueSummary {
        ScheduleWorkQueueSummary(itemCounts: [
            followUpCalls.count,
            maintenanceAttentionContracts.count,
            canManageDispatch ? approvedEstimateCalls.count : 0,
            unassignedUpcomingCalls.count,
            isAdminUser ? readyToInvoiceCalls.count : 0,
            isAdminUser ? needsCloseoutCalls.count : 0,
            isAdminUser ? quickBooksAttentionPayments.count : 0
        ])
    }

    private var callsForSignedInUser: [ServiceCall] {
        let email = AppIdentity.currentEmail
        let liveCalls = serviceCalls.filter { ScheduleCallIdentity.isLive($0, context: modelContext) }
        let visibleIDs = AppAccess.visibleServiceCallIDs(email: email, users: users, serviceCalls: liveCalls, technicians: technicians)
        return liveCalls.filter { visibleIDs.contains($0.id) }
    }

    private var nextFieldRouteCall: ServiceCall? {
        guard AppAccess.activeRole(email: AppIdentity.currentEmail, users: users) == .fieldTechnician else {
            return nil
        }
        return TechnicianRoutePolicy.nextNavigableStop(from: callsForSignedInUser)
    }

    var activeRecurringContracts: [RecurringMaintenanceContract] {
        let now = Date()
        return recurringContracts.filter { $0.nextDate >= now }
    }

    private var maintenanceAttentionContracts: [RecurringMaintenanceContract] {
        guard canManageDispatch else { return [] }
        return recurringContracts
            .filter { $0.active && ($0.isOverdue || $0.isUpcoming || $0.needsReminder || $0.needsRenewalAttention || $0.isExpired) }
            .sorted { $0.nextDate < $1.nextDate }
    }

    private var selectedProcessor: OnsitePaymentProcessor {
        OnsitePaymentProcessor(rawValue: onsitePaymentProcessor) ?? .none
    }

    private var tapToPayReady: Bool {
        enableOnsitePayments &&
        selectedProcessor.supportsTapToPay &&
        OnsitePaymentManager.shared.processorReady()
    }

    private var isAdminUser: Bool {
        let email = AppIdentity.currentEmail
        return AppAccess.isAdmin(email: email, users: users)
    }

    private var canManageDispatch: Bool {
        let email = AppIdentity.currentEmail
        return AppAccess.canManageDispatch(email: email, users: users)
    }

    private var isFieldTechnician: Bool {
        AppAccess.activeRole(email: AppIdentity.currentEmail, users: users) == .fieldTechnician
    }

    private var canCollectFieldPayments: Bool {
        let email = AppIdentity.currentEmail
        return AppAccess.canCollectFieldPayments(email: email, users: users)
    }

    private var pendingTimeOffRequestCount: Int {
        technicianTimeOffRequests.filter { $0.status == .pending }.count
    }

    /// Standard row chrome for every top-level "card" in the schedule List.
    /// Buttons inside content that used to live in a ScrollView/LazyVStack
    /// nested inside this same NavigationStack's detail column were silently
    /// losing touches to the ScrollView's own pan gesture recognizer — a
    /// known SwiftUI/UIKit nested-scroll-container conflict. A real List
    /// (matching CustomersView/BillingDocumentsView, where the same buttons
    /// work correctly) gives each row proper UIKit-backed gesture handling.
    private func scheduleCardRow<Content: View>(bottomSpacing: CGFloat = 18, @ViewBuilder content: () -> Content) -> some View {
        content()
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: bottomSpacing, trailing: 16))
    }

    var body: some View {
        Group {
            NavigationStack(path: $navigationPath) {
                List {
                    scheduleCardRow { snapshotSection }

                    if canManageDispatch, unlinkedGoogleReviewCount > 0 {
                        scheduleCardRow {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(unlinkedGoogleReviewTitle,
                                      systemImage: "calendar.badge.exclamationmark")
                                    .font(.subheadline.weight(.semibold))
                                Text("Among the selected day and next seven days, these saved appointments have no confirmed Google event link. Sync Google will not create them. Open each appointment's Schedule card and choose Review Google publication. The review checks only calendars accessible to the connected Google account near the saved appointment time; an event may exist in another account or time slot.")
                                    .font(.caption)
                            }
                            .accessibilityIdentifier("UnlinkedGoogleAppointmentsStatus")
                        }
                    }

                    if let message = syncMessage ?? googleAuth.calendarSyncMessage {
                        scheduleCardRow {
                            VStack(alignment: .leading, spacing: 5) {
                                Label("Google Calendar status", systemImage: "calendar.badge.exclamationmark")
                                    .font(.subheadline.weight(.semibold))
                                Text(message)
                                    .font(.caption)
                                if syncMessage != nil,
                                   let background = googleAuth.calendarSyncMessage,
                                   background != message {
                                    Text("Background Calendar status: \(background)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("ScheduleSyncStatus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }

                    scheduleCardRow { jobSearchSection }

                    if canManageDispatch {
                        scheduleCardRow { serviceRequestsSection }
                    }

                    scheduleCardRow {
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle("Calendar")
                            // A graphical DatePicker's day grid is its own
                            // UIKit-backed, gesture-driven control; nested
                            // directly inside this List's rows, its day taps
                            // never reached the picker (the same class of
                            // nested-scrollable-control conflict as the dead
                            // job buttons this List conversion fixed
                            // elsewhere). Presenting it in a sheet keeps it
                            // outside the List's own scroll/gesture handling.
                            Button {
                                showingCalendarPicker = true
                            } label: {
                                HStack {
                                    Image(systemName: "calendar")
                                    Text(selectedDate.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
                                        .fontWeight(.semibold)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .foregroundStyle(.secondary)
                                }
                                .padding(12)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("OpenCalendarPicker")
                            if AppAccess.canAccessSidebarItem(.scheduleAndJobs, email: AppIdentity.currentEmail, users: users) {
                                DailyScheduleReminderControl(visibleCalls: { callsForSignedInUser })
                            }
                        }
                    }

                    scheduleCardRow(bottomSpacing: selectedDayCalls.isEmpty ? 18 : 10) {
                        HStack {
                            sectionTitle(selectedDate.formatted(.dateTime.month(.wide).day().year()))
                            Spacer()
                            Text("\(selectedDayCalls.count) event\(selectedDayCalls.count == 1 ? "" : "s")")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if selectedDayCalls.isEmpty {
                        scheduleCardRow { emptyDayState }
                    } else {
                        if isFieldTechnician, selectedDayCalls.count > 1 {
                            scheduleCardRow {
                                VStack(alignment: .leading, spacing: 10) {
                                    TechnicianTravelDisclosure(
                                        calls: selectedDayCalls,
                                        accessibilityPrefix: "Field"
                                    )
                                }
                                .padding(14)
                                .background(
                                    .ultraThinMaterial,
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                                )
                            }
                        }

                        ForEach(selectedDayCalls) { call in
                            scheduleCardRow(bottomSpacing: 10) {
                                selectedDayCallRow(for: call)
                            }
                        }
                    }

                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .padding(.vertical, 10)
                .background(Color.clear)
                .navigationTitle("Schedule")
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        HStack {
                            if canManageDispatch {
                                Button {
                                    showingDispatchWeekBoard = true
                                } label: {
                                    Label("Week Board", systemImage: "rectangle.split.3x1")
                                }
                                .tint(Color.brandGold)
                                .accessibilityIdentifier("DispatchWeekBoard")

                                Button {
                                    showingAvailabilityBlocks = true
                                } label: {
                                    Label(
                                        pendingTimeOffRequestCount == 0 ? "Availability" : "Availability \(pendingTimeOffRequestCount)",
                                        systemImage: "person.badge.clock"
                                    )
                                }
                                .tint(Color.brandGold)
                                .accessibilityIdentifier("ManageTechnicianAvailability")

                                Button {
                                    showingAddCallSheet = true
                                } label: {
                                    Label("Add Call", systemImage: "plus")
                                        .bold()
                                }
                                .tint(Color.brandGold)
                                .accessibilityIdentifier("AddServiceCall")

                                Button {
                                    syncGoogleCalendar()
                                } label: {
                                    Label(isSyncingGoogleCalendar ? "Syncing..." : "Sync Google", systemImage: "arrow.triangle.2.circlepath")
                                        .bold()
                                }
                                .disabled(isSyncingGoogleCalendar || !googleAuth.isAuthenticated)
                                .tint(Color.brandGold)
                                .accessibilityIdentifier("SyncGoogleCalendar")
                            }
                        }
                    }
                    ToolbarItem(placement: .navigationBarLeading) {
                        if canManageDispatch {
                            EditButton()
                                .tint(Color.brandGold)
                                .accessibilityIdentifier("EditScheduleList")
                        }
                    }
                }
                .navigationDestination(for: ServiceCall.self) { call in
                    ServiceCallDetailView(call: call)
                        .tint(Color.brandGold)
                }
                .onAppear {
                    AppAccess.ensureTechnicianRecords(for: users, technicians: technicians, modelContext: modelContext)
                    applyPendingScheduleIntentIfNeeded()
                    applyPendingServiceRequestNotificationIfNeeded()
                    wakePendingCalendarIfReady()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { wakePendingCalendarIfReady() }
                }
                .onChange(of: googleAuth.googleCalendarAuthorizationState) { _, authorization in
                    if authorization != .ready { verifiedGoogleEventLinks.removeAll() }
                    if authorization == .ready { wakePendingCalendarIfReady() }
                }
                .onReceive(NotificationCenter.default.publisher(for: Notification.Name("GunnAireRouteDidChange"))) { _ in
                    applyPendingScheduleIntentIfNeeded()
                    applyPendingServiceRequestNotificationIfNeeded()
                }
                .onChange(of: canManageDispatch) { _, isAllowed in
                    guard !isAllowed else { return }
                    showingAddCallSheet = false
                    editingCall = nil
                    deleteConfirmationCall = nil
                    showingNewRequestSheet = false
                    requestForQualification = nil
                    requestForDecline = nil
                    showingAvailabilityBlocks = false
                    showingDispatchWeekBoard = false
                    selectedEstimateForScheduling = nil
                    missingGoogleEventReview = nil
                    unlinkedGoogleEventReview = nil
                    unlinkedPublishReview = nil
                    publishingUnlinkedGoogleID = nil
                    missingGoogleEventIDs.removeAll()
                    googleLinkCheckMessages.removeAll()
                    verifiedGoogleEventLinks.removeAll()
                    googleLinkCheckAlertMessage = nil
                }
                .onChange(of: googleAuth.signedInEmail) { _, _ in
                    missingGoogleEventReview = nil
                    unlinkedGoogleEventReview = nil
                    unlinkedPublishReview = nil
                    publishingUnlinkedGoogleID = nil
                    missingGoogleEventIDs.removeAll()
                    googleLinkCheckMessages.removeAll()
                    verifiedGoogleEventLinks.removeAll()
                    googleLinkCheckAlertMessage = nil
                }
                .sheet(isPresented: $showingAddCallSheet) {
                    if canManageDispatch {
                        AddServiceCallView(selectedDate: selectedDate) { createdCall in
                            documentationPresentation = ScheduleDocumentationPresentation(
                                call: createdCall,
                                destination: .recommended
                            )
                        }
                            .tint(Color.brandGold)
                    } else {
                        dispatchAccessRequiredView
                    }
                }
                .sheet(isPresented: $showingNewRequestSheet) {
                    if canManageDispatch {
                        NewServiceRequestView { request in
                            guard canManageDispatch else {
                                requestMessage = "Dispatcher or administrator access is required to create requests."
                                return
                            }
                            modelContext.insert(request)
                            try? modelContext.save()
                            requestMessage = "Request saved. Qualify it, then schedule without changing a committed appointment."
                        }
                        .tint(Color.brandGold)
                    } else {
                        dispatchAccessRequiredView
                    }
                }
                .sheet(isPresented: $showingCalendarPicker) {
                    NavigationStack {
                        DatePicker(
                            "Select Date",
                            selection: $selectedDate,
                            displayedComponents: [.date]
                        )
                        .labelsHidden()
                        .datePickerStyle(.graphical)
                        .padding()
                        .navigationTitle("Select Date")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showingCalendarPicker = false }
                                    .tint(Color.brandGold)
                            }
                        }
                    }
                    .tint(Color.brandGold)
                    .presentationDetents([.medium])
                }
                .sheet(item: $requestForQualification) { request in
                    if canManageDispatch {
                        ServiceRequestQualificationSheet(request: request) { source, sourceDetail, notes, nextFollowUpAt in
                            saveQualification(
                                for: request,
                                source: source,
                                sourceDetail: sourceDetail,
                                notes: notes,
                                nextFollowUpAt: nextFollowUpAt
                            )
                        }
                        .tint(Color.brandGold)
                    } else {
                        dispatchAccessRequiredView
                    }
                }
                .sheet(item: $requestForDecline) { request in
                    if canManageDispatch {
                        ServiceRequestDeclineSheet(request: request) { reason, notes in
                            decline(request, reason: reason, notes: notes)
                        }
                        .tint(Color.brandGold)
                    } else {
                        dispatchAccessRequiredView
                    }
                }
                .sheet(isPresented: $showingAvailabilityBlocks) {
                    if canManageDispatch {
                        TechnicianAvailabilityView()
                            .tint(Color.brandGold)
                    } else {
                        dispatchAccessRequiredView
                    }
                }
                .sheet(item: $selectedEstimateForScheduling) { estimate in
                    if canManageDispatch {
                        ApprovedEstimateSchedulingSheet(
                            estimate: estimate,
                            sourceCall: sourceCall(for: estimate)
                        ) { scheduledDate, duration, workType in
                            createApprovedWorkOrder(
                                for: estimate,
                                scheduledDate: scheduledDate,
                                duration: duration,
                                workType: workType
                            )
                        }
                        .tint(Color.brandGold)
                    } else {
                        dispatchAccessRequiredView
                    }
                }
                .fullScreenCover(isPresented: $showingDispatchWeekBoard) {
                    if canManageDispatch {
                        DispatchWeekBoardView(
                            initialDate: selectedDate,
                            calls: callsForSignedInUser,
                            technicians: assignableTechnicians,
                            availabilityBlocks: technicianAvailabilityBlocks,
                            workShifts: technicianWorkShifts,
                            operationalAlerts: operationalAlerts,
                            onMove: { callID, targetDay, overrideReason in
                                moveCallFromDispatchBoard(
                                    callID,
                                    targetDay,
                                    overrideReason: overrideReason
                                )
                            }
                        )
                        .tint(Color.brandGold)
                    } else {
                        dispatchAccessRequiredView
                    }
                }
                .fullScreenCover(item: $editingCall) { call in
                    if canManageDispatch {
                        EditServiceCallView(call: call)
                            .tint(Color.brandGold)
                    } else {
                        dispatchAccessRequiredView
                    }
                }
                .fullScreenCover(item: $documentationPresentation) { presentation in
                    BillingDocumentsView(
                        initialServiceCall: presentation.call,
                        initialJobStage: presentation.destination == .closeout ? .closeout : nil,
                        openCloseoutOnAppear: presentation.destination == .collectPayment || presentation.destination == .tapToPay,
                        openTapToPayOnAppear: presentation.destination == .tapToPay,
                        showsDismissButton: true,
                        dismissButtonTitle: "Minimize"
                    )
                    .tint(Color.brandGold)
                }
                .confirmationDialog(
                    "Delete this calendar event?",
                    isPresented: Binding(
                        get: { deleteConfirmationCall != nil },
                        set: { if !$0 { deleteConfirmationCall = nil } }
                    ),
                    titleVisibility: .visible,
                    presenting: deleteConfirmationCall
                ) { confirmation in
                    Button("Delete Event", role: .destructive) {
                        deleteConfirmationCall = nil
                        guard let call = confirmation.identity.resolve(in: callsForSignedInUser, context: modelContext) else {
                            syncMessage = "This appointment changed or is no longer available. Review the current schedule."
                            return
                        }
                        deleteCall(call)
                    }
                    Button("Cancel", role: .cancel) {
                        deleteConfirmationCall = nil
                    }
                } message: { confirmation in
                    Text("Delete \(confirmation.title)? App-managed Google events are checked first. Jobs with work or billing history must be cancelled instead.")
                }
                .confirmationDialog(
                    "Recreate the missing Google event?",
                    isPresented: Binding(
                        get: { missingGoogleEventReview != nil },
                        set: { if !$0 { missingGoogleEventReview = nil } }
                    ),
                    titleVisibility: .visible,
                    presenting: missingGoogleEventReview
                ) { review in
                    Button("Recreate Missing Event") {
                        missingGoogleEventReview = nil
                        repairMissingGoogleEvent(review)
                    }
                    Button("Cancel", role: .cancel) {
                        missingGoogleEventReview = nil
                    }
                } message: { review in
                    Text("Connected Google account: \(review.accountEmail). The saved event ID was not found in this account's accessible calendars. Check the original Google Calendar for a moved or copied appointment before continuing. Recreating it may send staff invitations; the app will recheck the original ID before creating anything.")
                }
                .modifier(LegacyGooglePublicationConfirmation(review: $unlinkedPublishReview,
                    onPublish: { publishUnlinkedGoogleJob($0) }))
                .alert("Google Calendar link", isPresented: googleLinkAlertIsPresented) {
                    googleLinkAlertActions()
                } message: {
                    Text(googleLinkCheckAlertMessage ?? "")
                }
            }
        }
    }

    private var googleLinkAlertIsPresented: Binding<Bool> {
        Binding(get: { googleLinkCheckAlertMessage != nil }, set: { shown in
            if !shown {
                googleLinkCheckAlertMessage = nil
                unlinkedGoogleEventReview = nil
            }
        })
    }

    @ViewBuilder
    private func googleLinkAlertActions() -> some View {
        if let review = unlinkedGoogleEventReview {
            Button("Link Existing Event") {
                googleLinkCheckAlertMessage = nil
                unlinkedGoogleEventReview = nil
                linkExistingGoogleEvent(review)
            }
            Button("Cancel", role: .cancel) {
                googleLinkCheckAlertMessage = nil
                unlinkedGoogleEventReview = nil
            }
        } else {
            Button("OK", role: .cancel) { googleLinkCheckAlertMessage = nil }
        }
    }

    private func applyPendingScheduleIntentIfNeeded() {
        if DailyReminderController.shared.consumeToday() {
            showingCalendarPicker = false
            jobSearchText = ""
            navigationPath = NavigationPath()
            selectedDate = Calendar.current.startOfDay(for: Date())
            return
        }
        guard let pendingID = GunnAireAppIntentRouter.consumePendingScheduleCallID(),
              let call = callsForSignedInUser.first(where: { $0.id == pendingID }) else {
            return
        }
        withAnimation(GunnAireAccessibilityMotionPolicy.easeInOut(duration: 0.2, reduceMotion: reduceMotion)) {
            selectedDate = Calendar.current.startOfDay(for: call.scheduledDate)
            navigationPath = NavigationPath()
            navigationPath.append(call)
        }
    }

    private func applyPendingServiceRequestNotificationIfNeeded() {
        guard canManageDispatch else { return }
        guard let requestID = GunnAireAppIntentRouter.consumePendingServiceRequestID() else { return }
        highlightedBackendRequestID = requestID.uuidString.lowercased()
        importOnlineRequests()
    }

    @ViewBuilder
    private var serviceRequestsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Incoming Requests")
                Spacer()
                Button {
                    showingNewRequestSheet = true
                } label: {
                    Label("New Request", systemImage: "phone.badge.plus")
                }
                .buttonStyle(.bordered)
                if GunnAireBackendService.isConfigured {
                    Button {
                        importOnlineRequests()
                    } label: {
                        Label(isImportingOnlineRequests ? "Importing..." : "Import Online", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                    .disabled(isImportingOnlineRequests)
                }
            }

            if let requestMessage {
                Text(requestMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if openServiceRequests.isEmpty {
                Text("No unqualified service requests. New requests stay here until dispatch confirms the customer and appointment.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(openServiceRequests.prefix(5)) { request in
                    VStack(alignment: .leading, spacing: 6) {
                        if request.backendRequestID?.lowercased() == highlightedBackendRequestID {
                            Label("From notification", systemImage: "bell.badge")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.brandGold)
                        }
                        HStack(alignment: .firstTextBaseline) {
                            Text(request.customerName)
                                .font(.headline)
                            Spacer()
                            Text(request.urgency.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(request.urgency == .emergency ? .red : request.urgency == .priority ? .orange : .secondary)
                        }
                        Text("\(request.requestedServiceType.displayName) • \(request.summary)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Label(request.leadSourceSummary, systemImage: "point.3.connected.trianglepath.dotted")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let preferredDate = request.preferredDate {
                            Text("Requested: \(preferredDate.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let nextFollowUpAt = request.nextFollowUpAt {
                            Label(
                                "Follow-up \(nextFollowUpAt.formatted(date: .abbreviated, time: .shortened))",
                                systemImage: request.isFollowUpOverdue() ? "exclamationmark.circle.fill" : "clock"
                            )
                            .font(.caption2.weight(request.isFollowUpOverdue() ? .semibold : .regular))
                            .foregroundStyle(request.isFollowUpOverdue() ? .red : .secondary)
                            .accessibilityIdentifier("ServiceRequestFollowUp-\(request.id.uuidString)")
                        } else if request.status == .qualified {
                            Label("Ready to schedule", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                                .accessibilityIdentifier("ServiceRequestReady-\(request.id.uuidString)")
                        }
                        HStack {
                            Button(request.status == .new ? "Qualify" : "Review") {
                                requestForQualification = request
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("QualifyServiceRequest-\(request.id.uuidString)")

                            Button("Schedule") {
                                schedule(request)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.brandGold)
                            .foregroundStyle(Color.primaryBlack)
                            .disabled(!request.canSchedule)
                            .accessibilityIdentifier("ScheduleServiceRequest-\(request.id.uuidString)")

                            Button("Decline", role: .destructive) {
                                requestForDecline = request
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("DeclineServiceRequest-\(request.id.uuidString)")
                        }
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                if openServiceRequests.count > 5 {
                    Text("\(openServiceRequests.count - 5) more request\(openServiceRequests.count == 6 ? "" : "s") remain in the queue.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func saveQualification(
        for request: ServiceRequest,
        source: ServiceRequestSource,
        sourceDetail: String?,
        notes: String?,
        nextFollowUpAt: Date?
    ) -> String? {
        guard canManageDispatch else {
            return "Dispatcher or administrator access is required to qualify requests."
        }
        let previousStatusRaw = request.statusRaw
        let previousQualificationNotes = request.qualificationNotes
        let previousQualifiedAt = request.qualifiedAt
        let now = Date()
        guard request.recordQualification(
            source: source,
            sourceDetail: sourceDetail,
            notes: notes,
            nextFollowUpAt: nextFollowUpAt,
            actorEmail: AppIdentity.currentEmail,
            at: now
        ) else {
            return "Add the required source detail and choose a future follow-up time."
        }
        do {
            try modelContext.save()
            requestMessage = nextFollowUpAt == nil
                ? "Request qualified and ready to schedule."
                : "Request qualified. The follow-up commitment is now in the queue."
            return nil
        } catch {
            request.statusRaw = previousStatusRaw
            request.qualificationNotes = previousQualificationNotes
            request.qualifiedAt = previousQualifiedAt
            return "Could not save this qualification: \(error.localizedDescription)"
        }
    }

    private func decline(
        _ request: ServiceRequest,
        reason: ServiceRequestLostReason,
        notes: String?
    ) -> String? {
        guard canManageDispatch else {
            return "Dispatcher or administrator access is required to close requests."
        }
        let previousStatusRaw = request.statusRaw
        let previousQualificationNotes = request.qualificationNotes
        guard request.recordDecline(
            reason: reason,
            notes: notes,
            actorEmail: AppIdentity.currentEmail
        ) else {
            return "Choose a reason and add notes when Other is selected."
        }
        do {
            try modelContext.save()
            requestMessage = "Request closed as \(reason.displayName.lowercased()). It remains in the lead history."
            return nil
        } catch {
            request.statusRaw = previousStatusRaw
            request.qualificationNotes = previousQualificationNotes
            return "Could not close this request: \(error.localizedDescription)"
        }
    }

    private func schedule(_ request: ServiceRequest) {
        guard canManageDispatch else {
            requestMessage = "Dispatcher or administrator access is required to schedule requests."
            return
        }
        guard request.canSchedule else {
            requestMessage = "Qualify the request before creating an appointment."
            return
        }
        let customer: Customer
        if let existingCustomer = matchingCustomer(for: request) {
            customer = existingCustomer
        } else {
            customer = Customer(
                name: request.customerName,
                phone: request.phone,
                email: request.email,
                address: request.address
            )
            modelContext.insert(customer)
        }
        if let blocker = CustomerOperationalAlertPolicy.schedulingBlocker(
            customerID: customer.id,
            in: operationalAlerts
        ) {
            requestMessage = CustomerOperationalAlertPolicy.bookingRestrictionMessage(for: blocker)
            return
        }
        let scheduledDate = request.preferredDate ?? defaultRequestScheduleDate()
        let serviceLocation = serviceLocationForScheduledRequest(request, customer: customer)
        if let blocker = CustomerOperationalAlertPolicy.schedulingBlocker(
            customerID: customer.id,
            serviceLocationID: serviceLocation?.id,
            in: operationalAlerts
        ) {
            requestMessage = CustomerOperationalAlertPolicy.bookingRestrictionMessage(for: blocker)
            return
        }
        var intakeContext = [
            "Request intake: \(request.summary)",
            "Lead source: \(request.leadSourceSummary)"
        ]
        if let qualificationNotes = request.intakeQualificationNotes {
            intakeContext.append("Qualification: \(qualificationNotes)")
        }
        let call = ServiceCall(
            googleCalendarPendingAt: Date(),
            googleEventManagedByApp: true,
            eventTitle: "\(request.requestedServiceType.displayName) request",
            siteAddress: serviceLocation?.address ?? request.address,
            serviceLocationID: serviceLocation?.id,
            type: request.requestedServiceType,
            dispatchUrgency: request.urgency,
            scheduledDate: scheduledDate,
            customer: customer,
            notes: intakeContext.joined(separator: "\n")
        )
        modelContext.insert(call)
        request.markScheduled(customerID: customer.id, serviceCallID: call.id)
        ServiceCallActivity.record(
            for: call,
            action: "Request scheduled",
            detail: "Created from a \(request.leadSource.displayName.lowercased()) \(request.urgency.displayName.lowercased()) service request received \(request.createdAt.formatted(date: .abbreviated, time: .shortened)).",
            actorEmail: AppIdentity.currentEmail,
            in: modelContext
        )
        do {
            try modelContext.save()
            AutomaticOutboundSync.shared.recoverCalendar(context: modelContext, auth: googleAuth)
            selectedDate = Calendar.current.startOfDay(for: scheduledDate)
            requestMessage = "Scheduled \(request.customerName). Assign a technician from the job card before dispatching."
            claimOnlineRequestIfNeeded(request)
            navigationPath.append(call)
        } catch {
            requestMessage = "Could not schedule this request: \(error.localizedDescription)"
        }
    }

    private func serviceLocationForScheduledRequest(_ request: ServiceRequest, customer: Customer) -> CustomerServiceLocation? {
        if let existing = CustomerServiceLocationPolicy.matchingLocation(
            address: request.address,
            customerID: customer.id,
            in: serviceLocations
        ) {
            return existing
        }
        guard let address = request.address?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.isEmpty else {
            return CustomerServiceLocationPolicy.preferredLocation(for: customer.id, in: serviceLocations)
        }
        let hasActiveLocation = CustomerServiceLocationPolicy.preferredLocation(for: customer.id, in: serviceLocations) != nil
        let location = CustomerServiceLocation(
            customer: customer,
            name: hasActiveLocation ? "Service Location" : "Primary Service Location",
            address: address,
            isPrimary: !hasActiveLocation
        )
        modelContext.insert(location)
        return location
    }

    private func importOnlineRequests() {
        guard canManageDispatch, GunnAireBackendService.isConfigured, !isImportingOnlineRequests else { return }
        isImportingOnlineRequests = true
        Task {
            do {
                let count = try await GunnAireBackendService.importServiceRequests(
                    into: modelContext.container
                )
                requestMessage = count == 0 ? "No new online requests." : "Imported \(count) online request\(count == 1 ? "" : "s") for qualification."
            } catch {
                requestMessage = "Could not import online requests: \(error.localizedDescription)"
            }
            isImportingOnlineRequests = false
        }
    }

    private func claimOnlineRequestIfNeeded(_ request: ServiceRequest) {
        guard let backendRequestID = request.backendRequestID,
              GunnAireBackendService.isConfigured else { return }
        Task {
            do {
                try await GunnAireBackendService.claimServiceRequest(id: backendRequestID)
            } catch {
                requestMessage = "Appointment saved locally, but the online request still needs server reconciliation: \(error.localizedDescription)"
            }
        }
    }

    private func matchingCustomer(for request: ServiceRequest) -> Customer? {
        let email = AppAccess.normalizedEmail(request.email)
        let phone = normalizedPhone(request.phone)
        return customers.first { customer in
            (!email.isEmpty && AppAccess.normalizedEmail(customer.email) == email) ||
            (!phone.isEmpty && normalizedPhone(customer.phone) == phone) ||
            (email.isEmpty && phone.isEmpty && customer.name.caseInsensitiveCompare(request.customerName) == .orderedSame)
        }
    }

    private func normalizedPhone(_ value: String?) -> String {
        value?.filter(\.isNumber) ?? ""
    }

    private func defaultRequestScheduleDate() -> Date {
        let day = Calendar.current.startOfDay(for: selectedDate)
        return Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? selectedDate
    }

    private var snapshotSection: some View {
        // Materialize every preview value before constructing lazy row closures.
        // Old closures may be rendered after a successful SwiftData deletion.
        let nextID = nextFieldRouteCall?.id
        let previews = snapshotCalls.compactMap { call in
            ScheduleCallPreview(call: call, context: modelContext,
                isNextStop: call.id == nextID && hasNavigableAddress(for: call),
                title: displayTitle, subtitle: displaySubtitle)
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle("Upcoming Snapshot")
                Spacer()
                if !upcomingJobs.isEmpty {
                    Text("\(upcomingJobs.count) this week")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            if previews.isEmpty {
                Text("No upcoming jobs scheduled.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(previews) { job in
                    HStack(spacing: 10) {
                        Button {
                            guard let call = job.identity.resolve(in: callsForSignedInUser, context: modelContext) else { return }
                            selectedDate = Calendar.current.startOfDay(for: call.scheduledDate)
                            navigationPath.append(call)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(job.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(job.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(job.scheduledDate.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("SchedulePreview-\(job.id.uuidString)")

                        if job.isNextStop {
                            Button {
                                guard let call = job.identity.resolve(in: callsForSignedInUser, context: modelContext) else { return }
                                openMaps(for: call)
                            } label: {
                                ViewThatFits(in: .horizontal) {
                                    Label("Next Stop", systemImage: "car.fill")
                                        .lineLimit(1)
                                    Image(systemName: "car.fill")
                                }
                                .frame(minWidth: 34, minHeight: 34)
                            }
                            .buttonStyle(.bordered)
                            .tint(.blue)
                            .accessibilityLabel("Navigate to next stop")
                            .accessibilityIdentifier("NavigateNextStop")
                        }
                    }
                    if job.id != previews.last?.id {
                        Divider()
                    }
                }
            }

            if workQueueSummary.itemCount > 0 {
                Divider()

                DisclosureGroup(isExpanded: $showingWorkQueue) {
                    VStack(alignment: .leading, spacing: 12) {
            if !followUpCalls.isEmpty {
                Divider()
                Text("Follow-Up Queue")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.brandGold)

                ForEach(followUpCalls.prefix(3)) { job in
                    Button {
                        selectedDate = Calendar.current.startOfDay(for: job.scheduledDate)
                        navigationPath.append(job)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(displayTitle(for: job))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(followUpReason(for: job))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(job.scheduledDate.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            if (job.followUpRequired || job.type == .estimate) && canManageDispatch {
                                HStack(spacing: 10) {
                                    Button("Schedule Follow-Up Visit") {
                                        scheduleFollowUpVisit(for: job)
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(Color.brandGold)

                                    if let followUpEmailURL = followUpEmailURL(for: job) {
                                        Button("Email Customer") {
                                            openFollowUpEmail(for: job, fallbackURL: followUpEmailURL)
                                            if !job.followUpRequired {
                                                job.followUpRequired = true
                                            }
                                            if job.followUpAction?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                                                job.followUpAction = "Customer follow-up"
                                            }
                                            if job.followUpDueDate == nil {
                                                job.followUpDueDate = Calendar.current.date(byAdding: .day, value: 3, to: Date())
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(Color.brandGold)
                                    }
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            if !maintenanceAttentionContracts.isEmpty {
                Divider()
                Text("Maintenance Attention")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.brandGold)

                if let maintenanceMessage {
                    Label(maintenanceMessage, systemImage: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                ForEach(maintenanceAttentionContracts.prefix(3)) { contract in
                    let scheduledVisit = contract.scheduledVisit(
                        forDueDate: contract.nextDate,
                        in: serviceCalls
                    )
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(contract.customer.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(maintenanceReason(for: contract, scheduledVisit: scheduledVisit))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(contract.nextDate.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if contract.isExpired {
                            Label("Agreement term expired", systemImage: "calendar.badge.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else if contract.needsRenewalAttention, let termEndsOn = contract.termEndsOn {
                            Label("Renewal due \(termEndsOn.formatted(date: .abbreviated, time: .omitted))", systemImage: "arrow.clockwise.circle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }

                        Button(scheduledVisit == nil ? "Schedule Maintenance Visit" : "Open Scheduled Visit") {
                            if let scheduledVisit {
                                selectedDate = Calendar.current.startOfDay(for: scheduledVisit.scheduledDate)
                                navigationPath.append(scheduledVisit)
                            } else {
                                scheduleMaintenanceVisit(for: contract)
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(Color.brandGold)
                        .disabled(scheduledVisit == nil && !contract.canScheduleVisit)
                        .accessibilityIdentifier("MaintenanceVisitAction-\(contract.id.uuidString)")

                        if let maintenanceReminderEmailURL = maintenanceReminderEmailURL(for: contract) {
                            Button(maintenanceReminderActionTitle(for: contract)) {
                                openMaintenanceReminderEmail(for: contract, fallbackURL: maintenanceReminderEmailURL)
                            }
                            .buttonStyle(.bordered)
                            .tint(Color.brandGold)
                            if let deliveredAt = lastMaintenanceReminderDate(for: contract) {
                                Text("Last sent \(deliveredAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if canManageDispatch && !approvedEstimateCalls.isEmpty {
                Divider()
                Text("Approved Work")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.brandGold)

                ForEach(approvedEstimateCalls.prefix(3)) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(displayTitle(for: job))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("Estimate approved and ready to schedule")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(job.scheduledDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Button("Schedule Approved Work") {
                            if let estimate = estimate(for: job) {
                                presentApprovedWorkSchedule(for: estimate)
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(Color.brandGold)
                        .disabled(estimate(for: job)?.hasRecordedCustomerApproval != true)
                    }
                }
                if let approvedWorkMessage {
                    Text(approvedWorkMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if !unassignedUpcomingCalls.isEmpty {
                Divider()
                Text("Unassigned Work")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.brandGold)

                ForEach(unassignedUpcomingCalls.prefix(3)) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(displayTitle(for: job))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(displaySubtitle(for: job))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(job.scheduledDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if canManageDispatch {
                            if let signedInTechnician {
                                Button(assignToMeTitle(for: job, technician: signedInTechnician)) {
                                    if let nextStart = nextAvailableStart(for: signedInTechnician, call: job),
                                       nextStart > job.scheduledDate {
                                        assign(job, to: signedInTechnician, reschedulingTo: nextStart)
                                    } else {
                                        assign(job, to: signedInTechnician)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .tint(Color.brandGold)
                                .disabled(
                                    nextAvailableStart(for: signedInTechnician, call: job) == nil &&
                                        TechnicianWorkShiftPolicy.hasConfiguredSchedule(
                                            technicianID: signedInTechnician.id,
                                            shifts: technicianWorkShifts
                                        )
                                )
                            }

                            if !assignableTechnicians.isEmpty {
                                Menu {
                                    ForEach(assignableTechnicians) { technician in
                                        let proposedStart = nextAvailableStart(for: technician, call: job)
                                        if let nextAvailableStart = proposedStart,
                                           nextAvailableStart > job.scheduledDate {
                                            Button("\(AppAccess.scheduleLabel(for: technician)) • move to \(nextAvailableStart.formatted(date: .omitted, time: .shortened))") {
                                                assign(job, to: technician, reschedulingTo: nextAvailableStart)
                                            }
                                        } else if proposedStart == nil,
                                                  TechnicianWorkShiftPolicy.hasConfiguredSchedule(
                                                    technicianID: technician.id,
                                                    shifts: technicianWorkShifts
                                                  ) {
                                            Button("\(AppAccess.scheduleLabel(for: technician)) • no scheduled hours") {}
                                                .disabled(true)
                                        } else {
                                            Button(AppAccess.scheduleLabel(for: technician)) {
                                                assign(job, to: technician)
                                            }
                                        }
                                    }
                                } label: {
                                    Label("Assign Technician", systemImage: "person.crop.circle.badge.plus")
                                }
                                .tint(Color.brandGold)
                            }
                        }
                    }
                }
            }

            if isAdminUser && !readyToInvoiceCalls.isEmpty {
                Divider()
                Text("Ready To Bill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.brandGold)

                ForEach(readyToInvoiceCalls.prefix(3)) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(displayTitle(for: job))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(displaySubtitle(for: job))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(job.scheduledDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Button("Open Invoice Builder") {
                            openDocumentation(job, at: .recommended)
                        }
                        .buttonStyle(.bordered)
                        .tint(Color.brandGold)
                    }
                }
            }

            if isAdminUser && !needsCloseoutCalls.isEmpty {
                Divider()
                Text("Needs Closeout")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.brandGold)

                ForEach(needsCloseoutCalls.prefix(3)) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(displayTitle(for: job))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(closeoutReason(for: job))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(job.scheduledDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Button("Open Closeout") {
                            openDocumentation(job, at: .closeout)
                        }
                        .buttonStyle(.bordered)
                        .tint(Color.brandGold)
                    }
                }
            }

            if isAdminUser && !quickBooksAttentionPayments.isEmpty {
                Divider()
                Text("QuickBooks Attention")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.brandGold)

                ForEach(quickBooksAttentionPayments.prefix(3)) { payment in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(payment.invoice.customer.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(payment.quickBooksAccountingSyncDetail ?? "QuickBooks payment sync needs attention")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Text(payment.amount, format: .currency(code: "USD"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Button("Open Payments") {
                            GunnAireAppIntentRouter.storePaymentCollectionRoute(payment.invoice.id)
                        }
                        .buttonStyle(.bordered)
                        .tint(Color.brandGold)
                    }
                }
            }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Label("Work Queue", systemImage: "tray.full")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.brandGold)
                        Spacer()
                        Text(workQueueSummary.detail)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var jobSearchSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Find Jobs")
                Spacer()
                if !searchedJobs.isEmpty {
                    Text("\(searchedJobs.count) match\(searchedJobs.count == 1 ? "" : "es")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            TextField("Search customer, equipment, report, concern, follow-up", text: $jobSearchText)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .textFieldStyle(.roundedBorder)

            if !jobSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if searchedJobs.isEmpty {
                    Text("No jobs match that search.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(searchedJobs.prefix(6))) { job in
                        Button {
                            selectedDate = Calendar.current.startOfDay(for: job.scheduledDate)
                            navigationPath.append(job)
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(displayTitle(for: job))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(displaySubtitle(for: job))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let action = job.nextServiceReportActionLabel {
                                        Text(action)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                            .lineLimit(1)
                                    } else if let concern = job.openServiceConcernRows.first {
                                        Text("\(concern.label): \(concern.value)")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text(job.scheduledDate.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        if job.id != searchedJobs.prefix(6).last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private func selectedDayCallRow(for call: ServiceCall) -> some View {
        serviceCallCard(for: call)
    }

    @ViewBuilder
    private func serviceCallCard(for call: ServiceCall) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                serviceCallSummary(for: call)

                Button {
                    navigationPath.append(call)
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Open job details")
                .accessibilityIdentifier("OpenServiceCall-\(call.id.uuidString)")

                if canManageDispatch {
                    Button {
                        editingCall = call
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Edit schedule")
                    .accessibilityIdentifier("EditSchedule-\(call.id.uuidString)")

                    Button(role: .destructive) {
                        deleteConfirmationCall = ScheduleDeletionConfirmation(call: call, context: modelContext)
                    } label: {
                        Image(systemName: "trash")
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .accessibilityLabel("Delete calendar event")
                    .accessibilityIdentifier("DeleteSchedule-\(call.id.uuidString)")
                }
            }

            HStack(spacing: 10) {
                Button(CustomerDataMaintenance.isSystemCalendarCustomer(call.customer) ? "Assign Customer" : "Customer") {
                    if CustomerDataMaintenance.isSystemCalendarCustomer(call.customer) {
                        editingCall = call
                    } else if let customer = call.customer {
                        GunnAireAppIntentRouter.storeCustomerRoute(customer.id)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(call.customer == nil)

                if hasNavigableAddress(for: call) {
                    Button("Navigate") {
                        openMaps(for: call)
                    }
                    .buttonStyle(.bordered)
                }

                if isAdminUser || canCollectFieldPayments {
                    let opensCloseout = shouldPrioritizeCloseout(for: call)
                    Button(opensCloseout ? "Closeout" : documentationActionTitle(for: call, compact: true)) {
                        openDocumentation(call, at: opensCloseout ? .closeout : .recommended)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("OpenDocumentation-\(call.id.uuidString)")
                }

                if canCollectFieldPayments, let invoice = invoice(for: call), invoice.isReadyForPaymentCollection, !isInvoicePaid(invoice) {
                    Button(tapToPayReady ? "Pay" : "Collect") {
                        openDocumentation(call, at: tapToPayReady ? .tapToPay : .collectPayment)
                    }
                    .buttonStyle(.bordered)
                } else if canManageDispatch, call.assignedTechnician == nil, let signedInTechnician {
                    Button(assignToMeTitle(for: call, technician: signedInTechnician)) {
                        if let nextStart = nextAvailableStart(for: signedInTechnician, call: call),
                           nextStart > call.scheduledDate {
                            assign(call, to: signedInTechnician, reschedulingTo: nextStart)
                        } else {
                            assign(call, to: signedInTechnician)
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(
                        nextAvailableStart(for: signedInTechnician, call: call) == nil &&
                            TechnicianWorkShiftPolicy.hasConfiguredSchedule(
                                technicianID: signedInTechnician.id,
                                shifts: technicianWorkShifts
                            )
                    )
                } else if isAdminUser && call.isReadyToCreateBillingDocument {
                    Button("Invoice") {
                        openDocumentation(call, at: .recommended)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .font(.caption.weight(.semibold))
            .tint(Color.brandGold)
            if canManageDispatch, GoogleCalendarScheduleSync.hasUnconfirmedLegacyCreateReservation(call) {
                Button(checkingGoogleLinkID == call.id ? "Checking reserved Google event…" :
                       "Check Reserved Google Event") {
                    checkReservedGooglePublication(for: call)
                }
                .buttonStyle(.bordered)
                .disabled(checkingGoogleLinkID != nil || repairingGoogleLinkID != nil ||
                    publishingUnlinkedGoogleID != nil)
                .accessibilityIdentifier("CheckReservedGoogleEvent-\(call.id.uuidString)")
                if let message = googleLinkCheckMessages[call.id] {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("GoogleLinkCheckResult-\(call.id.uuidString)")
                }
            } else if canManageDispatch, call.googleEventManagedByApp,
               call.googleEventID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
               call.status == .scheduled || call.status == .inProgress {
                Button(checkingGoogleLinkID == call.id ? "Checking Google Link…" : "Check Google Link") {
                    checkGoogleLink(for: call)
                }
                .buttonStyle(.bordered)
                .disabled(checkingGoogleLinkID != nil || repairingGoogleLinkID != nil)
                .accessibilityIdentifier("CheckGoogleLink-\(call.id.uuidString)")
                if let message = googleLinkCheckMessages[call.id] {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("GoogleLinkCheckResult-\(call.id.uuidString)")
                }
                verifiedGoogleEventButton(for: call)
            } else if canManageDispatch, !call.googleEventManagedByApp,
                      call.googleEventID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                Button(checkingGoogleLinkID == call.id ? "Checking Google Event…" : "Check Google Event & Alerts") {
                    checkGoogleLink(for: call)
                }
                .buttonStyle(.bordered)
                .disabled(checkingGoogleLinkID != nil || repairingGoogleLinkID != nil)
                .accessibilityIdentifier("CheckImportedGoogleEvent-\(call.id.uuidString)")
                if let message = googleLinkCheckMessages[call.id] {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("GoogleLinkCheckResult-\(call.id.uuidString)")
                }
                verifiedGoogleEventButton(for: call)
            } else if canManageDispatch,
                      let guidance = ScheduleGoogleLinkStatus.unlinkedReviewGuidance(
                        call, connectedGoogleEmail: googleAuth.signedInEmail) {
                Button(checkingGoogleLinkID == call.id ? "Checking Google calendars…" : "Review Google publication") {
                    inspectUnlinkedGoogleJob(call, guidance: guidance)
                }
                .buttonStyle(.bordered)
                .disabled(checkingGoogleLinkID != nil || repairingGoogleLinkID != nil ||
                    publishingUnlinkedGoogleID != nil)
                .accessibilityIdentifier("ReviewUnlinkedGoogleEvent-\(call.id.uuidString)")
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private func serviceCallSummary(for call: ServiceCall) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayTitle(for: call))
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text(displaySubtitle(for: call))
                        .font(.caption.weight(.semibold))
                        .foregroundColor(Color.brandGold)
                }
                Spacer()
                Text(call.promisedArrivalWindowSummary ?? call.scheduledDate.formatted(date: .omitted, time: .shortened))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(call.status.rawValue.capitalized)
                .font(.caption)
                .foregroundColor(.gray)
            if let customerID = call.customer?.id,
               let alert = CustomerOperationalAlertPolicy.activeAlerts(
                customerID: customerID,
                serviceLocationID: call.serviceLocationID,
                in: operationalAlerts
            ).first {
                let activeCount = CustomerOperationalAlertPolicy.activeAlerts(
                    customerID: customerID,
                    serviceLocationID: call.serviceLocationID,
                    in: operationalAlerts
                ).count
                Label(
                    alert.blocksNewScheduling
                        ? "Do Not Service"
                        : "\(alert.title)\(activeCount > 1 ? " +\(activeCount - 1)" : "")",
                    systemImage: alert.kind.systemImage
                )
                .font(.caption2.weight(.semibold))
                .foregroundStyle(alert.blocksNewScheduling ? .red : .orange)
                .lineLimit(1)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("ScheduleOperationalAlert-\(call.id.uuidString)")
            }
            if call.dispatchUrgency != .normal {
                Label(call.dispatchUrgency.displayName, systemImage: call.dispatchUrgency == .emergency ? "exclamationmark.triangle.fill" : "flag.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(call.dispatchUrgency == .emergency ? .red : .orange)
            }
            if call.isCorrectiveWorkClassification {
                Label {
                    Text(correctiveDispatchSummary(for: call))
                        .lineLimit(1)
                } icon: {
                    Image(systemName: call.visitDisposition == .warranty ? "shield.checkered" : "arrow.trianglehead.clockwise")
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .accessibilityIdentifier("CorrectiveStatus-\(call.id.uuidString)")
            }
            if call.technicianJobPresence == .enRoute || call.technicianJobPresence == .onSite {
                Label(call.technicianJobPresence.displayName, systemImage: call.technicianJobPresence == .enRoute ? "car.fill" : "mappin.and.ellipse")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(call.technicianJobPresence == .enRoute ? .orange : .green)
            }
            if let promisedArrivalWindowSummary = call.promisedArrivalWindowSummary {
                Text("Customer window • \(promisedArrivalWindowSummary)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.brandGold)
            }
            if let address = call.siteAddress ?? call.customer?.address,
               !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(address)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                if let technician = call.assignedTechnician {
                    Label(technician.name, systemImage: "person.fill")
                } else {
                    Label("Unassigned", systemImage: "person.slash")
                }
                if !call.additionalTechnicianIDs.isEmpty {
                    Label("+\(call.additionalTechnicianIDs.count) crew", systemImage: "person.2.fill")
                }
                if GoogleCalendarScheduleSync.hasUnconfirmedLegacyCreateReservation(call) {
                    Label(canManageDispatch ? "Google creation unconfirmed • check reserved event" :
                          "Google creation unconfirmed", systemImage: "calendar.badge.exclamationmark")
                } else if canManageDispatch, let missingID = missingGoogleEventIDs[call.id],
                   missingID == call.googleEventID {
                    Label("Google event missing", systemImage: "calendar.badge.exclamationmark")
                } else if canManageDispatch, GoogleCalendarScheduleSync.staffInvitationsNeedAttention(for: call,
                    connectedGoogleEmail: googleAuth.signedInEmail, workspaceEmail: AppIdentity.currentEmail) {
                    Label("Google schedule saved • staff invitations pending", systemImage: "person.crop.circle.badge.exclamationmark")
                } else if canManageDispatch, GoogleCalendarScheduleSync.needsOutboundSync(call) {
                    Label(call.googleEventID == nil ? "Google schedule pending" :
                          (call.googleCalendarPendingAt == nil ? "Google link unconfirmed — check link" :
                           "Google update pending • Sync Google"),
                          systemImage: "calendar.badge.exclamationmark")
                } else if canManageDispatch, ScheduleGoogleLinkStatus.needsUnlinkedReview(call) {
                    Label(call.googleEventManagedByApp
                          ? "Google not linked • open and save to publish"
                          : "Google not linked • review publication",
                          systemImage: "calendar.badge.exclamationmark")
                } else if call.googleEventID != nil {
                    Label(canManageDispatch
                          ? (verifiedGoogleEventLinks[call.id]?.matches(call: call,
                                connectedEmail: googleAuth.signedInEmail,
                                workspaceStamp: CompanyWorkspaceAccessController.shared.operationStamp) == true
                              ? "Google link verified"
                              : (call.googleEventConfirmedAt == nil ? "Google link saved • verify in Google Calendar" : "Google schedule last confirmed"))
                          : "Google event linked",
                          systemImage: canManageDispatch && call.googleEventConfirmedAt == nil
                              ? "calendar.badge.exclamationmark" : "calendar")
                }
                if call.documentationStartedAt != nil {
                    Label("Started", systemImage: "doc.text")
                }
                if isAdminUser && call.isReadyToCreateBillingDocument {
                    Label("Ready to Bill", systemImage: "doc.badge.plus")
                }
                if isAdminUser, let invoice = invoice(for: call), invoice.finalizedAt == nil || invoice.customerSignedAt == nil {
                    Label("Closeout", systemImage: "signature")
                }
                if call.followUpRequired {
                    Label("Follow-Up", systemImage: "arrow.uturn.forward.circle.fill")
                }
                if isAdminUser, let estimate = estimate(for: call) {
                    Label(estimate.status.capitalized, systemImage: "list.clipboard.fill")
                }
                if (isAdminUser || canCollectFieldPayments), let invoice = invoice(for: call) {
                    Label(invoice.paymentCollectionBlockedMessage == nil
                          ? Invoice.resolvedStatus(for: invoice, payments: payments).capitalized : "Invoice review",
                          systemImage: invoice.paymentCollectionBlockedMessage != nil ? "exclamationmark.triangle.fill"
                          : isInvoicePaid(invoice) ? "checkmark.circle.fill" : "creditcard.fill")
                } else if (isAdminUser || canCollectFieldPayments), call.linkedInvoiceID != nil {
                    Label("Invoice pending sync", systemImage: "icloud")
                }
                if (isAdminUser || canCollectFieldPayments) && isCollectionOverdue(for: call) {
                    Label("Overdue", systemImage: "exclamationmark.triangle.fill")
                }
                if (isAdminUser || canCollectFieldPayments), let balanceDue = balanceDue(for: call), balanceDue > 0 {
                    Text("Due \(balanceDue, format: .currency(code: "USD"))")
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary)
            if call.googleEventID != nil {
                Text(GoogleCalendarScheduleSync.calendarRouteLabel(
                    for: call, connectedEmail: googleAuth.signedInEmail
                ))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("ScheduleGoogleCalendarRoute-\(call.id.uuidString)")
            } else if let pendingRoute = ScheduleGoogleLinkStatus.selectedPendingRouteLabel(call) {
                Text(pendingRoute)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("ScheduleGoogleCalendarRoute-\(call.id.uuidString)")
            }
            if let closeoutAttention = closeoutAttentionText(for: call) {
                Label(closeoutAttention, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.orange)
                    .lineLimit(2)
            }
        }
    }

    private func documentationActionTitle(for call: ServiceCall, compact: Bool) -> String {
        let hasDocumentation = call.linkedEstimateID != nil || call.linkedInvoiceID != nil || call.documentationStartedAt != nil
        switch call.type {
        case .estimate:
            return hasDocumentation ? (compact ? "Estimate" : "Continue Estimate") : "Start Estimate"
        case .install, .replacement, .maintenance, .repair, .service, .meeting, .reminder, .siteVisit, .other:
            if call.linkedInvoiceID != nil {
                return compact ? "Invoice" : "Continue Invoice"
            }
            return hasDocumentation ? (compact ? "Docs" : "Continue Documentation") : "Start Docs"
        }
    }

    private func displayTitle(for call: ServiceCall) -> String {
        if let eventTitle = call.eventTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !eventTitle.isEmpty {
            if !GoogleCalendarScheduleSync.isGeneratedCalendarTitle(eventTitle) {
                return eventTitle
            }
            if let originalCalendarTitle = GoogleCalendarScheduleSync.calendarEventSummary(from: call.notes) {
                return originalCalendarTitle
            }
            if let noteTitle = firstMeaningfulNoteLine(from: call.notes),
               CustomerDataMaintenance.isSystemCalendarCustomer(call.customer) {
                return noteTitle
            }
            return eventTitle
        }
        if let originalCalendarTitle = GoogleCalendarScheduleSync.calendarEventSummary(from: call.notes) {
            return originalCalendarTitle
        }
        if let noteTitle = firstMeaningfulNoteLine(from: call.notes),
           CustomerDataMaintenance.isSystemCalendarCustomer(call.customer) {
            return noteTitle
        }
        guard CustomerDataMaintenance.isSystemCalendarCustomer(call.customer) else {
            return call.customerDisplayName
        }
        return "Unassigned calendar event"
    }

    private func correctiveDispatchSummary(for call: ServiceCall) -> String {
        guard let reason = call.correctiveWorkReason else {
            return call.visitDisposition.displayName
        }
        return "\(call.visitDisposition.displayName) • \(reason.displayName)"
    }

    private func displaySubtitle(for call: ServiceCall) -> String {
        if CustomerDataMaintenance.isSystemCalendarCustomer(call.customer) {
            return "Unassigned customer • \(call.type.displayName)"
        }
        if call.eventTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return "\(call.customerDisplayName) • \(call.type.displayName)"
        }
        return call.type.displayName
    }

    private func firstMeaningfulNoteLine(from notes: String?) -> String? {
        guard let notes else { return nil }
        return notes
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.localizedCaseInsensitiveContains("Calendar event:") }
    }

    private func wakePendingCalendarIfReady() {
        let currentWorkspace = CompanyWorkspaceAccessController.shared.operationStamp
        verifiedGoogleEventLinks = verifiedGoogleEventLinks.filter { callID, link in
            guard let call = serviceCalls.first(where: { $0.id == callID }) else { return false }
            return link.matches(call: call, connectedEmail: googleAuth.signedInEmail,
                workspaceStamp: currentWorkspace)
        }
        guard ScheduleGoogleLinkStatus.shouldWakePendingCalendar(
            canManageDispatch: canManageDispatch,
            sceneIsActive: scenePhase == .active,
            authorization: googleAuth.googleCalendarAuthorizationState
        ) else { return }
        GoogleCalendarScheduleSync.retryPendingIfNeeded(
            auth: googleAuth,
            modelContext: modelContext,
            signedInEmail: AppIdentity.currentEmail
        )
    }

    private func deleteCall(_ call: ServiceCall) {
        do {
            try GoogleCalendarWorkflow.requireDispatchAccess(context: modelContext, email: AppIdentity.currentEmail)
            try GoogleCalendarScheduleSync.validateRemoval(call, context: modelContext)
            if GoogleCalendarScheduleSync.shouldAttemptManagedCalendarDeletion(for: call) {
                guard googleAuth.isAuthenticated else {
                    syncMessage = "Reconnect Google before deleting this linked event. The appointment has been retained."
                    return
                }
                syncMessage = "Checking the original Google Calendar event..."
                GoogleCalendarScheduleSync.deleteImmediately(call: call, auth: googleAuth, modelContext: modelContext) { result in
                    switch result {
                    case .success(let message): syncMessage = message
                    case .failure(let error): syncMessage = error.localizedDescription
                    }
                }
            } else {
                try GoogleCalendarScheduleSync.removeLocalEntry(call, context: modelContext)
                syncMessage = "Deleted the local calendar entry. Externally managed Google events were left unchanged."
            }
        } catch { syncMessage = error.localizedDescription }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(Color.brandGold)
    }

    private var emptyDayState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No events for this date.")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(canManageDispatch
                 ? "Choose another date on the calendar or add a new service call."
                 : "Choose another date or ask Dispatch to schedule work.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var dispatchAccessRequiredView: some View {
        NavigationStack {
            ContentUnavailableView(
                "Dispatch Access Required",
                systemImage: "person.badge.shield.checkmark",
                description: Text("Only a dispatcher or administrator can change company appointments, assignments, or capacity.")
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        showingAddCallSheet = false
                        editingCall = nil
                    }
                }
            }
        }
    }

    private func checkGoogleLink(for call: ServiceCall) {
        guard canManageDispatch, checkingGoogleLinkID == nil, repairingGoogleLinkID == nil else { return }
        googleLinkCheckMessages.removeValue(forKey: call.id)
        verifiedGoogleEventLinks.removeValue(forKey: call.id)
        guard googleAuth.googleCalendarAuthorizationState == .ready else {
            reportGoogleLinkCheck(googleAuth.googleCalendarAuthorizationState.detail, for: call.id)
            return
        }
        let workflow: GoogleCalendarWorkflow
        do {
            workflow = try GoogleCalendarWorkflow(auth: googleAuth, context: modelContext,
                                                  signedInEmail: AppIdentity.currentEmail)
        } catch {
            reportGoogleLinkCheck("Google link check could not start: \(error.localizedDescription)", for: call.id)
            return
        }
        checkingGoogleLinkID = call.id
        missingGoogleEventReview = nil
        unlinkedGoogleEventReview = nil
        googleLinkCheckAlertMessage = nil
        Task { @MainActor in
            let result = await GoogleCalendarScheduleSync.checkGoogleLink(call: call, workflow: workflow)
            guard checkingGoogleLinkID == call.id else { return }
            checkingGoogleLinkID = nil
            switch result {
            case .success(let check):
                if let review = check.missingEventReview {
                    missingGoogleEventIDs[call.id] = review.eventID
                    missingGoogleEventReview = review
                    reportGoogleLinkCheck("The saved Google event ID was not found for \(review.accountEmail). Review that account's original calendar before choosing Recreate Missing Event.", for: call.id)
                } else {
                    missingGoogleEventIDs.removeValue(forKey: call.id)
                    if let link = check.verifiedLink,
                       link.matches(call: call, connectedEmail: googleAuth.signedInEmail,
                           workspaceStamp: CompanyWorkspaceAccessController.shared.operationStamp) {
                        verifiedGoogleEventLinks[call.id] = link
                    }
                    let account = googleAuth.signedInEmail ?? "the connected Google account"
                    let route = GoogleCalendarScheduleSync.calendarRouteLabel(
                        for: call, connectedEmail: googleAuth.signedInEmail)
                    let linkDetail = verifiedGoogleEventLinks[call.id] == nil
                        ? " Google did not provide a direct web link for this event."
                        : " Use Open in Google Calendar to view it outside the app."
                    let alertDetail = check.alertGuidance.map { " Alert check: \($0)" } ??
                        " Google reminder settings may still need review; a linked event does not guarantee a device notification."
                    reportGoogleLinkCheck("The original event is present for \(account). \(route).\(linkDetail) No new event was created.\(alertDetail)", for: call.id)
                }
            case .failure(let error):
                reportGoogleLinkCheck("Google link check needs review: \(error.localizedDescription) No event was created.", for: call.id)
            }
        }
    }

    private func inspectUnlinkedGoogleJob(_ call: ServiceCall, guidance: String) {
        guard canManageDispatch, checkingGoogleLinkID == nil, repairingGoogleLinkID == nil,
              publishingUnlinkedGoogleID == nil,
              ScheduleGoogleLinkStatus.unlinkedReviewGuidance(
                call, connectedGoogleEmail: googleAuth.signedInEmail) != nil else { return }
        missingGoogleEventReview = nil
        unlinkedGoogleEventReview = nil
        unlinkedPublishReview = nil
        googleLinkCheckAlertMessage = nil
        guard googleAuth.googleCalendarAuthorizationState == .ready else {
            reportGoogleLinkCheck("\(guidance) \(googleAuth.googleCalendarAuthorizationState.detail)", for: call.id)
            return
        }
        let workflow: GoogleCalendarWorkflow
        do {
            workflow = try GoogleCalendarWorkflow(auth: googleAuth, context: modelContext,
                signedInEmail: AppIdentity.currentEmail, scope: [call])
        } catch {
            reportGoogleLinkCheck("Google inspection could not start: \(error.localizedDescription) No event was created or linked.", for: call.id)
            return
        }
        checkingGoogleLinkID = call.id
        Task { @MainActor in
            let result = await GoogleCalendarScheduleSync.inspectUnlinkedCalendarJob(call: call, workflow: workflow)
            guard checkingGoogleLinkID == call.id else { return }
            checkingGoogleLinkID = nil
            switch result {
            case .success(let inspection):
                let scope = "\(inspection.searchedCalendarIDs.count) accessible Google calendar(s) for \(inspection.accountEmail)"
                if inspection.noMatchWithinScope {
                    do {
                        let review = try GoogleCalendarScheduleSync.prepareUnlinkedPublishReview(
                            call: call, inspection: inspection, workflow: workflow)
                        let message = "Read-only search of \(scope), including the saved calendar \(inspection.originalCalendarID), found no matching GunnAire ID, job marker, or same-time event near this appointment. An event could still exist in another account or time slot. Confirm only after checking Google Calendar."
                        syncMessage = message
                        googleLinkCheckMessages[call.id] = message
                        unlinkedPublishReview = review
                    } catch {
                        reportGoogleLinkCheck("Google publication review expired: \(error.localizedDescription) No event was created or linked.", for: call.id)
                    }
                } else {
                    unlinkedGoogleEventReview = GoogleCalendarScheduleSync.linkReview(
                        call: call, workflow: workflow, inspection: inspection)
                    let examples = inspection.candidates.prefix(3).map {
                        let title = $0.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let displayTitle = title?.isEmpty == false ? (title ?? "Untitled event") : "Untitled event"
                        return "\(displayTitle) — \($0.calendarID) [\($0.reason.displayName)]"
                    }.joined(separator: "; ")
                    let action = unlinkedGoogleEventReview == nil
                        ? "Only a uniquely identified, writable GunnAire event can be linked. Same-time matches require manual review."
                        : "Link Existing Event will save only this event's route and ID after another full check. It will not create an event or send an invitation."
                    reportGoogleLinkCheck("Read-only search of \(scope) found \(inspection.candidates.count) possible event(s): \(examples). \(action) No event was created or linked.", for: call.id)
                }
            case .failure(let error):
                reportGoogleLinkCheck("Google inspection is incomplete: \(error.localizedDescription) No absence was confirmed, and no event was created or linked.", for: call.id)
            }
        }
    }

    private func linkExistingGoogleEvent(_ review: GoogleCalendarScheduleSync.UnlinkedEventLinkReview) {
        let call = review.call
        guard canManageDispatch, checkingGoogleLinkID == nil, repairingGoogleLinkID == nil,
              googleAuth.googleCalendarAuthorizationState == .ready else { return }
        checkingGoogleLinkID = call.id
        verifiedGoogleEventLinks.removeValue(forKey: call.id)
        Task { @MainActor in
            let result = await GoogleCalendarScheduleSync.linkExistingEvent(review)
            guard checkingGoogleLinkID == call.id else { return }
            checkingGoogleLinkID = nil
            switch result {
            case .success(let outcome):
                if let remote = outcome.verifiedEvent,
                   let link = GoogleCalendarScheduleSync.VerifiedGoogleEventLink(
                    remote: remote, call: call, connectedEmail: googleAuth.signedInEmail,
                    workspaceStamp: CompanyWorkspaceAccessController.shared.operationStamp),
                   link.matches(call: call, connectedEmail: googleAuth.signedInEmail,
                       workspaceStamp: CompanyWorkspaceAccessController.shared.operationStamp) {
                    verifiedGoogleEventLinks[call.id] = link
                }
                reportGoogleLinkCheck(outcome.message, for: call.id)
            case .failure(let error):
                reportGoogleLinkCheck("Google event linking needs review: \(error.localizedDescription) No event or invitation was sent.", for: call.id)
            }
        }
    }

    private func checkReservedGooglePublication(for call: ServiceCall) {
        guard canManageDispatch, checkingGoogleLinkID == nil,
              repairingGoogleLinkID == nil, publishingUnlinkedGoogleID == nil,
              GoogleCalendarScheduleSync.hasUnconfirmedLegacyCreateReservation(call) else { return }
        guard googleAuth.googleCalendarAuthorizationState == .ready else {
            reportGoogleLinkCheck(googleAuth.googleCalendarAuthorizationState.detail, for: call.id)
            return
        }
        let workflow: GoogleCalendarWorkflow
        do {
            workflow = try GoogleCalendarWorkflow(auth: googleAuth, context: modelContext,
                signedInEmail: AppIdentity.currentEmail, scope: [call])
        } catch {
            reportGoogleLinkCheck("Reserved Google event check could not start: \(error.localizedDescription)",
                for: call.id)
            return
        }
        checkingGoogleLinkID = call.id
        googleLinkCheckAlertMessage = nil
        Task { @MainActor in
            let result = await GoogleCalendarScheduleSync.checkReservedLegacyPublication(
                call: call, workflow: workflow)
            guard checkingGoogleLinkID == call.id else { return }
            checkingGoogleLinkID = nil
            switch result {
            case .success(let message):
                reportGoogleLinkCheck(message, for: call.id)
            case .failure(let error):
                reportGoogleLinkCheck("Reserved Google event remains unconfirmed: \(error.localizedDescription) No new event was created; the reserved ID was retained for review.",
                    for: call.id)
            }
        }
    }

    private func publishUnlinkedGoogleJob(_ review: GoogleCalendarScheduleSync.UnlinkedPublishReview) {
        guard canManageDispatch, publishingUnlinkedGoogleID == nil,
              checkingGoogleLinkID == nil, repairingGoogleLinkID == nil,
              googleAuth.googleCalendarAuthorizationState == .ready else {
            reportGoogleLinkCheck("Reconnect Google and review this appointment again before publishing.",
                for: review.call.id)
            return
        }
        publishingUnlinkedGoogleID = review.call.id
        syncMessage = "Rechecking Google calendars before publishing…"
        Task { @MainActor in
            let result = await GoogleCalendarScheduleSync.publishUnlinkedCalendarJob(review)
            guard publishingUnlinkedGoogleID == review.call.id else { return }
            publishingUnlinkedGoogleID = nil
            switch result {
            case .success(let message):
                reportGoogleLinkCheck(message, for: review.call.id)
            case .failure(let error):
                reportGoogleLinkCheck("Google publication was not confirmed: \(error.localizedDescription) Review the connected Google Calendar before trying again; an uncertain request will retain its reserved event ID.",
                    for: review.call.id)
            }
        }
    }

    @ViewBuilder
    private func verifiedGoogleEventButton(for call: ServiceCall) -> some View {
        if let link = verifiedGoogleEventLinks[call.id],
           link.matches(call: call, connectedEmail: googleAuth.signedInEmail,
               workspaceStamp: CompanyWorkspaceAccessController.shared.operationStamp) {
            Button("Open in Google Calendar") { openVerifiedGoogleEvent(for: call, displayedLink: link) }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("OpenVerifiedGoogleEvent-\(call.id.uuidString)")
        }
    }

    private func openVerifiedGoogleEvent(for call: ServiceCall,
                                         displayedLink: GoogleCalendarScheduleSync.VerifiedGoogleEventLink) {
        guard canManageDispatch,
              googleAuth.googleCalendarAuthorizationState == .ready,
              let current = verifiedGoogleEventLinks[call.id],
              current.url == displayedLink.url,
              current.matches(call: call, connectedEmail: googleAuth.signedInEmail,
                  workspaceStamp: CompanyWorkspaceAccessController.shared.operationStamp) else {
            verifiedGoogleEventLinks.removeValue(forKey: call.id)
            syncMessage = "The Google account, workspace or appointment changed. Check Google Link again before opening it."
            return
        }
        openURL(current.url)
    }

    private func reportGoogleLinkCheck(_ message: String, for callID: UUID) {
        syncMessage = message
        googleLinkCheckMessages[callID] = message
        if missingGoogleEventReview == nil {
            googleLinkCheckAlertMessage = message
        }
    }

    private func repairMissingGoogleEvent(_ review: GoogleCalendarScheduleSync.MissingEventReview) {
        guard canManageDispatch, repairingGoogleLinkID == nil,
              missingGoogleEventIDs[review.callID] == review.eventID else {
            syncMessage = "The saved appointment changed. Check its Google link again before repair."
            return
        }
        repairingGoogleLinkID = review.callID
        syncMessage = "Rechecking the original Google event before repair…"
        Task { @MainActor in
            let result = await GoogleCalendarScheduleSync.repairMissingEvent(review)
            guard repairingGoogleLinkID == review.callID else { return }
            repairingGoogleLinkID = nil
            switch result {
            case .success(let message):
                missingGoogleEventIDs.removeValue(forKey: review.callID)
                syncMessage = message
            case .failure(let error):
                // A failed reply may follow an accepted POST. The earlier 404
                // no longer proves the event is missing; require a new check.
                missingGoogleEventIDs.removeValue(forKey: review.callID)
                syncMessage = "Google event repair was not confirmed: \(error.localizedDescription) The saved event ID was retained. Check the original calendar before trying again."
            }
        }
    }

    private func syncGoogleCalendar() {
        guard AppAccess.canPerformScheduleMutation(
            .syncGoogleCalendar,
            email: AppIdentity.currentEmail,
            users: users
        ) else {
            syncMessage = "Dispatcher or administrator access is required to sync Google Calendar appointments."
            return
        }
        guard googleAuth.googleCalendarAuthorizationState == .ready else {
            syncMessage = googleAuth.googleCalendarAuthorizationState.detail
            return
        }
        isSyncingGoogleCalendar = true
        syncMessage = "Syncing Google Calendar..."
        let signedInEmail = AppIdentity.currentEmail
        let visibleCalls = ScheduleGoogleLinkStatus.verificationCalls(
            selectedDay: selectedDayCalls, upcoming: upcomingJobs)
        GoogleCalendarScheduleSync.sync(
            auth: googleAuth,
            modelContext: modelContext,
            signedInEmail: signedInEmail,
            isAdminUser: isAdminUser,
            verifyConfirmedCalls: visibleCalls
        ) { result in
            DispatchQueue.main.async {
                isSyncingGoogleCalendar = false
                switch result {
                case .success(let outcome):
                    missingGoogleEventIDs = ScheduleGoogleLinkStatus.reconciledMissingIDs(
                        existing: missingGoogleEventIDs, verifiedNotFoundIDs: outcome.verifiedNotFoundIDs,
                        visibleCalls: visibleCalls)
                    syncMessage = outcome.message
                case .failure(let error):
                    let detail = error.localizedDescription
                    if detail.localizedCaseInsensitiveContains("insufficient") ||
                        detail.localizedCaseInsensitiveContains("scope") ||
                        detail.localizedCaseInsensitiveContains("forbidden") {
                        syncMessage = "Google Calendar sync failed: \(detail) Disconnect Google in Settings and reconnect it so the app can request calendar permission."
                    } else {
                        syncMessage = "Google Calendar sync failed: \(detail)"
                    }
                }
            }
        }
    }

    private func openMaps(for call: ServiceCall) {
        if let url = AppleMapsDirections.destinationURL(
            siteAddress: call.siteAddress,
            customerAddress: call.customer?.address
        ) {
            openURL(url)
        }
    }

    private func hasNavigableAddress(for call: ServiceCall) -> Bool {
        AppleMapsDirections.destinationURL(
            siteAddress: call.siteAddress,
            customerAddress: call.customer?.address
        ) != nil
    }

    private func invoice(for call: ServiceCall) -> Invoice? {
        BillingMilestoneReconciliation.linkedInvoice(for: call, in: invoices, payments: payments)
    }

    private func estimate(for call: ServiceCall) -> Estimate? {
        guard let estimateID = call.linkedEstimateID else { return nil }
        return estimates.first { $0.id == estimateID }
    }

    private func balanceDue(for call: ServiceCall) -> Double? {
        guard let invoice = invoice(for: call), invoice.isReadyForPaymentCollection else { return nil }
        return Invoice.outstandingBalance(for: invoice, payments: payments)
    }

    private func isInvoicePaid(_ invoice: Invoice) -> Bool {
        Invoice.isPaid(invoice, payments: payments)
    }

    private func isCollectionOverdue(for call: ServiceCall) -> Bool {
        guard let invoice = invoice(for: call),
              let due = balanceDue(for: call),
              due > 0 else { return false }
        return Invoice.isOverdue(invoice, payments: payments)
    }

    private func followUpReason(for call: ServiceCall) -> String {
        if isCollectionOverdue(for: call) {
            return "Overdue payment follow-up"
        }
        if call.followUpRequired,
           let followUpAction = call.followUpAction?.trimmingCharacters(in: .whitespacesAndNewlines),
           !followUpAction.isEmpty {
            if let dueDate = call.followUpDueDate {
                return "\(followUpAction) • due \(dueDate.formatted(date: .abbreviated, time: .omitted))"
            }
            return followUpAction
        }
        if call.type == .estimate && call.linkedInvoiceID == nil {
            return "Estimate waiting on approval"
        }
        if call.followUpRequired {
            return "Technician follow-up required"
        }
        return "Needs attention"
    }

    private func closeoutReason(for call: ServiceCall) -> String {
        guard let invoice = invoice(for: call) else { return "Invoice needs closeout" }
        let readiness = closeoutReadiness(for: call, invoice: invoice)
        return readiness.missingActionSummary(limit: 1)
    }

    private func closeoutAttentionText(for call: ServiceCall) -> String? {
        guard isAdminUser,
              isScheduleCloseoutCandidate(call) else {
            return nil
        }
        let readiness = closeoutReadiness(for: call, invoice: invoice(for: call))
        guard !readiness.isReady else { return nil }
        return readiness.compactNextActionSummary
    }

    private func openDocumentation(
        _ call: ServiceCall,
        at destination: ScheduleDocumentationPresentation.Destination
    ) {
        // Job Documentation, closeout and payment collection all bill and
        // contact the customer. A job whose customer has not synced yet waits.
        guard call.customer != nil else {
            syncMessage = "This job's customer is still syncing. Documentation opens after sync completes."
            return
        }
        documentationPresentation = ScheduleDocumentationPresentation(
            call: call,
            destination: destination
        )
    }

    private func shouldPrioritizeCloseout(for call: ServiceCall) -> Bool {
        guard isAdminUser,
              isScheduleCloseoutCandidate(call) else {
            return false
        }
        return !closeoutReadiness(for: call, invoice: invoice(for: call)).isReady
    }

    private func isScheduleCloseoutCandidate(_ call: ServiceCall) -> Bool {
        call.linkedInvoiceID != nil ||
            call.workCompletedChecklist ||
            call.documentationChecklist ||
            call.status == .completed ||
            call.status == .invoiced
    }

    private func closeoutReadiness(for call: ServiceCall, invoice: Invoice?) -> JobCloseoutReadiness {
        call.closeoutReadiness(
            invoice: invoice,
            payments: payments.filter { payment in
                guard let invoice else { return false }
                return payment.invoice.id == invoice.id
            },
            attachments: attachments.filter { $0.serviceCallID == call.id },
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

    private func maintenanceReason(for contract: RecurringMaintenanceContract, scheduledVisit: ServiceCall?) -> String {
        if let scheduledVisit {
            return "Visit scheduled \(scheduledVisit.scheduledDate.formatted(date: .abbreviated, time: .shortened))"
        }
        if contract.isOverdue {
            return "Maintenance visit overdue"
        }
        if contract.needsReminder {
            return "Reminder window open"
        }
        return "\(contract.schedulePattern) maintenance due soon"
    }

    private func followUpEmailURL(for call: ServiceCall) -> URL? {
        guard let draft = followUpEmailDraft(for: call) else { return nil }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = draft.to
        components.queryItems = [
            URLQueryItem(name: "subject", value: draft.subject),
            URLQueryItem(name: "body", value: draft.body)
        ]
        return components.url
    }

    private func followUpEmailDraft(for call: ServiceCall) -> (to: String, subject: String, body: String)? {
        guard let customer = call.customer,
              let email = customer.email?.trimmingCharacters(in: .whitespacesAndNewlines),
              !email.isEmpty else { return nil }
        let trimmedFollowUpAction = call.followUpAction?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let followUpMessage = (trimmedFollowUpAction?.isEmpty == false)
            ? trimmedFollowUpAction!
            : "Please let us know if you would like to move forward or if you have any questions."
        return (
            to: email,
            subject: "Follow-Up From GunnAire",
            body: """
Hello \(customer.name),

Following up on your recent \(call.type.rawValue) appointment with GunnAire.

\(followUpMessage)

Thank you,
GunnAire
"""
        )
    }

    private func maintenanceReminderEmailURL(for contract: RecurringMaintenanceContract) -> URL? {
        guard let draft = maintenanceReminderEmailDraft(for: contract) else { return nil }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = draft.to
        components.queryItems = [
            URLQueryItem(name: "subject", value: draft.subject),
            URLQueryItem(name: "body", value: draft.body)
        ]
        return components.url
    }

    private func maintenanceReminderEmailDraft(for contract: RecurringMaintenanceContract) -> (to: String, subject: String, body: String)? {
        guard let email = contract.customer.email?.trimmingCharacters(in: .whitespacesAndNewlines),
              !email.isEmpty else { return nil }
        let reminderDetail: String
        if contract.needsRenewalAttention, let termEndsOn = contract.termEndsOn {
            reminderDetail = "Your \(contract.displayName) is due for renewal on \(termEndsOn.formatted(date: .abbreviated, time: .omitted))."
        } else {
            reminderDetail = "This is a reminder that your \(contract.schedulePattern) maintenance visit is due on \(contract.nextDate.formatted(date: .abbreviated, time: .omitted))."
        }
        return (
            to: email,
            subject: contract.needsRenewalAttention ? "Maintenance Agreement Renewal From GunnAire" : "Maintenance Reminder From GunnAire",
            body: """
Hello \(contract.customer.name),

\(reminderDetail)

Reply to this email if you would like us to schedule your visit.

Thank you,
GunnAire
"""
        )
    }

    private func maintenanceReminderWorkflow(for contract: RecurringMaintenanceContract) -> GunnAireMailWorkflow {
        contract.needsRenewalAttention ? .maintenanceRenewal : .maintenanceVisitReminder
    }

    private func lastMaintenanceReminderDate(for contract: RecurringMaintenanceContract) -> Date? {
        customerCommunications.first { communication in
            communication.maintenanceContractID == contract.id &&
            communication.workflow == maintenanceReminderWorkflow(for: contract) &&
            communication.normalizedDeliveryStatus == "sent"
        }?.deliveredAt
    }

    private func maintenanceReminderActionTitle(for contract: RecurringMaintenanceContract) -> String {
        if lastMaintenanceReminderDate(for: contract) != nil {
            return contract.needsRenewalAttention ? "Draft Another Renewal" : "Draft Another Reminder"
        }
        return contract.needsRenewalAttention ? "Draft Renewal" : "Draft Reminder"
    }

    private func openFollowUpEmail(for call: ServiceCall, fallbackURL: URL) {
        if googleAuth.isAuthenticated, let draft = followUpEmailDraft(for: call), let customer = call.customer {
            GunnAireAppIntentRouter.storeMailDraftRoute(
                to: draft.to,
                subject: draft.subject,
                body: draft.body,
                customerID: customer.id,
                serviceCallID: call.id,
                workflow: .serviceFollowUp
            )
        } else {
            openURL(fallbackURL)
        }
    }

    private func openMaintenanceReminderEmail(for contract: RecurringMaintenanceContract, fallbackURL: URL) {
        if googleAuth.isAuthenticated, let draft = maintenanceReminderEmailDraft(for: contract) {
            GunnAireAppIntentRouter.storeMailDraftRoute(
                to: draft.to,
                subject: draft.subject,
                body: draft.body,
                customerID: contract.customer.id,
                maintenanceContractID: contract.id,
                workflow: maintenanceReminderWorkflow(for: contract)
            )
        } else {
            openURL(fallbackURL)
        }
    }

    private func scheduleMaintenanceVisit(for contract: RecurringMaintenanceContract) {
        guard AppAccess.canPerformScheduleMutation(
            .scheduleMaintenance,
            email: AppIdentity.currentEmail,
            users: users
        ) else {
            maintenanceMessage = "Dispatcher or administrator access is required to schedule maintenance visits."
            return
        }
        guard contract.canScheduleVisit else { return }
        if let existingVisit = contract.scheduledVisit(forDueDate: contract.nextDate, in: serviceCalls) {
            selectedDate = Calendar.current.startOfDay(for: existingVisit.scheduledDate)
            navigationPath.append(existingVisit)
            return
        }
        let agreementDueDate = contract.nextDate
        let coveredEquipment = equipmentProfiles.first(where: {
            $0.customer?.id == contract.customer.id && contract.coveredEquipmentIDs.contains($0.id)
        })
        let serviceLocation = CustomerServiceLocationPolicy.location(
            id: coveredEquipment?.serviceLocationID,
            customerID: contract.customer.id,
            in: serviceLocations
        ) ?? CustomerServiceLocationPolicy.preferredLocation(for: contract.customer.id, in: serviceLocations)
        let serviceAddress = serviceLocation?.address ?? contract.customer.address?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let blocker = CustomerOperationalAlertPolicy.schedulingBlocker(
            customerID: contract.customer.id,
            serviceLocationID: serviceLocation?.id,
            in: operationalAlerts
        ) {
            maintenanceMessage = CustomerOperationalAlertPolicy.bookingRestrictionMessage(for: blocker)
            return
        }
        let call = ServiceCall(
            googleEventManagedByApp: true,
            siteAddress: serviceAddress?.isEmpty == false ? serviceAddress : nil,
            serviceLocationID: serviceLocation?.id,
            type: .maintenance,
            scheduledDate: contract.nextDate,
            duration: 90 * 60,
            customer: contract.customer,
            status: .scheduled,
            notes: "Scheduled from \(contract.displayName): \(contract.schedulePattern)",
            followUpRequired: false,
            maintenanceAgreementID: contract.id,
            maintenanceAgreementDueDate: agreementDueDate
        )
        if let coveredEquipment {
            call.customerEquipmentID = coveredEquipment.id
            call.equipmentName = coveredEquipment.name
            call.equipmentManufacturer = coveredEquipment.manufacturer
            call.equipmentModel = coveredEquipment.modelNumber
            call.equipmentSerialNumber = coveredEquipment.serialNumber
            call.equipmentLocation = coveredEquipment.location
            call.equipmentInstallDate = coveredEquipment.installDate
            call.equipmentWarrantyExpiration = coveredEquipment.warrantyExpiration
            call.equipmentType = coveredEquipment.equipmentType
            call.filterSize = coveredEquipment.filterSize
            call.equipmentNotes = coveredEquipment.notes
            coveredEquipment.applyTechnicalBaselines(to: call)
        }
        modelContext.insert(call)
        do {
            try ServiceCallCalendarOutbox.save(call) { try modelContext.save() }
        } catch {
            modelContext.delete(call)
            maintenanceMessage = "Could not save the maintenance visit. The agreement due date was not advanced."
            return
        }
        maintenanceMessage = "Scheduled \(contract.displayName) for \(agreementDueDate.formatted(date: .abbreviated, time: .omitted)). The next obligation advances only after completion."
        publishToGoogleCalendar(call)
        selectedDate = Calendar.current.startOfDay(for: call.scheduledDate)
        navigationPath.append(call)
    }

    private func scheduleFollowUpVisit(for sourceCall: ServiceCall) {
        guard AppAccess.canPerformScheduleMutation(
            .scheduleFollowUp,
            email: AppIdentity.currentEmail,
            users: users
        ) else {
            syncMessage = "Dispatcher or administrator access is required to schedule follow-up visits."
            return
        }
        guard let sourceCustomer = sourceCall.customer else {
            syncMessage = "This job's customer is still syncing. Schedule the follow-up after sync completes."
            return
        }
        if let blocker = CustomerOperationalAlertPolicy.schedulingBlocker(
            customerID: sourceCustomer.id,
            serviceLocationID: sourceCall.serviceLocationID,
            in: operationalAlerts
        ) {
            syncMessage = CustomerOperationalAlertPolicy.bookingRestrictionMessage(for: blocker)
            return
        }
        let previousFollowUpID = sourceCall.scheduledFollowUpServiceCallID
        let previousFollowUpRequired = sourceCall.followUpRequired
        let previousFollowUpAction = sourceCall.followUpAction
        let previousFollowUpDueDate = sourceCall.followUpDueDate
        let followUpCall = sourceCall.makeFollowUpVisit()
        modelContext.insert(followUpCall)
        let actorEmail = AppIdentity.currentEmail
        let sourceActivity = ServiceCallActivity.record(
            for: sourceCall,
            action: sourceCall.isCorrectiveWorkClassification ? "Corrective visit scheduled" : "Follow-up visit scheduled",
            detail: "Linked follow-up for \(followUpCall.scheduledDate.formatted(date: .abbreviated, time: .shortened)).",
            actorEmail: actorEmail,
            in: modelContext
        )
        let followUpActivity = ServiceCallActivity.record(
            for: followUpCall,
            action: "Created from prior job",
            detail: "Linked to source job \(String(sourceCall.id.uuidString.prefix(8)).uppercased()).",
            actorEmail: actorEmail,
            in: modelContext
        )
        do {
            try ServiceCallCalendarOutbox.save(followUpCall) { try modelContext.save() }
        } catch {
            modelContext.delete(sourceActivity)
            modelContext.delete(followUpActivity)
            modelContext.delete(followUpCall)
            sourceCall.scheduledFollowUpServiceCallID = previousFollowUpID
            sourceCall.followUpRequired = previousFollowUpRequired
            sourceCall.followUpAction = previousFollowUpAction
            sourceCall.followUpDueDate = previousFollowUpDueDate
            syncMessage = "Could not save the follow-up visit: \(error.localizedDescription)"
            return
        }
        publishToGoogleCalendar(followUpCall)
        selectedDate = Calendar.current.startOfDay(for: followUpCall.scheduledDate)
        navigationPath.append(followUpCall)
    }

    private func sourceCall(for estimate: Estimate) -> ServiceCall? {
        guard let sourceID = estimate.serviceCallID else { return nil }
        return serviceCalls.first { $0.id == sourceID }
    }

    private func presentApprovedWorkSchedule(for estimate: Estimate) {
        guard canManageDispatch else { return }
        if let existing = ApprovedEstimateScheduling.existingWorkOrder(for: estimate, in: serviceCalls) {
            selectedDate = Calendar.current.startOfDay(for: existing.scheduledDate)
            navigationPath.append(existing)
            return
        }
        guard estimate.hasRecordedCustomerApproval else {
            approvedWorkMessage = "Record traceable customer approval before scheduling this estimate."
            return
        }
        if let blocker = CustomerOperationalAlertPolicy.schedulingBlocker(
            customerID: estimate.customer.id,
            serviceLocationID: estimate.serviceLocationID ?? sourceCall(for: estimate)?.serviceLocationID,
            in: operationalAlerts
        ) {
            approvedWorkMessage = CustomerOperationalAlertPolicy.bookingRestrictionMessage(for: blocker)
            return
        }
        approvedWorkMessage = nil
        selectedEstimateForScheduling = estimate
    }

    @discardableResult
    private func createApprovedWorkOrder(
        for estimate: Estimate,
        scheduledDate: Date,
        duration: TimeInterval,
        workType: ServiceCallType
    ) -> Bool {
        guard canManageDispatch else { return false }
        if let blocker = CustomerOperationalAlertPolicy.schedulingBlocker(
            customerID: estimate.customer.id,
            serviceLocationID: estimate.serviceLocationID ?? sourceCall(for: estimate)?.serviceLocationID,
            in: operationalAlerts
        ) {
            approvedWorkMessage = CustomerOperationalAlertPolicy.bookingRestrictionMessage(for: blocker)
            return false
        }
        if let existing = ApprovedEstimateScheduling.existingWorkOrder(for: estimate, in: serviceCalls) {
            selectedDate = Calendar.current.startOfDay(for: existing.scheduledDate)
            navigationPath.append(existing)
            return true
        }
        let sourceCall = sourceCall(for: estimate)
        do {
            let approvedWorkCall = try ApprovedEstimateScheduling.makeWorkOrder(
                for: estimate,
                sourceCall: sourceCall,
                scheduledDate: scheduledDate,
                duration: duration,
                workType: workType
            )
            modelContext.insert(approvedWorkCall)
            estimate.scheduledServiceCallID = approvedWorkCall.id
            if estimate.serviceCallID == nil {
                estimate.serviceCallID = approvedWorkCall.id
            }
            sourceCall?.followUpRequired = false
            sourceCall?.followUpAction = nil
            sourceCall?.followUpDueDate = nil
            let actorEmail = AppIdentity.currentEmail
            ServiceCallActivity.record(
                for: approvedWorkCall,
                action: "Approved estimate scheduled",
                detail: "Created unassigned \(workType.displayName.lowercased()) work from approved estimate \(String(estimate.id.uuidString.prefix(8)).uppercased()) for \(estimate.amount.formatted(.currency(code: "USD"))).",
                actorEmail: actorEmail,
                in: modelContext
            )
            if let sourceCall, sourceCall.id != approvedWorkCall.id {
                ServiceCallActivity.record(
                    for: sourceCall,
                    action: "Approved work scheduled",
                    detail: "Created work order \(String(approvedWorkCall.id.uuidString.prefix(8)).uppercased()) for \(scheduledDate.formatted(date: .abbreviated, time: .shortened)).",
                    actorEmail: actorEmail,
                    in: modelContext
                )
            }
            try ServiceCallCalendarOutbox.save(approvedWorkCall) { try modelContext.save() }
            selectedEstimateForScheduling = nil
            approvedWorkMessage = nil
            publishToGoogleCalendar(approvedWorkCall)
            selectedDate = Calendar.current.startOfDay(for: approvedWorkCall.scheduledDate)
            navigationPath.append(approvedWorkCall)
            return true
        } catch {
            modelContext.rollback()
            approvedWorkMessage = "Could not schedule approved work: \(error.localizedDescription)"
            return false
        }
    }

    private func publishToGoogleCalendar(_ call: ServiceCall) {
        do { try modelContext.save() }
        catch {
            googleAuth.calendarSyncMessage = "Appointment changes could not be saved. No Google update was sent."
            return
        }
        let signedInEmail = AppIdentity.currentEmail
        GoogleCalendarScheduleSync.exportImmediately(
            call: call,
            auth: googleAuth,
            modelContext: modelContext,
            signedInEmail: signedInEmail,
            isAdminUser: isAdminUser
        )
    }

    private func moveCallFromDispatchBoard(
        _ callID: UUID,
        _ targetDay: Date,
        overrideReason: String? = nil
    ) -> DispatchBoardMoveResult {
        guard canManageDispatch else {
            return .rejected("Your business account cannot change the dispatch schedule.")
        }
        guard let call = callsForSignedInUser.first(where: { $0.id == callID }) else {
            return .rejected("That job is no longer available in your schedule.")
        }
        guard DispatchBoardScheduling.canMove(call) else {
            return .rejected("Completed and cancelled jobs cannot be moved from the dispatch board.")
        }
        // Do Not Service restrictions are keyed by customer. Until the customer
        // syncs they cannot be checked, so the move is refused, not assumed safe.
        guard let customer = call.customer else {
            return .rejected("This job's customer is still syncing. Move it after sync completes.")
        }
        if let blocker = CustomerOperationalAlertPolicy.schedulingBlocker(
            customerID: customer.id,
            serviceLocationID: call.serviceLocationID,
            in: operationalAlerts
        ) {
            return .rejected(CustomerOperationalAlertPolicy.bookingRestrictionMessage(for: blocker))
        }

        let proposedStart = DispatchBoardScheduling.proposedStart(
            preservingTimeOf: call.scheduledDate,
            on: targetDay
        )
        guard proposedStart != call.scheduledDate else {
            return .unchanged("This job is already scheduled on that day.")
        }
        let conflict = DispatchBoardScheduling.conflictSummary(
            for: call,
            proposedStart: proposedStart,
            serviceCalls: serviceCalls,
            availabilityBlocks: technicianAvailabilityBlocks,
            workShifts: technicianWorkShifts,
            technicians: technicians
        )
        let overrideDecision = DispatchBoardScheduling.conflictOverrideDecision(
            conflictSummary: conflict,
            overrideReason: overrideReason
        )
        switch overrideDecision {
        case .moveNormally:
            break
        case .needsReason(let conflictSummary):
            return .requiresOverride(
                DispatchConflictOverrideRequest(
                    callID: call.id,
                    targetDay: targetDay,
                    proposedStart: proposedStart,
                    conflictSummary: conflictSummary
                )
            )
        case .documented:
            break
        }

        let originalStart = call.scheduledDate
        call.scheduledDate = proposedStart
        let activityAction: String
        let activityDetail: String
        switch overrideDecision {
        case .documented(let conflictSummary, let reason):
            activityAction = "Dispatch conflict overridden"
            activityDetail = "Moved from \(originalStart.formatted(date: .abbreviated, time: .shortened)) to \(proposedStart.formatted(date: .abbreviated, time: .shortened)); appointment time preserved. Conflict: \(conflictSummary) Override reason: \(reason)"
        case .moveNormally, .needsReason:
            activityAction = "Dispatch board rescheduled"
            activityDetail = "Moved from \(originalStart.formatted(date: .abbreviated, time: .shortened)) to \(proposedStart.formatted(date: .abbreviated, time: .shortened)); appointment time preserved."
        }
        let activity = ServiceCallActivity(
            serviceCallID: call.id,
            action: activityAction,
            detail: activityDetail,
            actorEmail: AppIdentity.currentEmail
        )
        modelContext.insert(activity)

        do {
            try ServiceCallCalendarOutbox.save(call) { try modelContext.save() }
        } catch {
            call.scheduledDate = originalStart
            modelContext.delete(activity)
            try? modelContext.save()
            return .rejected("The schedule could not be saved: \(error.localizedDescription)")
        }

        selectedDate = Calendar.current.startOfDay(for: proposedStart)
        if GoogleCalendarScheduleSync.shouldPublishAfterLocalSave(for: call) {
            GoogleCalendarScheduleSync.markCalendarCallLocallyEdited(call)
            publishToGoogleCalendar(call)
        }
        if case .documented = overrideDecision {
            return .moved("\(displayTitle(for: call)) moved with a documented conflict override.")
        }
        return .moved("\(displayTitle(for: call)) moved to \(proposedStart.formatted(date: .abbreviated, time: .shortened)).")
    }

    private func assign(_ call: ServiceCall, to technician: Technician) {
        assign(call, to: technician, reschedulingTo: nil)
    }

    private func assign(_ call: ServiceCall, to technician: Technician, reschedulingTo newStart: Date?) {
        guard AppAccess.canPerformScheduleMutation(
            .assignTechnician,
            email: AppIdentity.currentEmail,
            users: users
        ) else {
            syncMessage = "Dispatcher or administrator access is required to assign technicians."
            return
        }
        let originalBilling: JobBillingTarget
        do { originalBilling = try JobBillingTarget.capture(call, context: modelContext).1 }
        catch { syncMessage = JobBillingDispatchError.changed.localizedDescription; return }
        let originalTechnician = call.assignedTechnician
        let originalCrew = call.additionalTechnicianIDs
        let originalCalendar = call.googleCalendarID
        let originalStart = call.scheduledDate
        let previousTechnician = originalTechnician?.name
        call.assignedTechnician = technician
        var additionalCrew = call.additionalTechnicianIDs
        additionalCrew.remove(technician.id)
        call.additionalTechnicianIDs = additionalCrew
        let assignmentDetail = previousTechnician.map { "Reassigned from \($0) to \(technician.name)." } ?? "Assigned to \(technician.name)."
        let activity = ServiceCallActivity.record(
            for: call,
            action: newStart == nil ? (previousTechnician == nil ? "Technician assigned" : "Technician reassigned") : "Assignment and schedule updated",
            detail: assignmentDetail + (newStart.map { " Moved from \(originalStart.formatted(date: .abbreviated, time: .shortened)) to \($0.formatted(date: .abbreviated, time: .shortened))." } ?? ""),
            actorEmail: AppIdentity.currentEmail,
            in: modelContext
        )
        // Keep the selected calendar; staff delivery uses invitations rather
        // than guessing write access to the newly assigned person's calendar.
        if let newStart { call.scheduledDate = newStart }
        do {
            try ServiceCallCalendarOutbox.save(call) {
                try JobBillingDispatch.shared.save(call, original: originalBilling, context: modelContext)
            }
        } catch {
            call.assignedTechnician = originalTechnician
            call.additionalTechnicianIDs = originalCrew
            call.googleCalendarID = originalCalendar
            call.scheduledDate = originalStart
            modelContext.delete(activity)
            syncMessage = (error as? JobBillingDispatchError)?.localizedDescription ?? JobBillingDispatchError.save.localizedDescription
            return
        }
        guard GoogleCalendarScheduleSync.shouldPublishAfterLocalSave(for: call) else { return }
        GoogleCalendarScheduleSync.markCalendarCallLocallyEdited(call)
        publishToGoogleCalendar(call)
    }

    private func nextAvailableStart(for technician: Technician, call: ServiceCall) -> Date? {
        TechnicianDispatchAvailability.nextAvailableStart(
            technicianID: technician.id,
            proposedStart: call.scheduledDate,
            duration: call.duration,
            serviceCalls: serviceCalls,
            availabilityBlocks: technicianAvailabilityBlocks,
            workShifts: technicianWorkShifts,
            urgency: call.dispatchUrgency
        )
    }

    private func assignToMeTitle(for call: ServiceCall, technician: Technician) -> String {
        guard let nextStart = nextAvailableStart(for: technician, call: call) else {
            return TechnicianWorkShiftPolicy.hasConfiguredSchedule(
                technicianID: technician.id,
                shifts: technicianWorkShifts
            ) ? "Assign To Me • no scheduled hours" : "Assign To Me"
        }
        guard nextStart > call.scheduledDate else { return "Assign To Me" }
        return "Assign To Me • move to \(nextStart.formatted(date: .omitted, time: .shortened))"
    }

}

struct ScheduleWorkQueueSummary: Equatable, Sendable {
    let queueCount: Int
    let itemCount: Int

    init(itemCounts: [Int]) {
        let visibleCounts = itemCounts.map { max($0, 0) }.filter { $0 > 0 }
        queueCount = visibleCounts.count
        itemCount = visibleCounts.reduce(0, +)
    }

    var detail: String {
        let itemLabel = itemCount == 1 ? "item" : "items"
        let queueLabel = queueCount == 1 ? "queue" : "queues"
        return "\(itemCount) \(itemLabel) • \(queueCount) \(queueLabel)"
    }
}

enum DispatchBoardMoveResult: Equatable {
    case moved(String)
    case unchanged(String)
    case rejected(String)
    case requiresOverride(DispatchConflictOverrideRequest)

    var message: String {
        switch self {
        case .moved(let message), .unchanged(let message), .rejected(let message):
            message
        case .requiresOverride(let request):
            "Move blocked: \(request.conflictSummary)"
        }
    }

    var isSuccess: Bool {
        if case .moved = self { return true }
        return false
    }
}

struct DispatchConflictOverrideRequest: Identifiable, Equatable {
    let callID: UUID
    let targetDay: Date
    let proposedStart: Date
    let conflictSummary: String

    var id: String {
        "\(callID.uuidString)-\(proposedStart.timeIntervalSinceReferenceDate)"
    }
}

enum DispatchConflictOverrideDecision: Equatable {
    case moveNormally
    case needsReason(conflictSummary: String)
    case documented(conflictSummary: String, reason: String)
}

enum DispatchBoardScheduling {
    static let minimumOverrideReasonLength = 10
    static let maximumOverrideReasonLength = 240

    static func startOfWeek(containing date: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: day)
        let offsetFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -offsetFromMonday, to: day) ?? day
    }

    static func daysInWeek(containing date: Date, calendar: Calendar = .current) -> [Date] {
        let start = startOfWeek(containing: date, calendar: calendar)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    static func proposedStart(
        preservingTimeOf currentStart: Date,
        on targetDay: Date,
        calendar: Calendar = .current
    ) -> Date {
        let time = calendar.dateComponents([.hour, .minute, .second], from: currentStart)
        return calendar.date(
            bySettingHour: time.hour ?? 0,
            minute: time.minute ?? 0,
            second: time.second ?? 0,
            of: targetDay
        ) ?? calendar.startOfDay(for: targetDay)
    }

    static func canMove(_ call: ServiceCall) -> Bool {
        // Imported Google events move too; the new time is written back to them.
        return call.status != .completed && call.status != .cancelled
    }

    static func normalizedOverrideReason(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard normalized.count >= minimumOverrideReasonLength else { return nil }
        return String(normalized.prefix(maximumOverrideReasonLength))
    }

    static func conflictOverrideDecision(
        conflictSummary: String?,
        overrideReason: String?
    ) -> DispatchConflictOverrideDecision {
        guard let conflictSummary else { return .moveNormally }
        guard let reason = normalizedOverrideReason(overrideReason) else {
            return .needsReason(conflictSummary: conflictSummary)
        }
        return .documented(conflictSummary: conflictSummary, reason: reason)
    }

    static func conflictSummary(
        for call: ServiceCall,
        proposedStart: Date,
        serviceCalls: [ServiceCall],
        availabilityBlocks: [TechnicianAvailabilityBlock],
        workShifts: [TechnicianWorkShift] = [],
        technicians: [Technician]
    ) -> String? {
        let proposedEnd = proposedStart.addingTimeInterval(max(call.duration, 60))
        var assignedIDs = Set(call.additionalTechnicianIDs)
        if let leadID = call.assignedTechnician?.id {
            assignedIDs.insert(leadID)
        }
        guard !assignedIDs.isEmpty else { return nil }

        for technicianID in assignedIDs {
            let technicianName = technicians.first(where: { $0.id == technicianID })?.name ?? "Assigned technician"
            if let conflictingCall = serviceCalls.first(where: { other in
                guard other.id != call.id,
                      other.status != .cancelled,
                      other.status != .completed,
                      other.includesAssignedTechnician(technicianID) else { return false }
                let otherEnd = other.scheduledDate.addingTimeInterval(max(other.duration, 60))
                return proposedStart < otherEnd && proposedEnd > other.scheduledDate
            }) {
                return "\(technicianName) already has \(conflictingCall.customerDisplayName) at \(conflictingCall.scheduledDate.formatted(date: .omitted, time: .shortened))."
            }
            if let block = availabilityBlocks.first(where: {
                $0.technicianID == technicianID && $0.overlaps(start: proposedStart, end: proposedEnd)
            }) {
                return "\(technicianName) is marked \(block.dispatchLabel.lowercased()) during that time."
            }
            let coverage = TechnicianWorkShiftPolicy.coverage(
                technicianID: technicianID,
                start: proposedStart,
                end: proposedEnd,
                shifts: workShifts,
                allowOnCall: call.dispatchUrgency == .priority || call.dispatchUrgency == .emergency
            )
            if coverage == .offDuty {
                let rawCoverage = TechnicianWorkShiftPolicy.coverage(
                    technicianID: technicianID,
                    start: proposedStart,
                    end: proposedEnd,
                    shifts: workShifts,
                    allowOnCall: true
                )
                if rawCoverage == .onCall && call.dispatchUrgency == .normal {
                    return "\(technicianName) is on call, not in regular hours, during that time."
                }
                return "\(technicianName) is off duty during that time."
            }
        }
        return nil
    }
}

private struct DispatchCapacityDaySelection: Identifiable {
    let day: Date
    let daySnapshot: DispatchDayCapacitySnapshot
    let technicianSnapshots: [DispatchTechnicianCapacitySnapshot]
    let technicianDaySchedules: [DispatchTechnicianDayScheduleSnapshot]
    let serviceCalls: [ServiceCall]

    var id: Date { Calendar.current.startOfDay(for: day) }
}

private struct DispatchWeekBoardView: View {
    @Environment(\.dismiss) private var dismiss

    let calls: [ServiceCall]
    let technicians: [Technician]
    let availabilityBlocks: [TechnicianAvailabilityBlock]
    let workShifts: [TechnicianWorkShift]
    let operationalAlerts: [CustomerOperationalAlert]
    let onMove: (UUID, Date, String?) -> DispatchBoardMoveResult

    @State private var weekAnchor: Date
    @State private var actionMessage: String?
    @State private var lastMoveSucceeded = false
    @State private var editingCall: ServiceCall?
    @State private var capacitySelection: DispatchCapacityDaySelection?
    @State private var pendingConflictOverride: DispatchConflictOverrideRequest?

    init(
        initialDate: Date,
        calls: [ServiceCall],
        technicians: [Technician],
        availabilityBlocks: [TechnicianAvailabilityBlock],
        workShifts: [TechnicianWorkShift],
        operationalAlerts: [CustomerOperationalAlert],
        onMove: @escaping (UUID, Date, String?) -> DispatchBoardMoveResult
    ) {
        self.calls = calls
        self.technicians = technicians
        self.availabilityBlocks = availabilityBlocks
        self.workShifts = workShifts
        self.operationalAlerts = operationalAlerts
        self.onMove = onMove
        _weekAnchor = State(initialValue: DispatchBoardScheduling.startOfWeek(containing: initialDate))
    }

    private var days: [Date] {
        DispatchBoardScheduling.daysInWeek(containing: weekAnchor)
    }

    private var weekTitle: String {
        guard let first = days.first, let last = days.last else { return "Dispatch Week" }
        return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day().year()))"
    }

    private var visibleCalls: [ServiceCall] {
        guard let first = days.first,
              let end = Calendar.current.date(byAdding: .day, value: 7, to: first) else { return [] }
        return calls
            .filter { $0.scheduledDate >= first && $0.scheduledDate < end }
            .sorted { $0.scheduledDate < $1.scheduledDate }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Drag a job to another day. Its time stays the same.", systemImage: "hand.draw")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("Capacity uses recurring regular hours, unavailable time, and scheduled duration. On-call is separate; travel time is not estimated.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Text("\(visibleCalls.count) job\(visibleCalls.count == 1 ? "" : "s")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                if let actionMessage {
                    Label(actionMessage, systemImage: lastMoveSucceeded ? "checkmark.circle.fill" : "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(lastMoveSucceeded ? .green : .orange)
                }

                ScrollView([.horizontal, .vertical]) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(days, id: \.self) { day in
                            dayColumn(day)
                        }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.visible)
            }
            .padding()
            .navigationTitle("Dispatch Week")
            .navigationSubtitle(weekTitle)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        moveWeek(by: -1)
                    } label: {
                        Label("Previous week", systemImage: "chevron.left")
                    }
                    Button("Today") {
                        weekAnchor = DispatchBoardScheduling.startOfWeek(containing: Date())
                    }
                    Button {
                        moveWeek(by: 1)
                    } label: {
                        Label("Next week", systemImage: "chevron.right")
                    }
                }
            }
            .fullScreenCover(item: $editingCall) { call in
                EditServiceCallView(call: call)
                    .tint(Color.brandGold)
            }
            .sheet(item: $capacitySelection) { selection in
                DispatchTechnicianCapacityDetailView(
                    day: selection.day,
                    daySnapshot: selection.daySnapshot,
                    technicianSnapshots: selection.technicianSnapshots,
                    technicianDaySchedules: selection.technicianDaySchedules,
                    serviceCalls: selection.serviceCalls
                )
                .tint(Color.brandGold)
            }
            .sheet(item: $pendingConflictOverride) { request in
                DispatchConflictOverrideSheet(request: request) { reason in
                    pendingConflictOverride = nil
                    performMove(request.callID, to: request.targetDay, overrideReason: reason)
                }
                .tint(Color.brandGold)
            }
        }
    }

    private func calls(on day: Date) -> [ServiceCall] {
        visibleCalls.filter { Calendar.current.isDate($0.scheduledDate, inSameDayAs: day) }
    }

    private func dayColumn(_ day: Date) -> some View {
        let dayCalls = calls(on: day)
        let capacity = DispatchCapacityPolicy.snapshot(
            for: day,
            technicians: technicians,
            serviceCalls: calls,
            availabilityBlocks: availabilityBlocks,
            workShifts: workShifts
        )
        let technicianCapacity = DispatchCapacityPolicy.technicianSnapshots(
            for: day,
            technicians: technicians,
            serviceCalls: calls,
            availabilityBlocks: availabilityBlocks,
            workShifts: workShifts
        )
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.headline)
                    Text(day.formatted(.dateTime.month(.abbreviated).day()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(dayCalls.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            capacitySummary(
                capacity,
                technicians: technicianCapacity,
                for: day
            )

            if dayCalls.isEmpty {
                ContentUnavailableView("Open day", systemImage: "calendar.badge.plus")
                    .frame(maxWidth: .infinity, minHeight: 110)
            } else {
                ForEach(dayCalls) { call in
                    movableCard(call)
                }
            }

            Spacer(minLength: 40)
        }
        .padding(12)
        .frame(width: 190)
        .frame(minHeight: 430, alignment: .topLeading)
        .background(
            Calendar.current.isDateInToday(day) ? Color.brandGold.opacity(0.10) : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Calendar.current.isDateInToday(day) ? Color.brandGold.opacity(0.55) : Color.secondary.opacity(0.14))
        }
        .dropDestination(for: String.self) { values, _ in
            guard let rawID = values.first, let callID = UUID(uuidString: rawID) else { return false }
            performMove(callID, to: day)
            return true
        }
        .accessibilityHint("Drop a job here to keep its appointment time and move it to this day.")
    }

    private func capacitySummary(
        _ snapshot: DispatchDayCapacitySnapshot,
        technicians technicianSnapshots: [DispatchTechnicianCapacitySnapshot],
        for day: Date
    ) -> some View {
        let tint = capacityTint(snapshot.status)
        return Button {
            let technicianDaySchedules = DispatchCapacityPolicy.technicianDaySchedules(
                for: day,
                technicians: technicians,
                serviceCalls: calls,
                availabilityBlocks: availabilityBlocks,
                workShifts: workShifts
            )
            let serviceCallIDs = Set(
                technicianDaySchedules.flatMap(\.appointments).compactMap(\.serviceCallID)
            )
            capacitySelection = DispatchCapacityDaySelection(
                day: day,
                daySnapshot: snapshot,
                technicianSnapshots: technicianSnapshots,
                technicianDaySchedules: technicianDaySchedules,
                serviceCalls: calls.filter { serviceCallIDs.contains($0.id) }
            )
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Label(capacityPrimaryText(snapshot), systemImage: capacitySystemImage(snapshot.status))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .lineLimit(2)
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }

                if snapshot.staffedRegularMinutes > 0 {
                    ProgressView(value: snapshot.regularUtilization)
                        .tint(tint)
                        .accessibilityHidden(true)
                }

                if snapshot.configuredTechnicianCount > 0 {
                    Text("\(compactDuration(snapshot.staffedRegularMinutes)) staffed • \(compactDuration(snapshot.bookedConfiguredMinutes)) booked")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Add recurring technician hours")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if snapshot.onCallCapacityMinutes > 0 {
                    Text("\(compactDuration(snapshot.openOnCallMinutes)) on-call open")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if snapshot.unassignedJobCount > 0 {
                    Text("\(snapshot.unassignedJobCount) unassigned • \(compactDuration(snapshot.unassignedMinutes)) demand")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }

                if snapshot.bookedUnconfiguredMinutes > 0 {
                    Text("\(compactDuration(snapshot.bookedUnconfiguredMinutes)) outside plan")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                } else if snapshot.unconfiguredTechnicianCount > 0 {
                    Text("\(snapshot.unconfiguredTechnicianCount) technician\(snapshot.unconfiguredTechnicianCount == 1 ? "" : "s") unconfigured")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(capacityAccessibilityLabel(snapshot, for: day))
        .accessibilityHint("Open the technician capacity breakdown for \(day.formatted(.dateTime.weekday(.wide))).")
        .accessibilityIdentifier(capacityIdentifier(for: day))
    }

    private func capacityIdentifier(for day: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: day)
        return String(
            format: "DispatchCapacityDate-%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    private func capacityPrimaryText(_ snapshot: DispatchDayCapacitySnapshot) -> String {
        switch snapshot.status {
        case .unconfigured:
            "Hours not configured"
        case .overbooked:
            "\(compactDuration(snapshot.overbookedMinutes)) over plan"
        case .full where snapshot.staffedRegularMinutes == 0:
            "No regular hours"
        case .full:
            "Fully booked"
        case .tight:
            "\(compactDuration(snapshot.openRegularMinutes)) open • tight"
        case .available:
            "\(compactDuration(snapshot.openRegularMinutes)) open"
        }
    }

    private func capacityAccessibilityLabel(_ snapshot: DispatchDayCapacitySnapshot, for day: Date) -> String {
        var parts = [
            "\(day.formatted(.dateTime.weekday(.wide))) capacity",
            capacityAccessibilityPrimaryText(snapshot)
        ]
        if snapshot.configuredTechnicianCount > 0 {
            parts.append("\(spokenDuration(snapshot.staffedRegularMinutes)) staffed")
            parts.append("\(spokenDuration(snapshot.bookedConfiguredMinutes)) booked")
        } else {
            parts.append("Add recurring technician hours")
        }
        if snapshot.onCallCapacityMinutes > 0 {
            parts.append("\(spokenDuration(snapshot.openOnCallMinutes)) of \(spokenDuration(snapshot.onCallCapacityMinutes)) on-call reserve open")
        }
        if snapshot.unassignedJobCount > 0 {
            parts.append("\(snapshot.unassignedJobCount) unassigned job\(snapshot.unassignedJobCount == 1 ? "" : "s"), \(spokenDuration(snapshot.unassignedMinutes)) demand")
        }
        if snapshot.bookedUnconfiguredMinutes > 0 {
            parts.append("\(spokenDuration(snapshot.bookedUnconfiguredMinutes)) booked outside configured hours")
        } else if snapshot.unconfiguredTechnicianCount > 0 {
            parts.append("\(snapshot.unconfiguredTechnicianCount) technician\(snapshot.unconfiguredTechnicianCount == 1 ? "" : "s") unconfigured")
        }
        return parts.joined(separator: ". ")
    }

    private func capacityAccessibilityPrimaryText(_ snapshot: DispatchDayCapacitySnapshot) -> String {
        switch snapshot.status {
        case .unconfigured:
            "Hours not configured"
        case .overbooked:
            "\(spokenDuration(snapshot.overbookedMinutes)) over plan"
        case .full where snapshot.staffedRegularMinutes == 0:
            "No regular hours"
        case .full:
            "Fully booked"
        case .tight:
            "\(spokenDuration(snapshot.openRegularMinutes)) open, tight"
        case .available:
            "\(spokenDuration(snapshot.openRegularMinutes)) open"
        }
    }

    private func compactDuration(_ minutes: Int) -> String {
        let safeMinutes = max(minutes, 0)
        let hours = safeMinutes / 60
        let remainder = safeMinutes % 60
        if hours == 0 { return "\(remainder)m" }
        if remainder == 0 { return "\(hours)h" }
        return "\(hours)h \(remainder)m"
    }

    private func spokenDuration(_ minutes: Int) -> String {
        let safeMinutes = max(minutes, 0)
        let hours = safeMinutes / 60
        let remainder = safeMinutes % 60
        var parts: [String] = []
        if hours > 0 {
            parts.append("\(hours) hour\(hours == 1 ? "" : "s")")
        }
        if remainder > 0 || parts.isEmpty {
            parts.append("\(remainder) minute\(remainder == 1 ? "" : "s")")
        }
        return parts.joined(separator: " ")
    }

    private func capacityTint(_ status: DispatchDayCapacityStatus) -> Color {
        switch status {
        case .unconfigured: .secondary
        case .available: .green
        case .tight, .full: .orange
        case .overbooked: .red
        }
    }

    private func capacitySystemImage(_ status: DispatchDayCapacityStatus) -> String {
        switch status {
        case .unconfigured: "questionmark.circle"
        case .available: "checkmark.circle.fill"
        case .tight: "exclamationmark.circle.fill"
        case .full: "calendar.badge.exclamationmark"
        case .overbooked: "exclamationmark.triangle.fill"
        }
    }

    @ViewBuilder
    private func movableCard(_ call: ServiceCall) -> some View {
        let card = dispatchCard(call)
        if DispatchBoardScheduling.canMove(call) {
            card.draggable(call.id.uuidString) {
                dispatchCard(call)
                    .frame(width: 170)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                editingCall = call
            }
            .accessibilityAction(named: "Open job") {
                editingCall = call
            }
            .accessibilityIdentifier("DispatchJobCard-\(call.id.uuidString)")
        } else {
            card
                .opacity(0.65)
                .contentShape(Rectangle())
                .onTapGesture {
                    editingCall = call
                }
                .accessibilityAction(named: "Open job") {
                    editingCall = call
                }
                .accessibilityIdentifier("DispatchJobCard-\(call.id.uuidString)")
        }
    }

    private func dispatchCard(_ call: ServiceCall) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    let eventTitle = call.eventTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Text(eventTitle.isEmpty ? call.customerDisplayName : eventTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(call.scheduledDate.formatted(date: .omitted, time: .shortened))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.brandGold)
                }
                Spacer()
                moveMenu(for: call)
            }
            Text(call.customerDisplayName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let customerID = call.customer?.id,
               let alert = CustomerOperationalAlertPolicy.activeAlerts(
                customerID: customerID,
                serviceLocationID: call.serviceLocationID,
                in: operationalAlerts
            ).first {
                Label(
                    alert.blocksNewScheduling ? "Do Not Service" : alert.title,
                    systemImage: alert.kind.systemImage
                )
                .font(.caption2.weight(.semibold))
                .foregroundStyle(alert.blocksNewScheduling ? .red : .orange)
                .lineLimit(1)
            }
            Label(call.assignedTechnician?.name ?? "Unassigned", systemImage: call.assignedTechnician == nil ? "person.slash" : "person.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(call.type.displayName)
                Text("•")
                Text(call.status.rawValue.capitalized)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(call.dispatchUrgency == .normal ? Color.secondary.opacity(0.12) : Color.orange.opacity(0.55))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(call.customerDisplayName), \(call.scheduledDate.formatted(date: .abbreviated, time: .shortened)), \(call.assignedTechnician?.name ?? "unassigned")")
    }

    @ViewBuilder
    private func moveMenu(for call: ServiceCall) -> some View {
        if DispatchBoardScheduling.canMove(call) {
            Menu {
                Button {
                    editingCall = call
                } label: {
                    Label("Open Job", systemImage: "square.and.pencil")
                }
                Divider()
                ForEach(days, id: \.self) { day in
                    Button(day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) {
                        performMove(call.id, to: day)
                    }
                    .disabled(Calendar.current.isDate(call.scheduledDate, inSameDayAs: day))
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 28, height: 28)
            }
            .accessibilityLabel("Move \(call.customerDisplayName)")
        } else {
            Menu {
                Button {
                    editingCall = call
                } label: {
                    Label("Open Job", systemImage: "square.and.pencil")
                }
            } label: {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("Open locked job")
        }
    }

    private func performMove(_ callID: UUID, to day: Date, overrideReason: String? = nil) {
        let result = onMove(callID, day, overrideReason)
        actionMessage = result.message
        lastMoveSucceeded = result.isSuccess
        if case .requiresOverride(let request) = result {
            pendingConflictOverride = request
        }
    }

    private func moveWeek(by offset: Int) {
        guard let next = Calendar.current.date(byAdding: .day, value: offset * 7, to: weekAnchor) else { return }
        weekAnchor = next
        actionMessage = nil
    }
}

private struct DispatchTechnicianCapacityDetailView: View {
    @Environment(\.dismiss) private var dismiss

    let day: Date
    let daySnapshot: DispatchDayCapacitySnapshot
    let technicianSnapshots: [DispatchTechnicianCapacitySnapshot]
    let technicianDaySchedules: [DispatchTechnicianDayScheduleSnapshot]
    let serviceCalls: [ServiceCall]

    private var sortedTechnicians: [DispatchTechnicianCapacitySnapshot] {
        technicianSnapshots.sorted { lhs, rhs in
            let leftRank = attentionRank(lhs)
            let rightRank = attentionRank(rhs)
            if leftRank != rightRank { return leftRank < rightRank }
            return lhs.technicianName.localizedCaseInsensitiveCompare(rhs.technicianName) == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Day summary") {
                    daySummary
                }

                Section("Technicians") {
                    if sortedTechnicians.isEmpty {
                        ContentUnavailableView(
                            "No assignable technicians",
                            systemImage: "person.2.slash",
                            description: Text("Add an active technician before planning team capacity.")
                        )
                    } else {
                        ForEach(sortedTechnicians) { snapshot in
                            if let schedule = technicianDaySchedules.first(where: {
                                $0.technicianID == snapshot.technicianID
                            }) {
                                NavigationLink {
                                    DispatchTechnicianDayScheduleView(
                                        day: day,
                                        capacitySnapshot: snapshot,
                                        scheduleSnapshot: schedule,
                                        serviceCalls: serviceCalls
                                    )
                                } label: {
                                    technicianRow(snapshot)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(technicianAccessibilityLabel(snapshot))
                                .accessibilityHint("Shows this technician's appointments and availability for the day.")
                                .accessibilityIdentifier("DispatchTechnicianCapacity-\(snapshot.technicianID.uuidString)")
                            } else {
                                technicianRow(snapshot)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Team Capacity")
            .navigationSubtitle(day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year()))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("DispatchCapacityDetailDone")
                }
            }
        }
        // Route awareness and the complete appointment list are core dispatch
        // work, so this task opens at a usable height instead of hiding the
        // second half of the technician day behind a collapsed sheet.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("DispatchCapacityDetail")
    }

    private var daySummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(dayStatusText, systemImage: statusSystemImage(daySnapshot.status))
                .font(.headline)
                .foregroundStyle(statusTint(daySnapshot.status))

            if daySnapshot.configuredTechnicianCount > 0 {
                Text("\(compactDuration(daySnapshot.staffedRegularMinutes)) staffed • \(compactDuration(daySnapshot.bookedConfiguredMinutes)) booked • \(compactDuration(daySnapshot.openRegularMinutes)) open")
                    .font(.subheadline)
            } else {
                Text("Recurring technician hours are not configured.")
                    .font(.subheadline)
            }

            if daySnapshot.onCallCapacityMinutes > 0 {
                Text("\(compactDuration(daySnapshot.openOnCallMinutes)) of \(compactDuration(daySnapshot.onCallCapacityMinutes)) on-call reserve open")
                    .font(.subheadline)
            }

            if daySnapshot.unassignedJobCount > 0 {
                Label(
                    "\(daySnapshot.unassignedJobCount) unassigned • \(compactDuration(daySnapshot.unassignedMinutes)) demand",
                    systemImage: "person.crop.circle.badge.questionmark"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.orange)
            }

            if daySnapshot.bookedUnconfiguredMinutes > 0 {
                Label(
                    "\(compactDuration(daySnapshot.bookedUnconfiguredMinutes)) booked outside configured plans",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.orange)
            }

            Text("Regular hours are reduced by unavailable time. On-call remains separate, and travel time is not estimated.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func technicianRow(_ snapshot: DispatchTechnicianCapacitySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(displayName(snapshot.technicianName))
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Label(technicianStatusText(snapshot), systemImage: statusSystemImage(snapshot.status))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusTint(snapshot.status))
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
            }

            if snapshot.isConfigured {
                Text("\(compactDuration(snapshot.staffedRegularMinutes)) staffed • \(compactDuration(snapshot.bookedMinutes)) booked • \(compactDuration(snapshot.openRegularMinutes)) open")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("Add recurring hours before relying on this technician for capacity.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if snapshot.onCallCapacityMinutes > 0 {
                Text("\(compactDuration(snapshot.openOnCallMinutes)) of \(compactDuration(snapshot.onCallCapacityMinutes)) on-call open")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if snapshot.unavailableMinutes > 0 {
                Text("\(compactDuration(snapshot.unavailableMinutes)) unavailable during planned hours")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if snapshot.overbookedMinutes > 0 {
                Text("\(compactDuration(snapshot.overbookedMinutes)) outside plan or overlapping")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 4)
    }

    private var dayStatusText: String {
        switch daySnapshot.status {
        case .unconfigured: "Hours not configured"
        case .overbooked: "\(compactDuration(daySnapshot.overbookedMinutes)) over plan"
        case .full where daySnapshot.staffedRegularMinutes == 0: "No regular hours"
        case .full: "Fully booked"
        case .tight: "\(compactDuration(daySnapshot.openRegularMinutes)) open • tight"
        case .available: "\(compactDuration(daySnapshot.openRegularMinutes)) open"
        }
    }

    private func technicianStatusText(_ snapshot: DispatchTechnicianCapacitySnapshot) -> String {
        switch snapshot.status {
        case .unconfigured:
            "Hours not configured"
        case .overbooked:
            "\(compactDuration(snapshot.overbookedMinutes)) outside plan"
        case .full where snapshot.staffedRegularMinutes == 0 && snapshot.onCallCapacityMinutes > 0:
            "On-call only"
        case .full where snapshot.staffedRegularMinutes == 0:
            "Not scheduled"
        case .full:
            "Fully booked"
        case .tight:
            "\(compactDuration(snapshot.openRegularMinutes)) open • tight"
        case .available:
            "\(compactDuration(snapshot.openRegularMinutes)) open"
        }
    }

    private func attentionRank(_ snapshot: DispatchTechnicianCapacitySnapshot) -> Int {
        if snapshot.overbookedMinutes > 0 { return 0 }
        if !snapshot.isConfigured && snapshot.bookedMinutes > 0 { return 1 }
        switch snapshot.status {
        case .full: return 2
        case .tight: return 3
        case .available: return 4
        case .unconfigured: return 5
        case .overbooked: return 0
        }
    }

    private func displayName(_ rawValue: String) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Unnamed technician" : trimmed
    }

    private func technicianAccessibilityLabel(_ snapshot: DispatchTechnicianCapacitySnapshot) -> String {
        var parts = [displayName(snapshot.technicianName), technicianStatusText(snapshot)]
        if snapshot.isConfigured {
            parts.append("\(spokenDuration(snapshot.staffedRegularMinutes)) staffed")
            parts.append("\(spokenDuration(snapshot.bookedMinutes)) booked")
            parts.append("\(spokenDuration(snapshot.openRegularMinutes)) open")
        } else {
            parts.append("Add recurring hours before relying on this technician for capacity")
        }
        if snapshot.onCallCapacityMinutes > 0 {
            parts.append("\(spokenDuration(snapshot.openOnCallMinutes)) of \(spokenDuration(snapshot.onCallCapacityMinutes)) on-call open")
        }
        if snapshot.unavailableMinutes > 0 {
            parts.append("\(spokenDuration(snapshot.unavailableMinutes)) unavailable during planned hours")
        }
        if snapshot.overbookedMinutes > 0 {
            parts.append("\(spokenDuration(snapshot.overbookedMinutes)) outside plan or overlapping")
        }
        return parts.joined(separator: ", ")
    }

    private func compactDuration(_ minutes: Int) -> String {
        let safeMinutes = max(minutes, 0)
        let hours = safeMinutes / 60
        let remainder = safeMinutes % 60
        if hours == 0 { return "\(remainder)m" }
        if remainder == 0 { return "\(hours)h" }
        return "\(hours)h \(remainder)m"
    }

    private func spokenDuration(_ minutes: Int) -> String {
        let safeMinutes = max(minutes, 0)
        let hours = safeMinutes / 60
        let remainder = safeMinutes % 60
        var parts: [String] = []
        if hours > 0 {
            parts.append("\(hours) hour\(hours == 1 ? "" : "s")")
        }
        if remainder > 0 || parts.isEmpty {
            parts.append("\(remainder) minute\(remainder == 1 ? "" : "s")")
        }
        return parts.joined(separator: " ")
    }

    private func statusTint(_ status: DispatchDayCapacityStatus) -> Color {
        switch status {
        case .unconfigured: .secondary
        case .available: .green
        case .tight, .full: .orange
        case .overbooked: .red
        }
    }

    private func statusSystemImage(_ status: DispatchDayCapacityStatus) -> String {
        switch status {
        case .unconfigured: "questionmark.circle"
        case .available: "checkmark.circle.fill"
        case .tight: "exclamationmark.circle.fill"
        case .full: "calendar.badge.exclamationmark"
        case .overbooked: "exclamationmark.triangle.fill"
        }
    }
}

private enum TechnicianRouteEstimateState: Equatable {
    case idle
    case loading
    case estimate(AppleMapsTravelEstimate)
    case failed
}

/// Compact route awareness shared by dispatch and the signed-in field
/// technician. Callers must pass only the appointments already authorized for
/// that surface; this view never queries broader schedule data itself.
private struct TechnicianTravelDisclosure: View {
    static let footerText = "Optional Apple Maps estimates require a connection and account for expected traffic. They are informational only and never change appointments, capacity, or promised arrival windows."

    let calls: [ServiceCall]
    let accessibilityPrefix: String

    @State private var isExpanded = false
    @State private var estimateStates: [String: TechnicianRouteEstimateState] = [:]
    @State private var activeLegID: String?
    @State private var activeEstimator: AppleMapsTravelEstimator?

    private var routeLegs: [TechnicianRouteLegSnapshot] {
        TechnicianRoutePolicy.appointmentTravelLegs(from: calls)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Text(Self.footerText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
            ForEach(routeLegs) { leg in
                routeLegRow(leg)
                if leg.id != routeLegs.last?.id {
                    Divider()
                }
            }
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Travel between appointments")
                        .font(.headline)
                    Text("\(routeLegs.count) scheduled \(routeLegs.count == 1 ? "leg" : "legs")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "car")
                    .foregroundStyle(Color.brandGold)
            }
            .accessibilityHint("Expands optional Apple Maps estimates between adjacent appointments.")
        }
        .onChange(of: isExpanded) { _, expanded in
            if !expanded {
                cancelActiveEstimate()
            }
        }
        .onDisappear {
            cancelActiveEstimate()
        }
    }

    private func routeLegRow(_ leg: TechnicianRouteLegSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(leg.originTitle) → \(leg.destinationTitle)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(scheduledGapDescription(leg.scheduledGapMinutes))
                    .font(.caption)
                    .foregroundStyle(leg.scheduledGapMinutes < 0 ? .orange : .secondary)
            }

            routeEstimateContent(for: leg)
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func routeEstimateContent(for leg: TechnicianRouteLegSnapshot) -> some View {
        switch leg.readiness {
        case .sameAddress:
            Label("Same service address", systemImage: "mappin.and.ellipse")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .missingOriginAddress:
            missingAddressLabel("Add the first appointment's service address to estimate this drive.")
        case .missingDestinationAddress:
            missingAddressLabel("Add the next appointment's service address to estimate this drive.")
        case .missingBothAddresses:
            missingAddressLabel("Add both service addresses to estimate this drive.")
        case .ready:
            switch estimateStates[leg.id] ?? .idle {
            case .idle:
                routeActions(for: leg, estimateButtonTitle: "Estimate drive")
            case .loading:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Estimating with Apple Maps…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Cancel") {
                        cancelActiveEstimate()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("\(accessibilityPrefix)TechnicianRouteCancel-\(leg.id)")
                }
            case let .estimate(estimate):
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        "\(travelDurationDescription(estimate.expectedTravelTime)) • \(distanceDescription(estimate.distanceMeters))",
                        systemImage: "car.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    Text(routeFitDescription(estimate: estimate, scheduledGapMinutes: leg.scheduledGapMinutes))
                        .font(.caption)
                        .foregroundStyle(routeFitTint(estimate: estimate, scheduledGapMinutes: leg.scheduledGapMinutes))
                    routeActions(for: leg, estimateButtonTitle: "Refresh")
                }
            case .failed:
                VStack(alignment: .leading, spacing: 6) {
                    Label("Estimate unavailable. Schedule remains available offline.", systemImage: "wifi.slash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    routeActions(for: leg, estimateButtonTitle: "Retry")
                }
            }
        }
    }

    private func missingAddressLabel(_ message: String) -> some View {
        Label(message, systemImage: "mappin.slash")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func routeActions(
        for leg: TechnicianRouteLegSnapshot,
        estimateButtonTitle: String
    ) -> some View {
        HStack(spacing: 8) {
            Button {
                requestEstimate(for: leg)
            } label: {
                Label(estimateButtonTitle, systemImage: "clock.arrow.circlepath")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(Color.brandGold)
            .accessibilityIdentifier("\(accessibilityPrefix)TechnicianRouteEstimate-\(leg.id)")
            .accessibilityHint("Requests one traffic-aware estimate from Apple Maps. This does not change the schedule.")

            if let routeURL = AppleMapsDirections.routeURL(
                sourceAddress: leg.originAddress,
                destinationAddress: leg.destinationAddress
            ) {
                Link(destination: routeURL) {
                    Label("Open in Maps", systemImage: "map")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("\(accessibilityPrefix)TechnicianRouteOpenMaps-\(leg.id)")
                .accessibilityHint("Opens driving directions between these two service addresses.")
            }
        }
    }

    private func requestEstimate(for leg: TechnicianRouteLegSnapshot) {
        guard leg.readiness == .ready,
              let originAddress = leg.originAddress,
              let destinationAddress = leg.destinationAddress else { return }

        if let activeLegID, activeLegID != leg.id {
            estimateStates[activeLegID] = .idle
        }
        activeEstimator?.cancel()

        let estimator = AppleMapsTravelEstimator()
        activeEstimator = estimator
        activeLegID = leg.id
        estimateStates[leg.id] = .loading

        estimator.estimate(
            originAddress: originAddress,
            destinationAddress: destinationAddress,
            plannedDepartureDate: leg.plannedDepartureDate
        ) { result in
            guard activeLegID == leg.id, activeEstimator === estimator else { return }
            switch result {
            case let .success(estimate):
                estimateStates[leg.id] = .estimate(estimate)
            case .failure:
                estimateStates[leg.id] = .failed
            }
            activeLegID = nil
            activeEstimator = nil
        }
    }

    private func cancelActiveEstimate() {
        activeEstimator?.cancel()
        if let activeLegID {
            estimateStates[activeLegID] = .idle
        }
        activeLegID = nil
        activeEstimator = nil
    }

    private func scheduledGapDescription(_ minutes: Int) -> String {
        switch minutes {
        case let value where value > 0:
            return "\(compactDuration(value)) scheduled gap"
        case 0:
            return "No scheduled gap"
        default:
            return "\(compactDuration(abs(minutes))) appointment overlap"
        }
    }

    private func travelDurationDescription(_ duration: TimeInterval) -> String {
        let minutes = max(Int(ceil(duration / 60)), 1)
        return minutes == 1 ? "1 min" : "\(minutes) min"
    }

    private func distanceDescription(_ distanceMeters: Double) -> String {
        let miles = max(distanceMeters, 0) / 1_609.344
        if miles < 10 {
            return String(format: "%.1f mi", miles)
        }
        return String(format: "%.0f mi", miles)
    }

    private func routeFitDescription(
        estimate: AppleMapsTravelEstimate,
        scheduledGapMinutes: Int
    ) -> String {
        let travelMinutes = max(Int(ceil(estimate.expectedTravelTime / 60)), 1)
        guard scheduledGapMinutes > 0 else {
            return "No drive time is reserved between these appointments."
        }
        let difference = scheduledGapMinutes - travelMinutes
        if difference < 0 {
            return "Estimate exceeds the scheduled gap by \(compactDuration(abs(difference)))."
        }
        return "\(compactDuration(difference)) remains in the scheduled gap."
    }

    private func routeFitTint(
        estimate: AppleMapsTravelEstimate,
        scheduledGapMinutes: Int
    ) -> Color {
        let travelMinutes = max(Int(ceil(estimate.expectedTravelTime / 60)), 1)
        return scheduledGapMinutes >= travelMinutes ? .secondary : .orange
    }

    private func compactDuration(_ minutes: Int) -> String {
        let hours = minutes / 60
        let remainder = minutes % 60
        var parts: [String] = []
        if hours > 0 {
            parts.append("\(hours)h")
        }
        if remainder > 0 || parts.isEmpty {
            parts.append("\(remainder)m")
        }
        return parts.joined(separator: " ")
    }
}

private struct DispatchTechnicianDayScheduleView: View {
    let day: Date
    let capacitySnapshot: DispatchTechnicianCapacitySnapshot
    let scheduleSnapshot: DispatchTechnicianDayScheduleSnapshot
    let serviceCalls: [ServiceCall]

    @State private var editingCall: ServiceCall?

    private var availabilityEntries: [DispatchTechnicianDayScheduleEntry] {
        scheduleSnapshot.entries.filter { $0.kind != .appointment }
    }

    private var routeCalls: [ServiceCall] {
        scheduleSnapshot.appointments.compactMap(serviceCall(for:))
    }

    var body: some View {
        List {
            Section("Capacity") {
                capacitySummary
            }

            Section("Appointments") {
                if scheduleSnapshot.appointments.isEmpty {
                    Label("No assigned appointments", systemImage: "calendar.badge.checkmark")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(scheduleSnapshot.appointments) { entry in
                        if let call = serviceCall(for: entry) {
                            Button {
                                editingCall = call
                            } label: {
                                appointmentRow(entry)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("DispatchTechnicianDayJob-\(call.id.uuidString)")
                        } else {
                            appointmentRow(entry)
                        }
                    }
                }
            }

            if routeCalls.count > 1 {
                Section {
                    TechnicianTravelDisclosure(
                        calls: routeCalls,
                        accessibilityPrefix: "Dispatch"
                    )
                }
            }

            Section {
                if availabilityEntries.isEmpty {
                    Label("No hours or unavailable periods", systemImage: "calendar.badge.exclamationmark")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(availabilityEntries) { entry in
                        availabilityRow(entry)
                    }
                }
            } header: {
                Text("Hours & availability")
            } footer: {
                Text("Read-only from synchronized schedule records already on this device. Private availability notes are hidden, and the schedule remains available without a route estimate.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Technician Day")
        .navigationSubtitle("\(displayName(scheduleSnapshot.technicianName)) • \(day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))")
        .fullScreenCover(item: $editingCall) { call in
            EditServiceCallView(call: call)
                .tint(Color.brandGold)
        }
        .accessibilityIdentifier("DispatchTechnicianDaySchedule")
    }

    private var capacitySummary: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(capacityStatusText, systemImage: capacityStatusSystemImage)
                .font(.headline)
                .foregroundStyle(capacityStatusTint)

            if capacitySnapshot.isConfigured {
                Text("\(compactDuration(capacitySnapshot.staffedRegularMinutes)) staffed • \(compactDuration(capacitySnapshot.bookedMinutes)) booked • \(compactDuration(capacitySnapshot.openRegularMinutes)) open")
                    .font(.subheadline)
            } else {
                Text("Recurring hours are not configured for this technician.")
                    .font(.subheadline)
            }

            if capacitySnapshot.onCallCapacityMinutes > 0 {
                Text("\(compactDuration(capacitySnapshot.openOnCallMinutes)) of \(compactDuration(capacitySnapshot.onCallCapacityMinutes)) on-call reserve open")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private func appointmentRow(_ entry: DispatchTechnicianDayScheduleEntry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: entry.isOutsidePlan ? "exclamationmark.triangle.fill" : "calendar")
                .frame(width: 22)
                .foregroundStyle(entry.isOutsidePlan ? .orange : Color.brandGold)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Text(timeRange(entry))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if let detail = entry.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if entry.isOutsidePlan {
                    Text("Outside configured hours or overlaps another appointment")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(appointmentAccessibilityLabel(entry))
        .accessibilityHint(entry.serviceCallID == nil ? "" : "Opens this job.")
    }

    private func availabilityRow(_ entry: DispatchTechnicianDayScheduleEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: availabilitySystemImage(entry.kind))
                .frame(width: 22)
                .foregroundStyle(availabilityTint(entry.kind))
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(.headline)
                Text(timeRange(entry))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.title), \(timeRange(entry))")
    }

    private var capacityStatusText: String {
        switch capacitySnapshot.status {
        case .unconfigured: "Hours not configured"
        case .overbooked: "\(compactDuration(capacitySnapshot.overbookedMinutes)) outside plan"
        case .full where capacitySnapshot.staffedRegularMinutes == 0 && capacitySnapshot.onCallCapacityMinutes > 0:
            "On-call only"
        case .full where capacitySnapshot.staffedRegularMinutes == 0: "Not scheduled"
        case .full: "Fully booked"
        case .tight: "\(compactDuration(capacitySnapshot.openRegularMinutes)) open • tight"
        case .available: "\(compactDuration(capacitySnapshot.openRegularMinutes)) open"
        }
    }

    private var capacityStatusSystemImage: String {
        switch capacitySnapshot.status {
        case .unconfigured: "questionmark.circle"
        case .available: "checkmark.circle.fill"
        case .tight: "exclamationmark.circle.fill"
        case .full: "calendar.badge.exclamationmark"
        case .overbooked: "exclamationmark.triangle.fill"
        }
    }

    private var capacityStatusTint: Color {
        switch capacitySnapshot.status {
        case .unconfigured: .secondary
        case .available: .green
        case .tight, .full: .orange
        case .overbooked: .red
        }
    }

    private func serviceCall(for entry: DispatchTechnicianDayScheduleEntry) -> ServiceCall? {
        guard let serviceCallID = entry.serviceCallID else { return nil }
        return serviceCalls.first { $0.id == serviceCallID }
    }

    private func timeRange(_ entry: DispatchTechnicianDayScheduleEntry) -> String {
        "\(entry.startsAt.formatted(date: .omitted, time: .shortened))–\(entry.endsAt.formatted(date: .omitted, time: .shortened))"
    }

    private func displayName(_ rawValue: String) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Unnamed technician" : trimmed
    }

    private func appointmentAccessibilityLabel(_ entry: DispatchTechnicianDayScheduleEntry) -> String {
        var parts = [entry.title, timeRange(entry)]
        if let detail = entry.detail, !detail.isEmpty {
            parts.append(detail)
        }
        if entry.isOutsidePlan {
            parts.append("Outside configured hours or overlaps another appointment")
        }
        return parts.joined(separator: ", ")
    }

    private func availabilitySystemImage(_ kind: DispatchTechnicianDayScheduleEntryKind) -> String {
        switch kind {
        case .regularHours: "clock.fill"
        case .onCallHours: "phone.badge.waveform.fill"
        case .unavailable: "person.crop.circle.badge.xmark"
        case .appointment: "calendar"
        }
    }

    private func availabilityTint(_ kind: DispatchTechnicianDayScheduleEntryKind) -> Color {
        switch kind {
        case .regularHours: .green
        case .onCallHours: .blue
        case .unavailable: .orange
        case .appointment: Color.brandGold
        }
    }

    private func compactDuration(_ minutes: Int) -> String {
        let safeMinutes = max(minutes, 0)
        let hours = safeMinutes / 60
        let remainder = safeMinutes % 60
        if hours == 0 { return "\(remainder)m" }
        if remainder == 0 { return "\(hours)h" }
        return "\(hours)h \(remainder)m"
    }
}

private struct DispatchConflictOverrideSheet: View {
    @Environment(\.dismiss) private var dismiss

    let request: DispatchConflictOverrideRequest
    let onConfirm: (String) -> Void

    @State private var reason = ""

    private var normalizedReason: String? {
        DispatchBoardScheduling.normalizedOverrideReason(reason)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Scheduling Conflict") {
                    Label(request.conflictSummary, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    LabeledContent("Proposed start") {
                        Text(request.proposedStart.formatted(date: .abbreviated, time: .shortened))
                    }
                }

                Section("Required Reason") {
                    TextEditor(text: $reason)
                        .frame(minHeight: 92)
                        .accessibilityLabel("Conflict override reason")
                        .accessibilityIdentifier("DispatchConflictOverrideReason")
                    Text("Explain the operational reason for accepting this conflict. The signed-in dispatcher, time, conflict, and reason are retained in the job history.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Label(
                        "Completed, cancelled, and Google-owned events remain locked and cannot use this override.",
                        systemImage: "lock.shield"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Override Conflict")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Override Move") {
                        guard let normalizedReason else { return }
                        onConfirm(normalizedReason)
                        dismiss()
                    }
                    .disabled(normalizedReason == nil)
                    .accessibilityIdentifier("ConfirmDispatchConflictOverride")
                }
            }
            .interactiveDismissDisabled(!reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .presentationDetents([.medium, .large])
    }
}

private struct NewServiceRequestView: View {
    @Environment(\.dismiss) private var dismiss

    let onSave: (ServiceRequest) -> Void
    @State private var customerName = ""
    @State private var phone = ""
    @State private var email = ""
    @State private var address = ""
    @State private var serviceType: ServiceCallType = .service
    @State private var urgency: ServiceRequestUrgency = .normal
    @State private var source: ServiceRequestSource = .phone
    @State private var sourceDetail = ""
    @State private var summary = ""
    @State private var includesPreferredDate = false
    @State private var preferredDate = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section("Customer") {
                    TextField("Customer name", text: $customerName)
                    TextField("Phone", text: $phone)
                        .keyboardType(.phonePad)
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                    TextField("Service address", text: $address, axis: .vertical)
                        .lineLimit(2...3)
                }

                Section("Request") {
                    Picker("Lead source", selection: $source) {
                        ForEach(ServiceRequestSource.allCases) { source in
                            Text(source.displayName).tag(source)
                        }
                    }
                    .accessibilityIdentifier("NewServiceRequestSource")
                    if source.requiresDetail {
                        TextField("Source detail", text: $sourceDetail)
                            .accessibilityIdentifier("NewServiceRequestSourceDetail")
                    }
                    Picker("Requested work", selection: $serviceType) {
                        ForEach(ServiceCallType.allCases, id: \.rawValue) { type in
                            Text(type.displayName).tag(type)
                        }
                    }
                    Picker("Urgency", selection: $urgency) {
                        ForEach(ServiceRequestUrgency.allCases) { urgency in
                            Text(urgency.displayName).tag(urgency)
                        }
                    }
                    TextField("What does the customer need?", text: $summary, axis: .vertical)
                        .lineLimit(3...6)
                    Toggle("Customer gave a preferred time", isOn: $includesPreferredDate)
                    if includesPreferredDate {
                        DatePicker("Preferred time", selection: $preferredDate)
                    }
                }

                Text("A request is not an appointment. Dispatch must qualify it and choose Schedule before it becomes a job.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("New Service Request")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(ServiceRequest(
                            customerName: customerName.trimmingCharacters(in: .whitespacesAndNewlines),
                            phone: phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : phone.trimmingCharacters(in: .whitespacesAndNewlines),
                            email: email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : email.trimmingCharacters(in: .whitespacesAndNewlines),
                            address: address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : address.trimmingCharacters(in: .whitespacesAndNewlines),
                            requestedServiceType: serviceType,
                            urgency: urgency,
                            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
                            preferredDate: includesPreferredDate ? preferredDate : nil,
                            source: source,
                            sourceDetail: sourceDetail,
                            createdByEmail: AppIdentity.currentEmail
                        ))
                        dismiss()
                    }
                    .disabled(
                        customerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        (source.requiresDetail && sourceDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    )
                }
            }
        }
    }
}

private struct ServiceRequestQualificationSheet: View {
    @Environment(\.dismiss) private var dismiss

    let request: ServiceRequest
    let onSave: (ServiceRequestSource, String?, String?, Date?) -> String?

    @State private var source: ServiceRequestSource
    @State private var sourceDetail: String
    @State private var notes: String
    @State private var includesFollowUp: Bool
    @State private var nextFollowUpAt: Date
    @State private var errorMessage: String?

    init(
        request: ServiceRequest,
        onSave: @escaping (ServiceRequestSource, String?, String?, Date?) -> String?
    ) {
        self.request = request
        self.onSave = onSave
        let now = Date()
        let storedFollowUp = request.nextFollowUpAt
        _source = State(initialValue: request.leadSource)
        _sourceDetail = State(initialValue: request.leadSourceDetail ?? "")
        _notes = State(initialValue: request.intakeQualificationNotes ?? "")
        _includesFollowUp = State(initialValue: storedFollowUp != nil)
        _nextFollowUpAt = State(
            initialValue: max(storedFollowUp ?? now.addingTimeInterval(24 * 60 * 60), now.addingTimeInterval(60))
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Lead") {
                    LabeledContent("Customer", value: request.customerName)
                    Picker("Source", selection: $source) {
                        ForEach(ServiceRequestSource.allCases) { source in
                            Text(source.displayName).tag(source)
                        }
                    }
                    .accessibilityIdentifier("ServiceRequestQualificationSource")
                    if source.requiresDetail {
                        TextField("Source detail", text: $sourceDetail)
                            .accessibilityIdentifier("ServiceRequestQualificationSourceDetail")
                    }
                }

                Section("Qualification") {
                    TextField("Qualification notes", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                        .accessibilityIdentifier("ServiceRequestQualificationNotes")
                    Toggle("Set next follow-up", isOn: $includesFollowUp)
                        .accessibilityIdentifier("ServiceRequestFollowUpToggle")
                    if includesFollowUp {
                        DatePicker(
                            "Next follow-up",
                            selection: $nextFollowUpAt,
                            in: Date()...,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("ServiceRequestQualificationError")
                    }
                }

                Section {
                    Text("Qualification records who contacted the lead and keeps any promised follow-up visible. Scheduling remains a separate commitment.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(request.status == .new ? "Qualify Request" : "Review Request")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(request.status == .new ? "Confirm Qualification" : "Save") {
                        errorMessage = onSave(
                            source,
                            sourceDetail.requestValue,
                            notes.requestValue,
                            includesFollowUp ? nextFollowUpAt : nil
                        )
                        if errorMessage == nil { dismiss() }
                    }
                    .disabled(
                        source.requiresDetail &&
                        sourceDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                    .accessibilityIdentifier("ConfirmServiceRequestQualification")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct ServiceRequestDeclineSheet: View {
    @Environment(\.dismiss) private var dismiss

    let request: ServiceRequest
    let onDecline: (ServiceRequestLostReason, String?) -> String?

    @State private var reason: ServiceRequestLostReason?
    @State private var notes: String
    @State private var errorMessage: String?

    init(
        request: ServiceRequest,
        onDecline: @escaping (ServiceRequestLostReason, String?) -> String?
    ) {
        self.request = request
        self.onDecline = onDecline
        _reason = State(initialValue: request.lostReason)
        _notes = State(initialValue: request.intakeQualificationNotes ?? "")
    }

    private var canClose: Bool {
        guard let reason else { return false }
        return !reason.requiresNotes || !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Close Lead") {
                    LabeledContent("Customer", value: request.customerName)
                    LabeledContent("Source", value: request.leadSourceSummary)
                    Picker("Reason", selection: $reason) {
                        Text("Choose a reason").tag(ServiceRequestLostReason?.none)
                        ForEach(ServiceRequestLostReason.allCases) { reason in
                            Text(reason.displayName).tag(ServiceRequestLostReason?.some(reason))
                        }
                    }
                    .accessibilityIdentifier("ServiceRequestLostReason")
                    TextField(reason?.requiresNotes == true ? "Notes (required)" : "Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                        .accessibilityIdentifier("ServiceRequestDeclineNotes")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("ServiceRequestDeclineError")
                    }
                }

                Section {
                    Text("The lead leaves the active queue but its source, reason, staff account, and time remain available for funnel review.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Decline Request")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close Request", role: .destructive) {
                        guard let reason else { return }
                        errorMessage = onDecline(
                            reason,
                            notes.requestValue
                        )
                        if errorMessage == nil { dismiss() }
                    }
                    .disabled(!canClose)
                    .accessibilityIdentifier("ConfirmServiceRequestDecline")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private extension String {
    var requestValue: String? {
        let normalized = trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }
}

#Preview {
    ScheduleView()
}
