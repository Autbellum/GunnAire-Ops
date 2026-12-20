//
//  GunnAire_OpsApp.swift
//  GunnAire Ops
//
//  Created by Eric Gunn on 2/23/26.
//
//  See Config.swift for app configuration and API setup.
//

import SwiftUI
import SwiftData
import os
import AppIntents
import UIKit

@main
struct GunnAire_OpsApp: App {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "GunnAireOps", category: "AppStartup")
    @UIApplicationDelegateAdaptor(GunnAireApplicationDelegate.self) private var applicationDelegate
    @Environment(\.scenePhase) private var scenePhase
    private let startupState: StartupState
    @StateObject private var cloudKitEventMonitor: GunnAireCloudKitEventMonitor
    @StateObject private var quickBooksAuth = QuickBooksAuthAPI.shared

    init() {
        #if DEBUG
        // Retained App Store screenshots must represent a complete frame, not
        // an in-flight route, split-view, tab, or sheet transition. This flag
        // is supplied only by the isolated screenshot fixture process.
        if ProcessInfo.processInfo.arguments.contains(AppStoreScreenshotPrivacyPolicy.fixtureArgument) {
            UIView.setAnimationsEnabled(false)
        }
        #endif

        let cloudKitEventMonitor = GunnAireCloudKitEventMonitor()
        _cloudKitEventMonitor = StateObject(wrappedValue: cloudKitEventMonitor)
        self.startupState = Self.buildStartupState()
        Task { @MainActor in
            GunnAireAppShortcuts.updateAppShortcutParameters()
        }
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if GunnAireCloudKitRoundTripProbe.isRequested {
                switch startupState {
                case .ready(let sharedModelContainer):
                    GunnAireCloudKitRoundTripProbeHostView()
                        .modelContainer(sharedModelContainer)
                case .failed(let message):
                    StartupFailureView(message: message)
                case .requiresAuthorization:
                    StartupFailureView(message: "The isolated acceptance store was not prepared.")
                }
            } else {
                appRoot
            }
            #else
            appRoot
            #endif
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // App-level phase is active while ANY window is active. Never use
            // one scene's inactivity to clear another scene's staff workspace.
            StaffReplicaReceiveController.shared.applicationActivityChanged(phase == .active)
            if phase == .background {
                BackgroundProviderRecovery.shared.scheduleAfterBackgrounding()
            }
        }
        .commands {
            GunnAireNavigationCommands()
        }
    }

    @ViewBuilder
    private var appRoot: some View {
        Group {
            switch startupState {
            case .ready(let sharedModelContainer):
                AppRootView()
                    .modelContainer(sharedModelContainer)
                    .environmentObject(cloudKitEventMonitor)
                    .environmentObject(cloudKitEventMonitor.attention)
                    .jobDriveLiveActivitySync(container: sharedModelContainer)
            case .failed(let message):
                StartupFailureView(message: message)
            case .requiresAuthorization:
                AppRootView()
                    .environmentObject(cloudKitEventMonitor)
                    .environmentObject(cloudKitEventMonitor.attention)
            }
        }
        .task {
            await cloudKitEventMonitor.restorePersistedState()
        }
        .onOpenURL { url in
            Task { await quickBooksAuth.resumeAuthorization(from: url) }
        }
        .alert("QuickBooks Connection", isPresented: Binding(
            get: { quickBooksAuth.callbackErrorMessage != nil },
            set: { if !$0 { quickBooksAuth.clearCallbackError() } }
        )) {
            Button("OK", role: .cancel) { quickBooksAuth.clearCallbackError() }
        } message: {
            Text(quickBooksAuth.callbackErrorMessage ?? "")
        }
    }

    private static func buildStartupState() -> StartupState {
        // Production startup must not attach a private CloudKit store before
        // validating business identity, the current account, and local data.
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTestWorkspaceProofMismatch") {
            return .requiresAuthorization
        }
        if !GunnAireCloudKit.usesTestDatabase &&
            !GunnAireCloudKitRoundTripProbe.isRequested &&
            !GunnAireCloudKitSchemaBootstrap.isRequested {
            return .requiresAuthorization
        }
        #else
        return .requiresAuthorization
        #endif
        #if DEBUG
        let schema = GunnAireModelSchema.schema
        do {
            try GunnAireCloudKitRoundTripProbe.prepareBeforeContainerIfRequested()
        } catch {
            logger.error("CloudKit round-trip probe preparation failed: \(error.localizedDescription, privacy: .public)")
            return .failed("The Development CloudKit acceptance probe could not prepare its isolated local store.")
        }
        let modelConfiguration = GunnAireCloudKit.modelConfiguration(for: schema)

        do {
            let modelContainer = try ModelContainer(for: schema, configurations: [modelConfiguration])
            if !GunnAireCloudKitRoundTripProbe.isRequested &&
                !GunnAireCloudKitSchemaBootstrap.isRequested {
                FieldFormTemplate.ensureStarterTemplates(in: modelContainer.mainContext)
                try modelContainer.mainContext.save()
            }
            try GunnAireCloudKitRoundTripProbe.runIfRequested(in: modelContainer.mainContext)
            try GunnAireCloudKitSchemaBootstrap.runIfRequested(in: modelContainer.mainContext)
            try GunnAireUITestFixtures.prepareIfRequested(in: modelContainer.mainContext)
            try SharedTimeUIFixture.seedIfRequested(in: modelContainer.mainContext)
            try FieldFormHistoryUIFixture.seedIfRequested(in: modelContainer.mainContext)
            try FieldFormDraftUIFixture.seedIfRequested(in: modelContainer.mainContext)
            CompanyWorkspaceAccessController.shared.installTestContainer(modelContainer)
            return .ready(modelContainer)
        } catch {
            logger.error("Persistent SwiftData store load failed: \(error.localizedDescription, privacy: .public)")
            return .failed(
                "The app could not access its local data store. Your existing data was not changed. Restart the app, check available device storage, and contact GunnAire support before reinstalling."
            )
        }
        #endif
    }

    private enum StartupState {
        case requiresAuthorization
        case ready(ModelContainer)
        case failed(String)
    }
}

#if DEBUG
private struct GunnAireCloudKitRoundTripProbeHostView: View {
    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                ProgressView()
                Text("CloudKit acceptance in progress")
                    .font(.headline)
                Text("This Development-only check contains no customer data.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
        }
        .accessibilityIdentifier("cloudkit.roundtrip.probe")
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
#endif

enum GunnAireNavigationCommandSection: Int, CaseIterable {
    case operations
    case backOffice
    case integrations
    case administrator
}

/// Mirrors the role-scoped sidebar in the native Mac Navigate menu while
/// retaining shortcuts only for the most frequent iPad/Mac destinations.
/// Route authorization remains centralized in `ContentView`, so neither a menu
/// item nor a shortcut can bypass the signed-in business role.
struct GunnAireNavigationCommandDefinition: Equatable, Identifiable {
    let route: GunnAireAppRoute
    let title: String
    let systemImage: String
    let section: GunnAireNavigationCommandSection
    let shortcutKey: Character?

    var id: String { route.rawValue }

    static let all: [Self] = [
        .init(route: .commandCenter, title: "Command Center", systemImage: "rectangle.3.group", section: .operations, shortcutKey: "1"),
        .init(route: .timeClock, title: "Clock In/Out", systemImage: "clock", section: .operations, shortcutKey: nil),
        .init(route: .schedule, title: "Schedule & Jobs", systemImage: "calendar", section: .operations, shortcutKey: "2"),
        .init(route: .customers, title: "Customers", systemImage: "person.3", section: .operations, shortcutKey: "3"),
        .init(route: .documentation, title: "Onsite Documentation", systemImage: "book", section: .operations, shortcutKey: "4"),
        .init(route: .mail, title: "Mail", systemImage: "envelope", section: .backOffice, shortcutKey: nil),
        .init(route: .estimates, title: "Estimates", systemImage: "doc.text.magnifyingglass", section: .backOffice, shortcutKey: nil),
        .init(route: .invoices, title: "Invoices", systemImage: "doc.text", section: .backOffice, shortcutKey: "5"),
        .init(route: .payments, title: "Payments", systemImage: "creditcard", section: .backOffice, shortcutKey: "6"),
        .init(route: .reports, title: "Business Reports", systemImage: "chart.bar.xaxis", section: .backOffice, shortcutKey: "7"),
        .init(route: .receiptsBills, title: "Receipts & Bills", systemImage: "tray.and.arrow.up", section: .backOffice, shortcutKey: nil),
        .init(route: .sync, title: "Sync & Integrations", systemImage: "arrow.triangle.2.circlepath", section: .integrations, shortcutKey: nil),
        .init(route: .quickBooks, title: "QuickBooks Management", systemImage: "banknote", section: .administrator, shortcutKey: nil)
    ]

    static var primary: [Self] {
        all.filter { $0.shortcutKey != nil }
    }

    static func commands(in section: GunnAireNavigationCommandSection) -> [Self] {
        all.filter { $0.section == section }
    }
}

struct GunnAireNavigationCommandContext {
    let visibleSidebarItems: Set<SidebarItem>

