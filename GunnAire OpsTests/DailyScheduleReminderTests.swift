import Foundation
import Testing
import UserNotifications
@testable import GunnAire_Ops

@MainActor
struct DailyScheduleReminderTests {
    @MainActor private final class Center: DailyReminderDelivery {
        var saved: DailyScheduleReminder?
        var granted = true
        var installs = 0
        var permissions = 0
        var loseRequest = false
        var beforeInstall: (() -> Void)?
        func authorize() async throws -> Bool { permissions += 1; return granted }
        func isDenied() async -> Bool { !granted }
        func pending() async -> DailyScheduleReminder? { saved }
        func install(_ reminder: DailyScheduleReminder) async throws {
            beforeInstall?()
            installs += 1
            if !loseRequest { saved = reminder }
        }
        func remove() { saved = nil }
    }

    @Test func dailyRequestHasLocalWallTimeAndNoJobOrIdentityDetails() throws {
        let user = BackendAppUserRecord(email: "admin@example.test", role: "Admin", isActive: true, createdAt: nil)
        let owner = try #require(DailyScheduleReminder.scope(companyID: UUID(), user: user, email: user.email))
        let alert = try #require(DailyScheduleReminder(owner: owner, hour: 7, minute: 15))
        let request = alert.request
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(trigger.repeats)
        #expect(trigger.dateComponents == DateComponents(hour: 7, minute: 15))
        #expect(request.content.userInfo.count == 1)
        #expect(request.content.userInfo["scope"] as? String == owner)
        #expect(!owner.contains(user.email))
        #expect(request.content.body == "Open GunnAire to review your calendar and reminders.")
        #expect(DailyScheduleReminder(request: request) == alert)
        let other = UNNotificationRequest(identifier: "other", content: request.content, trigger: trigger)
        #expect(DailyScheduleReminder(request: other) == nil)
        #expect(DailyScheduleReminder(owner: owner, hour: 24, minute: 0) == nil)
        #expect(DailyScheduleReminder(owner: owner, hour: 0, minute: 60) == nil)
    }

    @Test func scopeRequiresMatchingActiveScheduleAccessAndCompany() throws {
        let company = UUID()
        let email = "field@example.test"
        func scope(_ role: String, active: Bool = true, signedIn: String? = "field@example.test",
                   workspace: UUID? = nil) -> String? {
            let user = BackendAppUserRecord(email: email, role: role, isActive: active, createdAt: nil)
            return DailyScheduleReminder.scope(companyID: workspace ?? company, user: user, email: signedIn)
        }
        let owner = try #require(scope("Field Technician"))
        #expect(owner == scope("Field Technician", signedIn: " FIELD@EXAMPLE.TEST "))
        #expect(owner != scope("Field Technician", workspace: UUID()))
        #expect(scope("Field Technician", signedIn: nil) == nil)
        #expect(scope("Admin", signedIn: "another@example.test") == nil)
        #expect(scope("Dispatcher", active: false) == nil)
        #expect(scope("Accounting") == nil)
        #expect(scope("Unverified") == nil)
    }

    @Test func optsInReplacesRestoresAndDisablesWithoutCalendarChanges() async throws {
        let center = Center()
        let controller = DailyReminderController(delivery: center, scope: { "one" })
        await controller.refresh()
        #expect(center.permissions == 0 && controller.reminder == nil)
        let first = try #require(Calendar.current.date(bySettingHour: 7, minute: 10, second: 0, of: Date()))
        await controller.save(time: first)
        let original = try #require(center.saved)
        #expect(original.hour == 7 && original.minute == 10)
        await controller.save(time: first.addingTimeInterval(1800))
        let revised = try #require(center.saved)
        #expect(revised.minute == 40)
        #expect(original.request.identifier == revised.request.identifier)
        let restored = DailyReminderController(delivery: center, scope: { "one" })
        await restored.refresh()
        #expect(restored.reminder == revised)
        #expect(center.installs == 2)
        restored.disable()
        #expect(restored.reminder == nil && center.saved == nil)
    }

    @Test func deniedPermissionAndMissingReadbackDoNotShowEnabled() async {
        let center = Center()
        let controller = DailyReminderController(delivery: center, scope: { "one" })
        center.granted = false
        await controller.save(time: Date())
        #expect(controller.denied && controller.reminder == nil)
        #expect(center.installs == 0)
        center.granted = true
        center.loseRequest = true
        await controller.save(time: Date())
        #expect(!controller.denied && controller.errorMessage != nil)
        #expect(controller.reminder == nil)
    }

    @Test func staleAccountOrSignOutDuringAddCannotLeaveAnAlert() async {
        let center = Center()
        let controller = DailyReminderController(delivery: center, scope: { "one" })
        center.saved = DailyScheduleReminder(owner: "previous", hour: 8, minute: 0)
        await controller.refresh()
        #expect(controller.reminder == nil && center.saved == nil)
        center.beforeInstall = { [weak controller] in controller?.disable() }
        await controller.save(time: Date())
        #expect(center.installs == 1)
        #expect(controller.reminder == nil && center.saved == nil)
        let signedOut = DailyReminderController(delivery: center, scope: { nil })
        center.saved = DailyScheduleReminder(owner: "one", hour: 7, minute: 0)
        await signedOut.refresh()
        #expect(signedOut.reminder == nil && center.saved != nil)
        await signedOut.save(time: Date())
        #expect(center.permissions == 1)
        #expect(center.installs == 1)
    }

    @Test func aColdTapWaitsForMatchingAccessAndIsConsumedOnlyOnce() throws {
        let center = Center()
        let original = try #require(DailyScheduleReminder(owner: "one", hour: 7, minute: 15))
        var current: String?
        var opened = 0
        let controller = DailyReminderController(delivery: center, scope: { current }, showSchedule: { opened += 1 })
        controller.openToday(for: original)
        #expect(opened == 0)
        current = "one"
        controller.resumePendingTap()
        #expect(opened == 1)
        #expect(controller.consumeToday())
        #expect(!controller.consumeToday())
        current = "two"
        controller.openToday(for: original)
        #expect(opened == 1)
        #expect(!controller.consumeToday())
    }

    @Test func todayCountsOnlyOpenVisibleAppointmentsAndRemindersInLocalTime() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let customer = Customer(name: "Fixture")
        func call(_ type: ServiceCallType, _ status: JobStatus, _ days: Double = 0) -> ServiceCall {
            ServiceCall(type: type, scheduledDate: now.addingTimeInterval(days * 86400),
                        customer: customer, status: status)
        }
        let summary = DailyScheduleSummary(visibleCalls: [
            call(.repair, .scheduled), call(.service, .inProgress), call(.reminder, .scheduled),
            call(.meeting, .cancelled), call(.install, .completed), call(.reminder, .completed),
            call(.estimate, .scheduled, 1), call(.reminder, .scheduled, -1)
        ], now: now)
        #expect(summary.appointments == 2)
        #expect(summary.reminders == 1)
    }
}
