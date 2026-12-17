import Combine
import Foundation
import SwiftUI
import UserNotifications

/// One repeating local notification per installation. Never put appointment data
/// on the lock screen or schedule a snapshot that goes stale after calendar sync.
nonisolated struct DailyScheduleReminder: Equatable, Sendable {
    static let identifier = "GunnAire.dailySchedule.v1"
    let owner: String
    let hour: Int
    let minute: Int

    init?(owner: String, hour: Int, minute: Int) {
        guard !owner.isEmpty, (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        self.owner = owner
        self.hour = hour
        self.minute = minute
    }

    init?(request: UNNotificationRequest) {
        guard request.identifier == Self.identifier,
              let trigger = request.trigger as? UNCalendarNotificationTrigger, trigger.repeats,
              let owner = request.content.userInfo["scope"] as? String,
              let hour = trigger.dateComponents.hour,
              let minute = trigger.dateComponents.minute else { return nil }
        self.init(owner: owner, hour: hour, minute: minute)
    }

    var request: UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Today’s schedule"
        content.body = "Open GunnAire to review your calendar and reminders."
        content.sound = .default
        content.userInfo = ["scope": owner]
        // Leave the date and time zone unset so this follows local wall time.
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: DateComponents(hour: hour, minute: minute), repeats: true
        )
        return UNNotificationRequest(identifier: Self.identifier, content: content, trigger: trigger)
    }

    var time: Date {
        Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: hour, minute: minute),
                                  matchingPolicy: .strict) ?? Date()
    }

    static func scope(companyID: UUID?, user: BackendAppUserRecord?, email: String?) -> String? {
        let email = AppAccess.normalizedEmail(email)
        guard let companyID, let user, user.isActive, !email.isEmpty,
              AppAccess.normalizedEmail(user.email) == email,
              let role = AppUserRole(rawValue: user.role), role != .accounting else { return nil }
        return CompanyWorkspaceSession.digest(companyID.uuidString + "\n" + email)
    }

    @MainActor static var currentScope: String? {
        let access = CompanyWorkspaceAccessController.shared
        guard AppIdentity.hasAuthenticatedProvider else { return nil }
        return scope(companyID: access.verifiedCompanyID, user: access.verifiedUser, email: AppIdentity.currentEmail)
    }
}

@MainActor protocol DailyReminderDelivery {
    func authorize() async throws -> Bool
    func isDenied() async -> Bool
    func pending() async -> DailyScheduleReminder?
    func install(_ reminder: DailyScheduleReminder) async throws
    func remove()
}

@MainActor private struct LocalDailyReminderDelivery: DailyReminderDelivery {
    private let center = UNUserNotificationCenter.current()

    func authorize() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func isDenied() async -> Bool {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus == .denied
    }

    func pending() async -> DailyScheduleReminder? {
        let requests = await center.pendingNotificationRequests()
        return requests.compactMap { DailyScheduleReminder(request: $0) }.first
    }

    func install(_ reminder: DailyScheduleReminder) async throws {
        try await center.add(reminder.request)
    }

    func remove() {
        center.removePendingNotificationRequests(withIdentifiers: [DailyScheduleReminder.identifier])
        center.removeDeliveredNotifications(withIdentifiers: [DailyScheduleReminder.identifier])
    }
}

@MainActor final class DailyReminderController: ObservableObject {
    static let shared = DailyReminderController(delivery: LocalDailyReminderDelivery(),
                                                scope: { DailyScheduleReminder.currentScope })
    @Published private(set) var reminder: DailyScheduleReminder?
    @Published private(set) var denied = false
    @Published private(set) var saving = false
    @Published private(set) var errorMessage: String?
    private let delivery: any DailyReminderDelivery
    private let scope: () -> String?
    private let showSchedule: () -> Void
    private var generation = UUID()
    private var pendingToday: String?

    init(delivery: any DailyReminderDelivery, scope: @escaping () -> String?,
         showSchedule: @escaping () -> Void = { GunnAireAppIntentRouter.store(.schedule) }) {
        self.delivery = delivery
        self.scope = scope
        self.showSchedule = showSchedule
    }

    /// The pending Apple request is the source of truth after a restart.
    func refresh() async {
        guard !saving else { return }
        let attempt = UUID()
        generation = attempt
        let saved = await delivery.pending()
        let blocked = await delivery.isDenied()
        guard generation == attempt else { return }
        // An expiring lease can temporarily hide identity during a refresh.
        // Don't cancel on that transient absence.
        denied = blocked
        guard let owner = scope() else { reminder = nil; return }
        if let saved, saved.owner != owner { disable(); return }
        reminder = saved
        errorMessage = nil
    }

