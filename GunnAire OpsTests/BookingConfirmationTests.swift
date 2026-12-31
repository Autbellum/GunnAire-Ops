import Foundation
import Testing
@testable import GunnAire_Ops

@MainActor
struct BookingConfirmationTests {
    private let now = Date(timeIntervalSinceReferenceDate: 900_000_000)
    private var start: Date { now.addingTimeInterval(3_600) }

    private func preview(_ customer: Customer?, type: ServiceCallType = .maintenance) -> BookingConfirmation? {
        BookingConfirmation(customer: customer, type: type, scheduled: start,
                            arrivalStart: nil, arrivalEnd: nil, now: now)
    }

    @Test func emailRequiresConsentSingleMailboxAndRealCustomer() throws {
        let customer = Customer(name: "Fixture", email: "fixture@example.invalid")
        let confirmation = try #require(preview(customer))
        #expect(confirmation.recipient == "fixture@example.invalid")
        #expect(confirmation.message.contains("Maintenance"))
        #expect(preview(nil) == nil)
        for type in [ServiceCallType.meeting, .reminder, .other] {
            #expect(preview(customer, type: type) == nil)
        }
        customer.allowsTransactionalEmail = false
        #expect(preview(customer) == nil)
        customer.allowsTransactionalEmail = true
        customer.quickBooksID = CustomerDataMaintenance.unassignedCalendarCustomerMarker
        #expect(preview(customer) == nil)
        customer.quickBooksID = nil
        for invalid in ["", "invalid", "a@example.invalid,b@example.invalid",
                        "a@example.invalid\nBcc: b@example.invalid", "Alias <a@example.invalid>"] {
            customer.email = invalid
            #expect(preview(customer) == nil)
        }
    }

    @Test func needsVerifiedUnchangedUpcomingAppointment() throws {
        let customer = Customer(name: "Fixture", email: "fixture@example.invalid")
        let confirmation = try #require(preview(customer))
        let job = ServiceCall(googleEventManagedByApp: true, eventTitle: "Private event", type: .maintenance,
                              scheduledDate: start, customer: customer, notes: "Private service details")
        #expect(!confirmation.message.contains("Private"))
        #expect(!confirmation.matches(job, now: now))
        job.googleEventID = GoogleCalendarScheduleSync.eventID(for: job.id)
        job.googleEventConfirmedAt = now
        #expect(confirmation.matches(job, now: now))
        #expect(!confirmation.matches(job, now: start))
        job.googleCalendarPendingAt = now
        #expect(!confirmation.matches(job, now: now))
        job.googleCalendarPendingAt = nil
        job.status = .cancelled
        #expect(!confirmation.matches(job, now: now))
        job.status = .scheduled
        job.scheduledDate = start.addingTimeInterval(900)
        #expect(!confirmation.matches(job, now: now))
        job.scheduledDate = start
        customer.email = "other@example.invalid"
        #expect(!confirmation.matches(job, now: now))
        customer.email = confirmation.recipient
        customer.allowsTransactionalEmail = false
        #expect(!confirmation.matches(job, now: now))
    }

    @Test func arrivalWindowRequiresBothBoundsAndRemainsBoundToOriginalPromise() throws {
        let customer = Customer(name: "Fixture", email: "fixture@example.invalid")
        func window(_ begin: Date?, _ end: Date?) -> BookingConfirmation? {
            BookingConfirmation(customer: customer, type: .service, scheduled: start,
                                arrivalStart: begin, arrivalEnd: end, now: now)
        }
        #expect(window(nil, start) == nil)
        #expect(window(start, nil) == nil)
        #expect(window(start, start) == nil)
        #expect(window(now, start) == nil)
        let end = start.addingTimeInterval(7_200)
        let reviewed = try #require(window(start, end))
        #expect(reviewed.message.contains("arrival window"))
        #expect(reviewed != window(start, end.addingTimeInterval(900)))
    }

    @Test func earlierAttemptsBlockAutomaticReplayOnlyForThisJobAndWorkflow() {
        let customer = Customer(name: "Fixture")
        let jobID = UUID()
        let history = CustomerCommunication(customer: customer, serviceCallID: jobID,
            recipient: "fixture@example.invalid", subject: "Fixture", deliveryStatus: "pending",
            workflow: .appointmentConfirmation)
        for status in ["pending", "sent", "unconfirmed", "failed", "suppressed"] {
            history.deliveryStatus = status
            #expect(BookingConfirmation.alreadyAttempted(jobID: jobID, in: [history]))
            #expect(!BookingConfirmation.alreadyAttempted(jobID: UUID(), in: [history]))
        }
        history.workflowRawValue = GunnAireMailWorkflow.technicianArrival.rawValue
        #expect(!BookingConfirmation.alreadyAttempted(jobID: jobID, in: [history]))
    }
}