    func canOpen(_ route: GunnAireAppRoute) -> Bool {
        visibleSidebarItems.contains(route.sidebarItem)
    }
}

private struct GunnAireNavigationCommandContextKey: FocusedValueKey {
    typealias Value = GunnAireNavigationCommandContext
}

extension FocusedValues {
    var gunnaireNavigationCommandContext: GunnAireNavigationCommandContext? {
        get { self[GunnAireNavigationCommandContextKey.self] }
        set { self[GunnAireNavigationCommandContextKey.self] = newValue }
    }
}

private struct GunnAireOptionalKeyboardShortcut: ViewModifier {
    let key: Character?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let key {
            content.keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        } else {
            content
        }
    }
}

struct GunnAireNavigationCommands: Commands {
    @FocusedValue(\.gunnaireNavigationCommandContext) private var navigationContext

    var body: some Commands {
        CommandMenu("Navigate") {
            ForEach(GunnAireNavigationCommandSection.allCases, id: \.rawValue) { section in
                if section != .operations {
                    Divider()
                }

                ForEach(GunnAireNavigationCommandDefinition.commands(in: section)) { command in
                    Button(command.title, systemImage: command.systemImage) {
                        GunnAireAppIntentRouter.store(command.route)
                    }
                    .modifier(GunnAireOptionalKeyboardShortcut(key: command.shortcutKey))
                    .disabled(!(navigationContext?.canOpen(command.route) ?? false))
                }
            }
        }
    }
}

#if DEBUG
private enum GunnAireUITestFixtures {
    private static let customerID = UUID(uuidString: "A1000000-0000-4000-8000-000000000001")!
    private static let serviceCallID = UUID(uuidString: "A1000000-0000-4000-8000-000000000002")!
    private static let invoiceID = UUID(uuidString: "A1000000-0000-4000-8000-000000000003")!
    private static let standardUserID = UUID(uuidString: "A1000000-0000-4000-8000-000000000004")!
    private static let technicianUserID = UUID(uuidString: "A1000000-0000-4000-8000-000000000005")!
    private static let technicianID = UUID(uuidString: "A1000000-0000-4000-8000-000000000006")!
    private static let catalogItemID = UUID(uuidString: "A1000000-0000-4000-8000-000000000007")!
    private static let correctiveSourceCallID = UUID(uuidString: "A1000000-0000-4000-8000-000000000008")!
    private static let correctiveFollowUpCallID = UUID(uuidString: "A1000000-0000-4000-8000-000000000009")!
    private static let equipmentID = UUID(uuidString: "A1000000-0000-4000-8000-000000000010")!
    private static let maintenanceAgreementID = UUID(uuidString: "A1000000-0000-4000-8000-000000000011")!
    private static let maintenanceServiceCallID = UUID(uuidString: "A1000000-0000-4000-8000-000000000012")!
    private static let inventoryItemID = UUID(uuidString: "A1000000-0000-4000-8000-000000000013")!
    private static let inventoryReceiptID = UUID(uuidString: "A1000000-0000-4000-8000-000000000014")!
    private static let inventoryReservationID = UUID(uuidString: "A1000000-0000-4000-8000-000000000015")!
    private static let estimateID = UUID(uuidString: "A1000000-0000-4000-8000-000000000016")!
    private static let serviceLocationID = UUID(uuidString: "A1000000-0000-4000-8000-000000000017")!
    private static let purchaseOrderID = UUID(uuidString: "A1000000-0000-4000-8000-000000000018")!
    private static let serviceRequestID = UUID(uuidString: "A1000000-0000-4000-8000-000000000019")!
    private static let projectServiceCallID = UUID(uuidString: "A1000000-0000-4000-8000-000000000020")!
    private static let projectEstimateID = UUID(uuidString: "A1000000-0000-4000-8000-000000000021")!
    private static let projectCatalogItemID = UUID(uuidString: "A1000000-0000-4000-8000-000000000022")!
    private static let projectDepositMilestoneID = UUID(uuidString: "A1000000-0000-4000-8000-000000000023")!
    private static let projectInstallationMilestoneID = UUID(uuidString: "A1000000-0000-4000-8000-000000000024")!
    private static let projectHandoffMilestoneID = UUID(uuidString: "A1000000-0000-4000-8000-000000000025")!
    private static let submittedTimeEntryID = UUID(uuidString: "A1000000-0000-4000-8000-000000000026")!
    private static let communicationID = UUID(uuidString: "A1000000-0000-4000-8000-000000000027")!
    private static let duplicateCatalogMappingItemID = UUID(uuidString: "A1000000-0000-4000-8000-000000000028")!
    private static let unassignedScheduleServiceCallID = UUID(uuidString: "A1000000-0000-4000-8000-000000000029")!
    private static let equipmentDecisionHistoryCallID = UUID(uuidString: "A1000000-0000-4000-8000-000000000030")!
    private static let servicePackageComponentItemID = UUID(uuidString: "A1000000-0000-4000-8000-000000000031")!
    private static let servicePackageItemID = UUID(uuidString: "A1000000-0000-4000-8000-000000000032")!
    private static let openJobTimeEntryID = UUID(uuidString: "A1000000-0000-4000-8000-000000000033")!
    private static let purchaseOrderPrimaryLineID = UUID(uuidString: "A1000000-0000-4000-8000-000000000034")!
    private static let purchaseOrderSecondaryLineID = UUID(uuidString: "A1000000-0000-4000-8000-000000000035")!
    private static let warrantyEvidenceID = UUID(uuidString: "A1000000-0000-4000-8000-000000000036")!
    private static let warrantyClaimID = UUID(uuidString: "A1000000-0000-4000-8000-000000000037")!
    private static let accountingUserID = UUID(uuidString: "A1000000-0000-4000-8000-000000000038")!
    private static let fleetVehicleID = UUID(uuidString: "A1000000-0000-4000-8000-000000000039")!
    private static let fleetEventID = UUID(uuidString: "A1000000-0000-4000-8000-000000000040")!
    private static let fieldExpenseClaimID = UUID(uuidString: "A1000000-0000-4000-8000-000000000041")!
    private static let operationalAlertID = UUID(uuidString: "A1000000-0000-4000-8000-000000000042")!
    private static let businessTaskID = UUID(uuidString: "A1000000-0000-4000-8000-000000000043")!
    private static let businessTaskOperationID = UUID(uuidString: "A1000000-0000-4000-8000-000000000044")!
    private static let timeOffRequestID = UUID(uuidString: "A1000000-0000-4000-8000-000000000045")!
    private static let timeOffOperationID = UUID(uuidString: "A1000000-0000-4000-8000-000000000046")!
    private static let timeOffTechnicianID = UUID(uuidString: "A1000000-0000-4000-8000-000000000047")!
    private static let routeServiceCallID = UUID(uuidString: "A1000000-0000-4000-8000-000000000048")!
    private static let archivedCatalogItemID = UUID(uuidString: "A1000000-0000-4000-8000-000000000049")!
    private static let photoMarkupAttachmentID = UUID(uuidString: "A1000000-0000-4000-8000-000000000050")!