    func save(time: Date) async {
        guard !saving else { return }
        let components = Calendar.current.dateComponents([.hour, .minute], from: time)
        guard let owner = scope(), let hour = components.hour, let minute = components.minute,
              let proposed = DailyScheduleReminder(owner: owner, hour: hour, minute: minute) else {
            errorMessage = "Sign in again to set a daily reminder."
            return
        }
        let attempt = UUID()
        generation = attempt
        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            let granted = try await delivery.authorize()
            guard generation == attempt, scope() == owner else { disable(); return }
            denied = !granted
            guard granted else { return }
            try await delivery.install(proposed)
            let confirmed = await delivery.pending()
            // A sign-out can race the asynchronous add. Remove the late request
            // before another user can schedule a replacement.
            guard generation == attempt, scope() == owner else { disable(); return }
            reminder = confirmed
            if confirmed != proposed {
                errorMessage = "This device didn’t confirm the new reminder. Check the saved time and try again."
            }
        } catch {
            guard generation == attempt, scope() == owner else { disable(); return }
            errorMessage = "The reminder couldn’t be saved. Check notification settings and try again."
        }
    }

    func disable() {
        generation = UUID()
        delivery.remove()
        reminder = nil
        errorMessage = nil
        pendingToday = nil
    }

    func openToday(for alert: DailyScheduleReminder) {
        // The tap can precede sign-in during cold launch. The schedule and its
        // normal role checks own all record access once the workspace is ready.
        pendingToday = alert.owner
        resumePendingTap()
    }

    func resumePendingTap() {
        guard let pendingToday, let owner = scope() else { return }
        guard owner == pendingToday else { self.pendingToday = nil; return }
        showSchedule()
    }

    func consumeToday() -> Bool {
        defer { pendingToday = nil }
        guard let pendingToday else { return false }
        return pendingToday == scope()
    }
}

struct DailyScheduleSummary {
    var appointments = 0
    var reminders = 0

    init(visibleCalls: [ServiceCall], now: Date = Date(), calendar: Calendar = .current) {
        for call in visibleCalls where call.status == .scheduled || call.status == .inProgress {
            guard calendar.isDate(call.scheduledDate, inSameDayAs: now) else { continue }
            if call.type == .reminder { reminders += 1 } else { appointments += 1 }
        }
    }
}

struct DailyScheduleReminderControl: View {
    let visibleCalls: () -> [ServiceCall]
    @ObservedObject private var controller = DailyReminderController.shared
    @Environment(\.scenePhase) private var phase
    @State private var editing = false
    @State private var time = Date()

    var body: some View {
        Button {
            time = controller.reminder?.time ?? Calendar.current.date(
                bySettingHour: 7, minute: 0, second: 0, of: Date()
            ) ?? Date()
            editing = true
        } label: {
            HStack {
                Label("Daily reminder", systemImage: "bell")
                Spacer()
                Text(status).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ScheduleDailyReminder")
        .task(id: phase) {
            if phase == .active { await controller.refresh() }
        }
        .sheet(isPresented: $editing) { editor }
    }

    private var status: String {
        if controller.denied { return "Blocked" }
        return controller.reminder?.time.formatted(date: .omitted, time: .shortened) ?? "Off"
    }

    private var editor: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Local time", selection: $time, displayedComponents: [.hourAndMinute])
                    if controller.denied {
                        Text("Allow notifications in Apple Settings to receive reminders.")
                        Button("Open Notification Settings") {
                            StaffPushNotificationManager.shared.openAppleNotificationSettings()
                        }
                    } else {
                        Button(controller.reminder == nil ? "Enable Daily Reminder" : "Save Time") {
                            Task {
                                await controller.save(time: time)
                                if controller.reminder != nil && !controller.denied && controller.errorMessage == nil {
                                    editing = false
                                }
                            }
                        }
                        .accessibilityIdentifier("SaveScheduleDailyReminder")
                    }
                    if controller.reminder != nil {
                        Button("Turn Off Reminder", role: .destructive) {
                            controller.disable()
                            editing = false
                        }
                    }
                    if let message = controller.errorMessage {
                        Text(message).foregroundStyle(.red)
                    }
                } header: {
                    Text("On this device · \(status)")
                } footer: {
                    Text("Tap the alert to open today’s calendar. It appears daily, even on days without appointments. Signing out turns it off. Google event alerts stay unchanged.")
                }
                Section("Today") {
                    let today = DailyScheduleSummary(visibleCalls: visibleCalls())
                    LabeledContent("Open appointments", value: "\(today.appointments)")
                    LabeledContent("Reminders", value: "\(today.reminders)")
                }
            }
            .disabled(controller.saving)
            .navigationTitle("Daily reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { editing = false }.disabled(controller.saving)
                }
            }
        }
        .interactiveDismissDisabled(controller.saving)
        .tint(Color.brandGold)
    }
}