    static func prepareIfRequested(in context: ModelContext) throws {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-disableCloudKitForTesting") else { return }
        let isScreenshotFixture = arguments.contains("-appStoreScreenshotFixtures")
        let isMultiLinePurchaseOrderFixture = arguments.contains("-uiTestSeedMultiLinePurchaseOrderDraft")
        let isSerializedPurchaseOrderFixture = arguments.contains("-uiTestSeedSerializedPurchaseOrderDraft")
        let isPurchaseOrderDraftFixture = arguments.contains("-uiTestSeedPurchaseOrderDraft") ||
            isMultiLinePurchaseOrderFixture ||
            isSerializedPurchaseOrderFixture
        let isWarrantyClaimFixture = arguments.contains("-uiTestSeedWarrantyClaim")
        let isInventoryShortageFixture = arguments.contains("-uiTestSeedInventoryShortage")
        let isInventoryFixture = arguments.contains("-uiTestSeedInventoryJob") || isInventoryShortageFixture || isPurchaseOrderDraftFixture || isWarrantyClaimFixture
        let isPendingEstimateFixture = arguments.contains("-uiTestSeedPendingEstimate")
        let isAcceptedStandaloneEstimateFixture = arguments.contains("-uiTestSeedAcceptedStandaloneEstimate")
        let isLinkedPricebookReviewFixture = arguments.contains("-uiTestSeedLinkedPricebookReview")
        let isOfflineCompanyPricebookFixture = arguments.contains("-uiTestSeedOfflineCompanyPricebook")
        let isPricebookReviewFixture = arguments.contains("-uiTestSeedPricebookReview") ||
            isLinkedPricebookReviewFixture
        let isCatalogReconciliationFixture = arguments.contains("-uiTestSeedCatalogReconciliation")
        let isCatalogMappingConflictFixture = arguments.contains("-uiTestSeedCatalogMappingConflict")
        let isArchivedCatalogFixture = arguments.contains("-uiTestSeedArchivedCatalog")
        let isSyncRecoveryFixture = arguments.contains("-uiTestSeedSyncRecovery")
        let isServiceRequestFixture = arguments.contains("-uiTestSeedServiceRequest")
        let isProjectMilestoneFixture = arguments.contains("-uiTestSeedProjectMilestones")
        let isTeamTimeReviewFixture = arguments.contains("-uiTestSeedTeamTimeReview")
        let isTimeClassificationFixture = arguments.contains("-uiTestSeedTimeClassification")
        let isOpenJobTimeFixture = arguments.contains("-uiTestSeedOpenJobTime")
        let isCommunicationFixture = arguments.contains("-uiTestSeedCustomerCommunication")
        let isMaintenanceReportingFixture = arguments.contains("-uiTestSeedMaintenanceReporting")
        let isAgreementBillingFixture = arguments.contains("-uiTestSeedAgreementBilling")
        let isScheduleAuthorizationFixture = arguments.contains("-uiTestSeedScheduleAuthorization")
        let isPendingTaxFixture = arguments.contains("-uiTestSeedPendingQuickBooksTax")
        let isQuickBooksLinkedCollectionFixture = arguments.contains("-uiTestSeedQuickBooksLinkedCollection")
        let isEquipmentDecisionFixture = arguments.contains("-uiTestSeedEquipmentDecision")
        let isQualificationReviewFixture = arguments.contains("-uiTestSeedQualificationReview")
        let isServicePackageFixture = arguments.contains("-uiTestSeedServicePackage")
        let isFleetFixture = arguments.contains("-uiTestSeedFleetReadiness")
        let isFieldExpenseFixture = arguments.contains("-uiTestSeedFieldExpenseReview")
        let isOperationalAlertFixture = arguments.contains("-uiTestSeedOperationalAlert")
        let isBusinessTaskFixture = arguments.contains("-uiTestSeedBusinessTask")
        let isTimeOffRequestFixture = arguments.contains("-uiTestSeedTimeOffRequest")
        let isTechnicianRouteFixture = arguments.contains("-uiTestSeedTechnicianRoute")
        let isPhotoMarkupFixture = arguments.contains("-uiTestSeedPhotoMarkup")

        let appUsers = try context.fetch(FetchDescriptor<AppUser>())
        if arguments.contains("-uiTestAuthenticatedAdmin") || isScreenshotFixture {
            let administrators = appUsers.filter { AppAccess.normalizedEmail($0.email) == AppAccess.primaryAdminEmail }
            if administrators.isEmpty {
                context.insert(AppUser(email: AppAccess.primaryAdminEmail, role: .admin))
            } else {
                for user in administrators { user.role = .admin; user.isActive = true }
            }
        }
        for user in appUsers where
            user.id == standardUserID ||
            user.id == technicianUserID ||
            user.id == accountingUserID ||
            user.email == GunnAireUITestIdentity.standardEmail ||
            user.email == GunnAireUITestIdentity.technicianEmail ||
            user.email == GunnAireUITestIdentity.accountingEmail {
            context.delete(user)
        }
        if arguments.contains("-uiTestAuthenticatedStandard") {
            context.insert(AppUser(id: standardUserID, email: GunnAireUITestIdentity.standardEmail, role: .standard))
        }
        if arguments.contains("-uiTestAuthenticatedTechnician") || arguments.contains("-uiTestJobBillingReview") {
            context.insert(AppUser(id: technicianUserID, email: GunnAireUITestIdentity.technicianEmail, role: .fieldTechnician))
        }
        if arguments.contains("-uiTestAuthenticatedAccounting") {
            context.insert(AppUser(id: accountingUserID, email: GunnAireUITestIdentity.accountingEmail, role: .accounting))
        }
        if arguments.contains("-uiTestUnverifiedBusinessRole") {
            for user in try context.fetch(FetchDescriptor<AppUser>())
                where AppAccess.normalizedEmail(user.email) == AppAccess.primaryAdminEmail {
                user.isActive = false
            }
        }

        let customers = try context.fetch(FetchDescriptor<Customer>())
        let existingFixtureCustomer = customers.first { $0.id == customerID }
        // Relaunch acceptance must exercise the real saved graph, not rebuild
        // its jobs and erase the very attachment whose recovery is under test.
        // This exception requires the dedicated draft flag and isolated store.
        if FieldFormDraftWorkflow.fixtureStoreName != nil, existingFixtureCustomer != nil,
           try context.fetch(FetchDescriptor<ServiceCall>()).filter({ $0.id == serviceCallID }).count == 1 {
            try context.save()
            return
        }
        for customer in customers where customer.name == "Offline QBO Customer" {
            context.delete(customer)
        }
        let vendors = try context.fetch(FetchDescriptor<Vendor>())
        for vendor in vendors where vendor.name == "Offline QBO Vendor" {
            context.delete(vendor)
        }

        // Every UI-test launch shares the simulator's local SwiftData store. A
        // prior workflow can create additional invoices, estimates, calls, or
        // communications for the fixture customer. Deleting and recreating the
        // customer while any of those records survive leaves invalid required
        // relationships that trap as soon as a later view reads them. Remove
        // the full dependent graph first, then reuse the stable customer object
        // for seeded runs below.
        let payments = try context.fetch(FetchDescriptor<Payment>())
        for payment in payments where
            payment.invoice?.id == invoiceID ||
            payment.invoice?.customer?.id == customerID {
            context.delete(payment)
        }
        let invoices = try context.fetch(FetchDescriptor<Invoice>())
        for invoice in invoices where
            invoice.customer?.id == customerID ||
            invoice.id == invoiceID ||
            invoice.serviceCallID == projectServiceCallID ||
            invoice.projectMilestoneID == projectDepositMilestoneID ||
            invoice.projectMilestoneID == projectInstallationMilestoneID ||
            invoice.projectMilestoneID == projectHandoffMilestoneID ||
            (isAgreementBillingFixture && invoice.serviceCallID == nil && invoice.lineItemSummary.contains("Comfort Care")) ||
            (isPricebookReviewFixture && CatalogLineItemSnapshot.decoded(from: invoice.catalogSnapshotJSON).contains { $0.catalogItemID == catalogItemID }) {
            context.delete(invoice)
        }
        let estimates = try context.fetch(FetchDescriptor<Estimate>())
        for estimate in estimates where
            estimate.customer?.id == customerID ||
            estimate.id == estimateID ||
            estimate.id == projectEstimateID ||
            (isPricebookReviewFixture && CatalogLineItemSnapshot.decoded(from: estimate.catalogSnapshotJSON).contains { $0.catalogItemID == catalogItemID }) {
            context.delete(estimate)
        }
        let calls = try context.fetch(FetchDescriptor<ServiceCall>())
        let fixtureCallIDs = Set(calls.compactMap { call in
            call.customer?.id == customerID ||
            call.id == serviceCallID ||
            call.id == correctiveSourceCallID ||
            call.id == correctiveFollowUpCallID ||
            call.id == maintenanceServiceCallID ||
            call.id == projectServiceCallID ||
            call.id == unassignedScheduleServiceCallID ||
            call.id == equipmentDecisionHistoryCallID ||
            call.id == routeServiceCallID ||
            call.linkedEstimateID == estimateID ? call.id : nil
        })
        for call in calls where fixtureCallIDs.contains(call.id) {
            context.delete(call)
        }
        let timeEntries = try context.fetch(FetchDescriptor<TimeEntry>())
        for entry in timeEntries where entry.id == submittedTimeEntryID ||
            entry.id == openJobTimeEntryID ||
            entry.serviceCall?.customer?.id == customerID ||
            (isTimeClassificationFixture && AppAccess.normalizedEmail(entry.userEmail) == GunnAireUITestIdentity.technicianEmail) {
            context.delete(entry)
        }
        let activities = try context.fetch(FetchDescriptor<ServiceCallActivity>())
        for activity in activities where fixtureCallIDs.contains(activity.serviceCallID) {
            context.delete(activity)
        }
        let projectMilestones = try context.fetch(FetchDescriptor<ProjectMilestone>())
        for milestone in projectMilestones where
            milestone.projectServiceCallID == projectServiceCallID ||
            milestone.id == projectDepositMilestoneID ||
            milestone.id == projectInstallationMilestoneID ||
            milestone.id == projectHandoffMilestoneID {
            context.delete(milestone)
        }
        let maintenanceAgreements = try context.fetch(FetchDescriptor<RecurringMaintenanceContract>())
        for agreement in maintenanceAgreements where
            agreement.id == maintenanceAgreementID ||
            agreement.customer?.id == customerID {
            context.delete(agreement)
        }
        let equipmentProfiles = try context.fetch(FetchDescriptor<CustomerEquipment>())
        for equipment in equipmentProfiles where
            equipment.id == equipmentID ||
            equipment.customer?.id == customerID ||
            equipment.serialNumber == "LEN-UI-9000" {
            context.delete(equipment)
        }
        let documentAttachments = try context.fetch(FetchDescriptor<ServiceDocumentAttachment>())
        for attachment in documentAttachments where attachment.id == warrantyEvidenceID ||
            attachment.id == photoMarkupAttachmentID ||
            attachment.customer?.id == customerID ||
            attachment.fleetVehicleID == fleetVehicleID ||
            attachment.expenseClaimID == fieldExpenseClaimID {
            context.delete(attachment)
        }
        let fieldExpenseClaims = try context.fetch(FetchDescriptor<FieldExpenseClaim>())
        for claim in fieldExpenseClaims where claim.id == fieldExpenseClaimID ||
            claim.customerID == customerID ||
            (arguments.contains("-uiTestSeedCollectibleJob") && claim.serviceCallID == serviceCallID) {
            context.delete(claim)
        }
        let fleetEvents = try context.fetch(FetchDescriptor<FleetVehicleEvent>())
        for event in fleetEvents where event.id == fleetEventID || event.vehicleID == fleetVehicleID {
            context.delete(event)
        }
        let fleetVehicles = try context.fetch(FetchDescriptor<FleetVehicle>())
        for vehicle in fleetVehicles where vehicle.id == fleetVehicleID {
            context.delete(vehicle)
        }
        let serviceLocations = try context.fetch(FetchDescriptor<CustomerServiceLocation>())
        for location in serviceLocations where
            location.id == serviceLocationID ||
            location.customer?.id == customerID {
            context.delete(location)
        }
        let communications = try context.fetch(FetchDescriptor<CustomerCommunication>())
        for communication in communications where
            communication.id == communicationID ||
            communication.customer?.id == customerID {
            context.delete(communication)
        }
        let operationalAlerts = try context.fetch(FetchDescriptor<CustomerOperationalAlert>())
        for alert in operationalAlerts where
            alert.id == operationalAlertID ||
            alert.customerID == customerID {
            context.delete(alert)
        }
        let businessTaskEvents = try context.fetch(FetchDescriptor<BusinessTaskEvent>())
        for event in businessTaskEvents where event.taskID == businessTaskID {
            context.delete(event)
        }
        let businessTasks = try context.fetch(FetchDescriptor<BusinessTask>())
        for task in businessTasks where task.id == businessTaskID || task.customerID == customerID {
            context.delete(task)
        }
        let availabilityEvents = try context.fetch(FetchDescriptor<TechnicianAvailabilityEvent>())
        for event in availabilityEvents where event.requestID == timeOffRequestID {
            context.delete(event)
        }
        let timeOffRequests = try context.fetch(FetchDescriptor<TechnicianTimeOffRequest>())
        for request in timeOffRequests where request.id == timeOffRequestID {
            context.delete(request)
        }
        let availabilityBlocks = try context.fetch(FetchDescriptor<TechnicianAvailabilityBlock>())
        for block in availabilityBlocks where block.sourceTimeOffRequestID == timeOffRequestID {
            context.delete(block)
        }
        let workShifts = try context.fetch(FetchDescriptor<TechnicianWorkShift>())
        // Work-shift IDs and, in older fixture builds, technician IDs were
        // generated dynamically. This persistent store is used only after the
        // explicit Debug UI-test switch above, so clear every shift before a
        // seeded launch rather than allowing an old random ID to alter capacity.
        for shift in workShifts {
            context.delete(shift)
        }
        let technicians = try context.fetch(FetchDescriptor<Technician>())
        for technician in technicians where
            technician.id == technicianID ||
            technician.id == timeOffTechnicianID ||
            technician.contactInfo == GunnAireUITestIdentity.technicianEmail {
            context.delete(technician)
        }
        let inventoryMovements = try context.fetch(FetchDescriptor<InventoryMovement>())
        for movement in inventoryMovements where movement.itemID == inventoryItemID || movement.id == inventoryReceiptID || movement.id == inventoryReservationID {
            context.delete(movement)
        }
        let purchaseOrders = try context.fetch(FetchDescriptor<PurchaseOrder>())
        for order in purchaseOrders where order.id == purchaseOrderID || (order.serviceCallID == serviceCallID && (order.itemSKU == "CAP-45-5" || order.itemName == "45/5 Dual Run Capacitor")) {
            context.delete(order)
        }
        let catalogItems = try context.fetch(FetchDescriptor<Item>())
        for item in catalogItems where
            item.id == catalogItemID ||
            item.id == inventoryItemID ||
            item.id == projectCatalogItemID ||
            item.id == duplicateCatalogMappingItemID ||
            item.id == servicePackageComponentItemID ||
            item.id == servicePackageItemID ||
            item.id == archivedCatalogItemID ||
            item.name == "UI Test Added Repair" ||
            item.name == "Invoice Workspace Added Part" ||
            item.name == "Offline Taxable Capacitor" ||
            // Both bundle-composer and milestone fixtures create these records.
            // Reset their isolated test identities on every fixture launch so
            // another journey cannot inherit duplicate provider/local mappings.
            item.quickBooksID?.hasPrefix("BC-") == true ||
            item.name.hasPrefix("Scoped Draft ") {
            context.delete(item)
        }
        let serviceRequests = try context.fetch(FetchDescriptor<ServiceRequest>())
        for request in serviceRequests where request.id == serviceRequestID {
            context.delete(request)
        }
        if isServiceRequestFixture {
            context.insert(ServiceRequest(
                id: serviceRequestID,
                customerName: "Google Lead Customer",
                phone: "555-0199",
                email: "lead@example.com",
                address: "199 Comfort Lane",
                requestedServiceType: .estimate,
                urgency: .priority,
                summary: "Replace aging heat pump",
                source: .googleBusinessProfile,
                createdByEmail: AppAccess.primaryAdminEmail
            ))
        }
        if isFleetFixture {
            let now = Date()
            let vehicle = FleetVehicle(
                id: fleetVehicleID,
                unitNumber: "Fleet UI Truck 21",
                vin: "1FTBR1C80RKA54321",
                licensePlate: "GA-UI-21",
                vehicleYear: 2024,
                make: "Ford",
                model: "Transit",
                stockLocation: "Fleet UI Truck 21 Stock",
                odometer: 15_000,
                odometerUpdatedAt: now,
                nextInspectionDueAt: Calendar.current.date(byAdding: .day, value: -1, to: now),
                nextServiceDueAt: Calendar.current.date(byAdding: .month, value: 3, to: now),
                nextServiceDueOdometer: 20_000,
                notes: "Dedicated UI acceptance fixture.",
                createdAt: now,
                updatedAt: now,
                updatedByEmail: AppAccess.primaryAdminEmail
            )
            let event = FleetVehicleEvent(
                id: fleetEventID,
                vehicleID: vehicle.id,
                vehicleUnitNumber: vehicle.unitNumber,
                kind: .created,
                occurredAt: now,
                actorEmail: AppAccess.primaryAdminEmail,
                detail: "Added the fleet-readiness UI fixture.",
                odometer: vehicle.odometer,
                newStatus: .inService
            )
            context.insert(vehicle)
            context.insert(event)
        }
        if isArchivedCatalogFixture {
            context.insert(
                Item(
                    id: archivedCatalogItemID,
                    quickBooksID: "QBO-UI-ARCHIVED-CATALOG",
                    quickBooksSyncStatus: "synced",
                    pricebookReviewStatus: .archived,
                    pricebookCreatedByEmail: AppAccess.primaryAdminEmail,
                    pricebookReviewedByEmail: AppAccess.primaryAdminEmail,
                    pricebookReviewedAt: Date(),
                    name: "Archived Blower Motor",
                    itemType: .nonInventory,
                    unitPrice: 875,
                    purchaseCost: 310,
                    itemDescription: "Historical blower motor replacement",
                    sku: "MOTOR-ARCHIVED"
                )
            )
        }
        try context.save()

        let shouldSeedOperationalFixture = arguments.contains("-uiTestSeedCollectibleJob") ||
            isPendingTaxFixture ||
            isScreenshotFixture ||
            isSyncRecoveryFixture ||
            isProjectMilestoneFixture ||
            isTeamTimeReviewFixture ||
            isCommunicationFixture ||
            isScheduleAuthorizationFixture ||
            isAgreementBillingFixture ||
            isQualificationReviewFixture ||
            isServicePackageFixture ||
            isWarrantyClaimFixture ||
            isFieldExpenseFixture ||
            isOperationalAlertFixture ||
            isTimeOffRequestFixture ||
            isTechnicianRouteFixture ||
            isPhotoMarkupFixture ||
            isOfflineCompanyPricebookFixture
        guard shouldSeedOperationalFixture else {
            if let existingFixtureCustomer {
                context.delete(existingFixtureCustomer)
                try context.save()
            }
            return
        }

        let customerName = isScreenshotFixture ? "Blue Ridge Dental" : "UI Test Collectible Customer"
        let storedPaymentMethod = StoredPaymentMethodReference(
            id: "QBO-UI-CARD",
            providerCustomerID: "QBO-UI-CUSTOMER",
            cardholderName: customerName,
            cardBrand: "Visa",
            lastFour: "4242",
            expirationMonth: "12",
            expirationYear: "2030"
        )
        let customer: Customer
        if let existingFixtureCustomer {
            customer = existingFixtureCustomer
            customer.quickBooksID = "QBO-UI-CUSTOMER"
            customer.name = customerName
            customer.phone = isScreenshotFixture ? "(336) 555-0148" : "555-0100"
            customer.email = isScreenshotFixture ? "office@example.com" : "uitest@gunnaire.com"
            customer.address = isScreenshotFixture ? "2450 Robinhood Rd, Winston-Salem, NC" : "100 Test Air Way"
            customer.allowsTransactionalEmail = true
            customer.allowsServiceText = false
            customer.allowsMarketing = false
            customer.preferredContactMethod = .email
            customer.communicationConsentUpdatedAt = nil
            customer.storedPaymentMethodsJSON = nil
            customer.upsertStoredPaymentMethod(storedPaymentMethod)
        } else {
            customer = Customer(
                id: customerID,
                quickBooksID: "QBO-UI-CUSTOMER",
                name: customerName,
                phone: isScreenshotFixture ? "(336) 555-0148" : "555-0100",
                email: isScreenshotFixture ? "office@example.com" : "uitest@gunnaire.com",
                address: isScreenshotFixture ? "2450 Robinhood Rd, Winston-Salem, NC" : "100 Test Air Way",
                storedPaymentMethods: [storedPaymentMethod]
            )
        }
        let technician = Technician(
            id: technicianID,
            name: isScreenshotFixture ? "Jordan Lee" : "UI Test Technician",
            contactInfo: GunnAireUITestIdentity.technicianEmail,
            supportedEquipmentTypes: isQualificationReviewFixture ? [.heatPump] : [],
            qualificationReviewedAt: isQualificationReviewFixture
                ? Calendar.current.date(byAdding: .year, value: -1, to: Date())
                : nil,
            qualificationReviewDueAt: isQualificationReviewFixture
                ? Calendar.current.date(byAdding: .day, value: -1, to: Date())
                : nil,
            qualificationReviewedByEmail: isQualificationReviewFixture
                ? AppAccess.primaryAdminEmail
                : nil
        )
        let catalogItem = Item(
            id: catalogItemID,
            quickBooksID: isLinkedPricebookReviewFixture
                ? "QBO-UI-PRICEBOOK-REVIEW"
                : ((isCatalogReconciliationFixture || isCatalogMappingConflictFixture)
                    ? "QBO-UI-CATALOG-RECONCILE"
                    : (isOfflineCompanyPricebookFixture ? "QBO-UI-OFFLINE-PRICEBOOK" : nil)),
            quickBooksSyncStatus: isPricebookReviewFixture
                ? "needs_review"
                : (isCatalogReconciliationFixture ? "pending_update" : (isSyncRecoveryFixture ? "needs_attention" : nil)),
            quickBooksSyncDetail: isPricebookReviewFixture
                ? "Administrator pricebook review is required before QuickBooks publication."
                : (isCatalogReconciliationFixture
                    ? "Administrator-approved price and description changes are waiting for explicit QuickBooks publication."
                    : (isSyncRecoveryFixture ? "QuickBooks catalog publication failed and is ready to retry." : nil)),
            pricebookReviewStatus: isPricebookReviewFixture ? .needsReview : .approved,
            pricebookCreatedByEmail: isPricebookReviewFixture ? GunnAireUITestIdentity.technicianEmail : nil,
            name: "HVAC Diagnostic Service",
            itemType: .service,
            unitPrice: isCatalogReconciliationFixture ? 219 : 189,
            purchaseCost: 42,
            isTaxable: isPendingTaxFixture,
            itemDescription: isCatalogReconciliationFixture
                ? "Priority diagnostic visit and complete system evaluation"
                : "Diagnostic visit and system evaluation"
        )
        let duplicateCatalogMappingItem = Item(
            id: duplicateCatalogMappingItemID,
            quickBooksID: " QBO-UI-CATALOG-RECONCILE ",
            quickBooksSyncStatus: "synced",
            name: "After-Hours HVAC Diagnostic",
            itemType: .service,
            unitPrice: 269,
            purchaseCost: 42,
            itemDescription: "After-hours diagnostic visit and system evaluation"
        )
        let inventoryItem = Item(
            id: inventoryItemID,
            name: "45/5 Dual Run Capacitor",
            itemType: .nonInventory,
            unitPrice: 50,
            purchaseCost: 18.50,
            itemDescription: "Field replacement capacitor",
            sku: "CAP-45-5",
            preferredVendorName: "Johnstone Supply",
            preferredVendorQuickBooksID: "QBO-UI-JOHNSTONE",
            vendorPartNumber: "27W84",
            tracksInventory: true,
            reorderPoint: 1,
            defaultInventoryLocation: "Truck – UI Test Technician"
        )
        let servicePackageComponent = Item(
            id: servicePackageComponentItemID,
            quickBooksID: "QBO-UI-PACKAGE-FILTER",
            quickBooksSyncStatus: "synced",
            name: "Premium Pleated Filter",
            itemType: .nonInventory,
            unitPrice: 65,
            purchaseCost: 18,
            itemDescription: "Replacement filter included with the cooling tune-up",
            sku: "UI-MERV-11",
            preferredVendorName: "Johnstone Supply",
            preferredVendorQuickBooksID: "QBO-UI-JOHNSTONE",
            tracksInventory: true,
            reorderPoint: 1,
            defaultInventoryLocation: "Truck – UI Test Technician"
        )
        let servicePackage = Item(
            id: servicePackageItemID,
            quickBooksID: "QBO-UI-COOLING-TUNE-UP",
            quickBooksSyncStatus: "synced",
            name: "Cooling Tune-Up Package",
            itemType: .service,
            unitPrice: 329,
            purchaseCost: 60,
            itemDescription: "Flat-rate cooling maintenance with diagnostic labor and filter"
        )
        servicePackage.assemblyDefinition = CatalogAssemblyDefinition(
            revision: 1,
            presentation: .flatRate,
            components: [
                CatalogAssemblyComponentDefinition(itemID: catalogItem.id, quantity: 1),
                CatalogAssemblyComponentDefinition(itemID: servicePackageComponent.id, quantity: 1)
            ]
        )
        let serviceLocation = CustomerServiceLocation(
            id: serviceLocationID,
            customer: customer,
            name: isScreenshotFixture ? "Main Office" : "Primary Service Location",
            address: customer.address ?? "100 Test Air Way",
            contactName: isScreenshotFixture ? "Morgan Reed" : nil,
            contactPhone: customer.phone,
            accessNotes: isScreenshotFixture ? "Check in at the front desk before entering mechanical areas." : nil,
            isPrimary: true
        )
        let equipment = CustomerEquipment(
            id: equipmentID,
            customer: customer,
            serviceLocationID: serviceLocationID,
            equipmentType: .heatPump,
            name: isScreenshotFixture ? "Main Office Heat Pump" : "Test Heat Pump",
            manufacturer: isScreenshotFixture ? "Lennox" : "GunnAire Test",
            modelNumber: isScreenshotFixture ? "EL18XPV-036" : "UIT-100",
            serialNumber: isScreenshotFixture ? "DEMO-2408" : "UITEST100",
            location: isScreenshotFixture ? "Main Office" : "Test Location",
            installDate: Calendar.current.date(byAdding: .year, value: isEquipmentDecisionFixture ? -12 : -3, to: Date()),
            warrantyExpiration: Calendar.current.date(byAdding: .year, value: 7, to: Date()),
            filterSize: "20 x 25 x 1",
            notes: isScreenshotFixture ? "Variable-capacity heat pump with communicating controls." : nil
        )
        let fixtureNow = Date()
        let scheduledDate = isEquipmentDecisionFixture
            ? fixtureNow.addingTimeInterval(-60 * 60)
            : Calendar.current.date(
                bySettingHour: 9,
                minute: 0,
                second: 0,
                of: fixtureNow
            ) ?? fixtureNow
        let call = ServiceCall(
            id: serviceCallID,
            googleCalendarID: isSyncRecoveryFixture ? GunnAireUITestIdentity.technicianEmail : nil,
            googleEventID: isSyncRecoveryFixture ? "google-ui-sync-recovery" : nil,
            googleEventManagedByApp: true,
            eventTitle: isScreenshotFixture ? "Cooling system diagnostic" : "Collectible HVAC service",
            siteAddress: customer.address,
            serviceLocationID: serviceLocationID,
            equipmentName: isScreenshotFixture ? "Main Office Heat Pump" : "Test Heat Pump",
            equipmentManufacturer: isScreenshotFixture ? "Lennox" : "GunnAire Test",
            equipmentModel: isScreenshotFixture ? "EL18XPV-036" : "UIT-100",
            equipmentSerialNumber: isScreenshotFixture ? "DEMO-2408" : "UITEST100",
            customerEquipmentID: equipmentID,
            equipmentTypeRaw: isQualificationReviewFixture ? HVACEquipmentType.heatPump.rawValue : nil,
            type: isSerializedPurchaseOrderFixture ? .replacement : .service,
            scheduledDate: scheduledDate,
            assignedTechnician: technician,
            customer: customer,
            status: isOperationalAlertFixture ? .scheduled : .invoiced,
            workCompletedChecklist: !isOperationalAlertFixture,
            documentationChecklist: !isOperationalAlertFixture,
            linkedEstimateID: (isPendingEstimateFixture || isSyncRecoveryFixture) ? estimateID : nil,
            linkedInvoiceID: isOperationalAlertFixture ? nil : invoiceID
        )
        let equipmentDecisionHistoryCall: ServiceCall? = isEquipmentDecisionFixture
            ? ServiceCall(
                id: equipmentDecisionHistoryCallID,
                googleEventManagedByApp: true,
                eventTitle: "Prior compressor diagnostic",
                siteAddress: customer.address,
                serviceLocationID: serviceLocationID,
                equipmentName: equipment.name,
                equipmentManufacturer: equipment.manufacturer,
                equipmentModel: equipment.modelNumber,
                equipmentSerialNumber: equipment.serialNumber,
                customerEquipmentID: equipment.id,
                equipmentTypeRaw: HVACEquipmentType.heatPump.rawValue,
                type: .service,
                scheduledDate: Calendar.current.date(byAdding: .day, value: -90, to: scheduledDate) ?? scheduledDate.addingTimeInterval(-90 * 86_400),
                assignedTechnician: technician,
                customer: customer,
                status: .completed,
                findingsSummary: "Intermittent compressor starting concern documented.",
                recommendedWorkSummary: "Monitor operation and review repair history at the next visit."
            )
            : nil
        let estimate = Estimate(
            id: estimateID,
            serviceCallID: isAcceptedStandaloneEstimateFixture ? nil : serviceCallID,
            serviceLocationID: serviceLocationID,
            siteAddress: customer.address,
            customer: customer,
            lineItemSummary: "Replace failed dual run capacitor and verify operation",
            catalogSnapshotJSON: CatalogLineItemSnapshot.encoded(from: [catalogItem]),
            amount: isSyncRecoveryFixture ? 189 : 425,
            status: isAcceptedStandaloneEstimateFixture ? "accepted" : "pending",
            customerApprovedByName: isAcceptedStandaloneEstimateFixture ? "UI Test Customer" : nil,
            customerApprovedAt: isAcceptedStandaloneEstimateFixture ? Date() : nil,
            customerApprovalMethodRaw: isAcceptedStandaloneEstimateFixture ? EstimateApprovalMethod.phoneVerbal.rawValue : nil,
            customerApprovalReference: isAcceptedStandaloneEstimateFixture ? "Approved during UI test call" : nil,
            customerApprovalRecordedByEmail: isAcceptedStandaloneEstimateFixture ? AppAccess.primaryAdminEmail : nil,
            notes: "Customer authorization required before repair."
        )
        let invoice = Invoice(
            id: invoiceID,
            serviceCallID: serviceCallID,
            serviceLocationID: serviceLocationID,
            siteAddress: customer.address,
            customer: customer,
            quickBooksID: isQuickBooksLinkedCollectionFixture ? "QBO-UI-INVOICE-189" : nil,
            quickBooksBalanceDue: isQuickBooksLinkedCollectionFixture ? 189 : nil,
            quickBooksSyncStatus: isSyncRecoveryFixture ? "needs_attention" : nil,
            quickBooksSyncDetail: isSyncRecoveryFixture ? "QuickBooks rejected the last invoice publication attempt." : nil,
            workType: .service,
            lineItemSummary: isInventoryFixture
                ? "HVAC Diagnostic Service - $189.00\n45/5 Dual Run Capacitor - $50.00"
                : "HVAC Diagnostic Service - $189.00",
            catalogSnapshotJSON: CatalogLineItemSnapshot.encoded(
                from: isInventoryFixture ? [catalogItem, inventoryItem] : [catalogItem]
            ),
            amount: isInventoryFixture ? 239 : 189,
            status: "unpaid",
            dueDate: Calendar.current.date(byAdding: .day, value: 7, to: scheduledDate)
        )
        if arguments.contains("-uiTestStatementNeedsReview") {
            invoice.quickBooksID = nil
            invoice.quickBooksBalanceDue = nil
            invoice.status = "paid"
        }
        if arguments.contains("-uiTestUnreadableBillingSnapshot"), arguments.contains("-uiTestSeedCollectibleJob"),
           let original = invoice.catalogSnapshotJSON {
            invoice.catalogSnapshotJSON = "{\"version\":999,\"lines\":" + original + "}"
        }
        if arguments.contains("-uiTestBillingIdentityConflict") {
            invoice.quickBooksID = "FIXTURE-IDENTITY-REVIEW"
            QuickBooksBillingIdentity.markForReview([invoice])
        }
        if arguments.contains("-uiTestUnconfirmedInvoiceBalance") {
            invoice.quickBooksID = "FIXTURE-BALANCE-REVIEW"
            invoice.quickBooksBalanceDue = 0
            invoice.status = "paid"
            QuickBooksBalanceReconciliation.markForRefresh(invoice)
        }
        let maintenanceDueDate = isScheduleAuthorizationFixture
            ? scheduledDate.addingTimeInterval(60 * 60)
            : ((isMaintenanceReportingFixture || isAgreementBillingFixture)
                ? Date()
                : (Calendar.current.date(byAdding: .day, value: 1, to: scheduledDate) ?? scheduledDate))
        let maintenanceAgreement = RecurringMaintenanceContract(
            id: maintenanceAgreementID,
            customer: customer,
            planName: "Comfort Care",
            schedulePattern: "every 6 months",
            nextDate: maintenanceDueDate,
            active: true,
            termEndsOn: Calendar.current.date(byAdding: .year, value: 1, to: maintenanceDueDate),
            pricePerVisit: 89,
            includedVisitsPerTerm: 2,
            coveredEquipmentIDs: [equipmentID]
        )
        let maintenanceCall = ServiceCall(
            id: maintenanceServiceCallID,
            googleCalendarID: isSyncRecoveryFixture ? GunnAireUITestIdentity.technicianEmail : nil,
            googleEventID: isSyncRecoveryFixture ? "google-ui-sync-recovery-maintenance" : nil,
            googleEventManagedByApp: true,
            eventTitle: "Comfort Care maintenance",
            siteAddress: customer.address,
            serviceLocationID: serviceLocationID,
            equipmentName: equipment.name,
            equipmentManufacturer: equipment.manufacturer,
            equipmentModel: equipment.modelNumber,
            equipmentSerialNumber: equipment.serialNumber,
            customerEquipmentID: equipment.id,
            type: .maintenance,
            scheduledDate: maintenanceDueDate,
            duration: 90 * 60,
            assignedTechnician: technician,
            customer: customer,
            status: .scheduled,
            notes: "Scheduled from Comfort Care: every 6 months",
            maintenanceAgreementID: maintenanceAgreementID,
            maintenanceAgreementDueDate: maintenanceDueDate
        )
        if isAgreementBillingFixture {
            maintenanceAgreement.configureDraft(
                agreementPrice: 49,
                billingInterval: .monthly,
                billingCatalogItemID: catalogItemID,
                billingAnchorDate: Calendar.current.startOfDay(for: Date()),
                memberDiscountPercent: 10,
                autoRenews: true,
                termsSummary: "Two preventive-maintenance visits and a 10% member repair discount.",
                createdByEmail: AppAccess.primaryAdminEmail,
                sourceServiceCallID: nil,
                createdAt: Date().addingTimeInterval(-3_600)
            )
            maintenanceAgreement.markPendingApproval(
                offeredByEmail: AppAccess.primaryAdminEmail,
                offeredAt: Date().addingTimeInterval(-3_000)
            )
            try maintenanceAgreement.recordCustomerApproval(
                customerName: customer.name,
                method: .email,
                reference: "UI-AGREEMENT-BILLING-APPROVAL",
                signatureImageBase64: nil,
                recordedByEmail: AppAccess.primaryAdminEmail,
                approvedAt: Date().addingTimeInterval(-2_400)
            )
        }
        if existingFixtureCustomer == nil {
            context.insert(customer)
        }
        context.insert(technician)
        context.insert(catalogItem)
        if isCatalogMappingConflictFixture {
            context.insert(duplicateCatalogMappingItem)
        }
        if isInventoryFixture {
            context.insert(inventoryItem)
            context.insert(InventoryMovement(
                id: inventoryReceiptID,
                item: inventoryItem,
                type: .receive,
                quantity: isInventoryShortageFixture ? 0.5 : 3,
                destinationLocation: "Truck – UI Test Technician",
                notes: "UI test truck stock.",
                createdByEmail: GunnAireUITestIdentity.technicianEmail
            ))
            context.insert(InventoryMovement(
                id: inventoryReservationID,
                item: inventoryItem,
                type: .reserve,
                quantity: 1,
                sourceLocation: "Truck – UI Test Technician",
                serviceCallID: serviceCallID,
                notes: "Reserved for UI test job.",
                createdByEmail: GunnAireUITestIdentity.technicianEmail
            ))
        }
        if isServicePackageFixture || isMultiLinePurchaseOrderFixture {
            context.insert(servicePackageComponent)
        }
        try CatalogBundleFixture.seed(context)
        if isServicePackageFixture {
            context.insert(servicePackage)
        }
        context.insert(equipment)
        context.insert(serviceLocation)
        context.insert(call)
        if isPhotoMarkupFixture {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 480))
            let data = renderer.pngData { rendererContext in
                UIColor(red: 0.08, green: 0.16, blue: 0.23, alpha: 1).setFill()
                rendererContext.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
                UIColor(red: 0.95, green: 0.68, blue: 0.18, alpha: 1).setFill()
                rendererContext.fill(CGRect(x: 72, y: 88, width: 496, height: 304))
            }
            let fixtureURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("UI-Diagnostic-Photo.png")
            try data.write(to: fixtureURL, options: .atomic)
            context.insert(ServiceDocumentAttachment(
                id: photoMarkupAttachmentID,
                customer: customer,
                serviceCallID: serviceCallID,
                customerEquipmentID: equipmentID,
                invoiceID: invoiceID,
                kind: .diagnosticPhoto,
                displayName: fixtureURL.lastPathComponent,
                caption: "Control-board wiring before repair",
                localFilePath: fixtureURL.path,
                contentType: "image/png",
                fileSizeBytes: data.count
            ))
        }
        if isTechnicianRouteFixture {
            context.insert(ServiceCall(
                id: routeServiceCallID,
                googleEventManagedByApp: true,
                eventTitle: "Follow-up airflow repair",
                siteAddress: "200 Route Test Road, Clemmons, NC",
                type: .repair,
                scheduledDate: scheduledDate.addingTimeInterval(2 * 60 * 60),
                duration: 90 * 60,
                assignedTechnician: technician,
                customer: customer,
                status: .scheduled
            ))
        }
        if isOperationalAlertFixture {
            context.insert(CustomerOperationalAlert(
                id: operationalAlertID,
                customerID: customer.id,
                customerName: customer.name,
                serviceLocationID: serviceLocation.id,
                serviceLocationName: serviceLocation.displayName,
                kind: .doNotService,
                title: "Management review hold",
                detail: "Administrator review is required before dispatching or starting another visit.",
                createdByEmail: AppAccess.primaryAdminEmail
            ))
        }
        if isBusinessTaskFixture {
            let createdTask = try BusinessTaskPolicy.makeTask(
                title: "Confirm roof access before dispatch",
                taskDescription: "Call the property manager and record the approved access plan.",
                priority: .urgent,
                assignedToEmail: AppAccess.primaryAdminEmail,
                dueAt: Date().addingTimeInterval(-3_600),
                customerID: customer.id,
                customerName: customer.name,
                serviceLocationID: serviceLocation.id,
                serviceLocationName: serviceLocation.displayName,
                serviceCallID: call.id,
                serviceCallSummary: "\(call.type.displayName) • \(call.scheduledDate.formatted(date: .abbreviated, time: .omitted))",
                actorEmail: AppAccess.primaryAdminEmail,
                creationOperationID: businessTaskOperationID
            )
            createdTask.task.id = businessTaskID
            createdTask.event.taskID = businessTaskID
            context.insert(createdTask.task)
            context.insert(createdTask.event)
        }
        if isTimeOffRequestFixture {
            let timeOffTechnician = Technician(
                id: timeOffTechnicianID,
                name: "UI Time-Off Technician",
                contactInfo: "time-off-review-fixture@gunnaire.com"
            )
            context.insert(timeOffTechnician)
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date().addingTimeInterval(86_400)
            let startsAt = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow) ?? tomorrow
            let createdRequest = try TechnicianTimeOffPolicy.makeRequest(
                technicianID: timeOffTechnician.id,
                technicianName: timeOffTechnician.name,
                actorEmail: GunnAireUITestIdentity.technicianEmail,
                startsAt: startsAt,
                endsAt: startsAt.addingTimeInterval(8 * 3_600),
                privateReason: "Private appointment",
                operationID: timeOffOperationID
            )
            createdRequest.request.id = timeOffRequestID
            createdRequest.event.requestID = timeOffRequestID
            context.insert(createdRequest.request)
            context.insert(createdRequest.event)
        }
        if isWarrantyClaimFixture {
            let evidence = ServiceDocumentAttachment(
                id: warrantyEvidenceID,
                customer: customer,
                serviceCallID: serviceCallID,
                customerEquipmentID: equipmentID,
                kind: .warrantyEvidence,
                displayName: "UI Warranty Failure Evidence.jpg",
                caption: "Failed capacitor and equipment data plate",
                localFilePath: "/tmp/ui-warranty-failure-evidence.jpg",
                contentType: "image/jpeg",
                fileSizeBytes: 1_024
            )
            context.insert(evidence)
            let claim = try EquipmentWarrantyClaimPolicy.request(
                id: warrantyClaimID,
                for: equipment,
                submission: EquipmentWarrantyClaimRequest(
                    manufacturer: equipment.manufacturer ?? "GunnAire Test",
                    distributorName: "Johnstone Supply",
                    equipmentSerialNumber: equipment.serialNumber ?? "UITEST100",
                    issueDescription: "Dual run capacitor failed measured capacitance and visual inspection.",
                    failedPartName: "45/5 Dual Run Capacitor",
                    failedPartNumber: "27W84",
                    failedPartSerialNumber: nil,
                    quantity: 1,
                    originatingServiceCallID: serviceCallID,
                    originalPurchaseOrderID: nil,
                    originalPurchaseOrderLineID: nil,
                    evidenceAttachmentIDs: [warrantyEvidenceID]
                ),
                actorEmail: GunnAireUITestIdentity.technicianEmail
            )
            equipment.upsertWarrantyClaim(claim)
        }
        if let equipmentDecisionHistoryCall {
            context.insert(equipmentDecisionHistoryCall)
        }
        if isScheduleAuthorizationFixture {
            // This regression needs its removable job in the three-row preview
            // regardless of runner timezone or earlier tests' persisted records.
            // The branch is inside DEBUG + the explicit test-database fixture.
            let deletionPreviewDate = arguments.contains("-uiTestUpcomingDeletionTarget")
                ? Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: fixtureNow) ?? scheduledDate
                : scheduledDate.addingTimeInterval(2 * 60 * 60)
            context.insert(ServiceCall(
                id: unassignedScheduleServiceCallID,
                googleEventManagedByApp: true,
                eventTitle: "Unassigned confidential dispatch job",
                siteAddress: "299 Dispatch Only Drive",
                type: .estimate,
                scheduledDate: deletionPreviewDate,
                customer: customer,
                status: .scheduled
            ))
        }
        context.insert(invoice)
        if isFieldExpenseFixture {
            context.insert(try FieldExpenseClaimPolicy.makeClaim(
                id: fieldExpenseClaimID,
                serviceCall: call,
                claimantEmail: GunnAireUITestIdentity.technicianEmail,
                claimantName: technician.name,
                claimType: .expense,
                category: .parkingToll,
                expenseDate: Date(),
                merchant: "Downtown Parking Garage",
                businessPurpose: "Customer service-call parking",
                amount: 18.50,
                mileageMiles: nil,
                mileageRatePerMile: nil,
                mileageOrigin: nil,
                mileageDestination: nil,
                reimbursable: true,
                receiptAttachmentID: nil
            ))
        }
        if isTeamTimeReviewFixture {
            let clockOut = Date().addingTimeInterval(-60 * 60)
            context.insert(TimeEntry(
                id: submittedTimeEntryID,
                userEmail: GunnAireUITestIdentity.technicianEmail,
                clockIn: clockOut.addingTimeInterval(-95 * 60),
                clockOut: clockOut,
                serviceCall: call,
                notes: "Diagnosed and replaced the failed capacitor.",
                activity: .job,
                reviewStatus: .submitted
            ))
        }
        if isOpenJobTimeFixture {
            context.insert(TimeEntry(
                id: openJobTimeEntryID,
                userEmail: GunnAireUITestIdentity.technicianEmail,
                clockIn: Date().addingTimeInterval(-45 * 60),
                serviceCall: call,
                notes: "Open job timer for closeout UI verification.",
                activity: .job
            ))
        }
        if isPurchaseOrderDraftFixture {
            let lineItems: [PurchaseOrderLine]?
            if isSerializedPurchaseOrderFixture {
                lineItems = [
                    PurchaseOrderLine(
                        id: purchaseOrderPrimaryLineID,
                        catalogItemID: nil,
                        itemName: "Lennox Elite Heat Pump",
                        itemSKU: "HP-ELITE-3T",
                        vendorPartNumber: "ML17XP1-036",
                        quantity: 1,
                        unitCost: 3_100,
                        serialTrackingRequired: true
                    )
                ]
            } else if isMultiLinePurchaseOrderFixture {
                lineItems = [
                    PurchaseOrderLine(
                        id: purchaseOrderPrimaryLineID,
                        catalogItemID: inventoryItem.id,
                        itemName: inventoryItem.name,
                        itemSKU: inventoryItem.sku,
                        vendorPartNumber: inventoryItem.vendorPartNumber,
                        quantity: 2,
                        unitCost: 18.50
                    ),
                    PurchaseOrderLine(
                        id: purchaseOrderSecondaryLineID,
                        catalogItemID: servicePackageComponent.id,
                        itemName: servicePackageComponent.name,
                        itemSKU: servicePackageComponent.sku,
                        vendorPartNumber: servicePackageComponent.vendorPartNumber,
                        quantity: 1,
                        unitCost: 18
                    )
                ]
            } else {
                lineItems = nil
            }
            let primaryLine = lineItems?.first
            context.insert(PurchaseOrder(
                id: purchaseOrderID,
                number: "PO-UI-CONFIRM",
                vendorName: "Johnstone Supply",
                vendorQuickBooksID: "QBO-UI-JOHNSTONE",
                serviceCallID: serviceCallID,
                itemName: primaryLine?.itemName ?? inventoryItem.name,
                itemSKU: primaryLine?.itemSKU ?? inventoryItem.sku,
                vendorPartNumber: primaryLine?.vendorPartNumber ?? inventoryItem.vendorPartNumber,
                quantity: primaryLine?.quantity ?? 2,
                unitCost: primaryLine?.unitCost ?? 18.50,
                shippingCost: 4,
                status: .draft,
                notes: "No substitutions without approval.",
                createdByEmail: AppAccess.primaryAdminEmail,
                lineItems: lineItems
            ))
        }
        if isPendingEstimateFixture || isAcceptedStandaloneEstimateFixture || isSyncRecoveryFixture {
            context.insert(estimate)
        }
        context.insert(maintenanceAgreement)
        context.insert(maintenanceCall)

        if isCommunicationFixture {
            let deliveredAt = scheduledDate.addingTimeInterval(-15 * 60)
            context.insert(CustomerCommunication(
                id: communicationID,
                customer: customer,
                serviceCallID: serviceCallID,
                recipient: customer.email ?? "uitest@gunnaire.com",
                subject: "Your GunnAire appointment is confirmed",
                deliveryStatus: "sent",
                workflow: .appointmentConfirmation,
                actorEmail: AppAccess.primaryAdminEmail,
                consentSnapshot: CustomerCommunicationConsentSnapshot(customer: customer),
                deliveredAt: deliveredAt,
                providerMessageID: "gmail-ui-confirmation-27",
                backendCommunicationID: "shared-ui-confirmation-27",
                createdAt: deliveredAt
            ))
        }

        if isProjectMilestoneFixture {
            let projectItem = Item(
                id: projectCatalogItemID,
                quickBooksID: "QBO-UI-PROJECT",
                name: "Complete Heat Pump Replacement",
                itemType: .service,
                unitPrice: 18_500,
                purchaseCost: 10_250,
                itemDescription: "Equipment, installation, startup, commissioning, and customer handoff"
            )
            let projectCall = ServiceCall(
                id: projectServiceCallID,
                googleEventManagedByApp: true,
                eventTitle: "Approved heat pump replacement project",
                siteAddress: customer.address,
                serviceLocationID: serviceLocationID,
                equipmentName: equipment.name,
                equipmentManufacturer: equipment.manufacturer,
                equipmentModel: equipment.modelNumber,
                equipmentSerialNumber: equipment.serialNumber,
                customerEquipmentID: equipment.id,
                type: .install,
                scheduledDate: scheduledDate,
                duration: 8 * 60 * 60,
                assignedTechnician: technician,
                customer: customer,
                status: .scheduled,
                notes: "Approved replacement project with staged billing.",
                linkedEstimateID: projectEstimateID
            )
            let projectEstimate = Estimate(
                id: projectEstimateID,
                serviceCallID: projectServiceCallID,
                serviceLocationID: serviceLocationID,
                siteAddress: customer.address,
                scheduledServiceCallID: projectServiceCallID,
                customer: customer,
                lineItemSummary: "Complete Heat Pump Replacement - $18,500.00",
                catalogSnapshotJSON: CatalogLineItemSnapshot.encoded(from: [projectItem]),
                amount: 18_500,
                status: "accepted",
                customerApprovedByName: "UI Test Customer",
                customerApprovedAt: scheduledDate.addingTimeInterval(-3_600),
                customerApprovalMethodRaw: EstimateApprovalMethod.email.rawValue,
                customerApprovalReference: "UI-PROJECT-APPROVAL-18500",
                customerApprovalRecordedByEmail: AppAccess.primaryAdminEmail,
                notes: "Customer approved the replacement proposal and 30/50/20 billing schedule."
            )
            if arguments.contains("-uiTestProjectBundleMilestones") {
                let catalog = try CatalogBundleFixture.makeCatalog(overrides: [
                    "BC-L1": ["UnitPrice": 9_250],
                    "BC-G1": ["Name": "Heat Pump Replacement Bundle"]])
                let bundle = try CatalogBundlePolicy.resolve(root: catalog[3], catalog: catalog,
                    scope: CatalogBundleFixture.scope)
                projectEstimate.catalogSnapshotJSON = CatalogLineItemSnapshot.encoded(snapshots: [bundle])
                projectEstimate.lineItemSummary = bundle.customerSummary
                for item in catalog { context.insert(item) }
            }
            let projectDates = [
                scheduledDate,
                Calendar.current.date(byAdding: .day, value: 1, to: scheduledDate) ?? scheduledDate,
                Calendar.current.date(byAdding: .day, value: 2, to: scheduledDate) ?? scheduledDate
            ]
            let projectMilestones = [
                ProjectMilestone(
                    id: projectDepositMilestoneID,
                    projectServiceCallID: projectServiceCallID,
                    estimateID: projectEstimateID,
                    sequence: 0,
                    title: "Deposit & Equipment Reservation",
                    milestoneDescription: "Customer-approved deposit and equipment commitment.",
                    plannedDate: projectDates[0],
                    billingPercent: 30,
                    plannedAmount: 5_550,
                    billingTrigger: .customerApproval,
                    status: .readyForBilling,
                    createdByEmail: AppAccess.primaryAdminEmail
                ),
                ProjectMilestone(
                    id: projectInstallationMilestoneID,
                    projectServiceCallID: projectServiceCallID,
                    estimateID: projectEstimateID,
                    sequence: 1,
                    title: "Installation & Startup",
                    milestoneDescription: "Equipment installation, startup, and operating checks.",
                    plannedDate: projectDates[1],
                    billingPercent: 50,
                    plannedAmount: 9_250,
                    billingTrigger: .milestoneCompletion,
                    createdByEmail: AppAccess.primaryAdminEmail
                ),
                ProjectMilestone(
                    id: projectHandoffMilestoneID,
                    projectServiceCallID: projectServiceCallID,
                    estimateID: projectEstimateID,
                    sequence: 2,
                    title: "Commissioning & Customer Handoff",
                    milestoneDescription: "Final commissioning, documentation, and customer handoff.",
                    plannedDate: projectDates[2],
                    billingPercent: 20,
                    plannedAmount: 3_700,
                    billingTrigger: .milestoneCompletion,
                    createdByEmail: AppAccess.primaryAdminEmail
                )
            ]
            context.insert(projectItem)
            context.insert(projectCall)
            context.insert(projectEstimate)
            for milestone in projectMilestones { context.insert(milestone) }
        }

        if arguments.contains("-uiTestSeedCorrectiveLineage") {
            let sourceDate = Calendar.current.date(
                bySettingHour: 11,
                minute: 0,
                second: 0,
                of: Date()
            ) ?? Date()
            let followUpDate = Calendar.current.date(
                bySettingHour: 14,
                minute: 0,
                second: 0,
                of: Date()
            ) ?? Date()
            let source = ServiceCall(
                id: correctiveSourceCallID,
                googleEventManagedByApp: true,
                eventTitle: "Corrective source job",
                siteAddress: customer.address,
                equipmentName: "Test Heat Pump",
                equipmentSerialNumber: "UITEST100",
                type: .service,
                scheduledDate: sourceDate,
                assignedTechnician: technician,
                customer: customer,
                status: .completed,
                visitDisposition: .callback,
                visitDispositionNotes: "Original repair concern returned.",
                scheduledFollowUpServiceCallID: correctiveFollowUpCallID,
                correctiveWorkReason: .workmanship
            )
            let followUp = ServiceCall(
                id: correctiveFollowUpCallID,
                googleEventManagedByApp: true,
                eventTitle: "Corrective follow-up job",
                siteAddress: customer.address,
                equipmentName: "Test Heat Pump",
                equipmentSerialNumber: "UITEST100",
                type: .service,
                scheduledDate: followUpDate,
                assignedTechnician: technician,
                customer: customer,
                status: .scheduled,
                visitDisposition: .callback,
                originatingServiceCallID: correctiveSourceCallID,
                correctiveWorkReason: .workmanship
            )
            context.insert(source)
            context.insert(followUp)
        }
        if arguments.contains("-uiTestDocumentLinkTargets") {
            invoice.quickBooksID = "100"
            call.linkedInvoiceID = invoice.id
            maintenanceCall.type = .estimate
            maintenanceCall.linkedEstimateID = estimate.id
            estimate.serviceCallID = maintenanceCall.id
            estimate.quickBooksID = "QBO-UI-DOCUMENT-ESTIMATE"
            if arguments.contains("-uiTestScheduledEstimateJobMismatch") {
                call.linkedInvoiceID = nil
                call.linkedEstimateID = estimate.id
                estimate.serviceCallID = nil
                estimate.scheduledServiceCallID = maintenanceCall.id
            }
        }
        if arguments.contains("-uiTestDocumentationCustomerPending") {
            call.linkedInvoiceID = invoice.id
            invoice.customer = nil
        }
        if arguments.contains("-uiTestDocumentationJobPending") {
            call.customer = nil
        }
        try context.save()
    }
}
#endif

private struct StartupFailureView: View {
    let message: String

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.09, green: 0.12, blue: 0.18), Color(red: 0.04, green: 0.05, blue: 0.08)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 20) {
                Image("AppLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 110, height: 110)

                Text("Startup Issue")
                    .font(.title.bold())
                    .foregroundStyle(.white)

                Text(message)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(maxWidth: 380)

                Text("No data was changed. Once storage is available again, relaunch the app.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.68))
                    .frame(maxWidth: 380)
            }
            .padding(32)
        }
    }
}
