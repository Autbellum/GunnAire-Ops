import Foundation
import SwiftData

/// Immutable customer-facing facts reviewed on Add. Private job notes, crew
/// details, event titles and billing information never enter this message.
@MainActor
struct BookingConfirmation: Equatable {
    let customerID: UUID
    let recipient: String
    let type: ServiceCallType
    let scheduled: Date
    let arrivalStart: Date?
    let arrivalEnd: Date?
    let message: String

    init?(customer: Customer?, type: ServiceCallType, scheduled: Date,
          arrivalStart: Date?, arrivalEnd: Date?, now: Date = Date()) {
        switch type {
        case .meeting, .reminder, .other: return nil
        case .service, .repair, .estimate, .replacement, .install, .maintenance, .siteVisit: break
        }
        guard let customer, !customer.isDeleted, !CustomerDataMaintenance.isSystemCalendarCustomer(customer),
              customer.allowsTransactionalEmail, let email = customer.email,
              let addresses = try? GmailAddressList.parse(email), addresses.count == 1,
              addresses[0] == email.trimmingCharacters(in: .whitespaces),
              scheduled.timeIntervalSince1970.isFinite, scheduled > now else { return nil }
        if arrivalStart != nil || arrivalEnd != nil {
            guard let arrivalStart, let arrivalEnd, arrivalStart > now, arrivalEnd > arrivalStart,
                  arrivalEnd.timeIntervalSince1970.isFinite else { return nil }
        }
        customerID = customer.id
        recipient = addresses[0]
        self.type = type
        self.scheduled = scheduled
        self.arrivalStart = arrivalStart
        self.arrivalEnd = arrivalEnd
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened).timeZone(.specificName(.short))
        let when: String
        if let arrivalStart, let arrivalEnd {
            when = "Our arrival window is \(arrivalStart.formatted(style)) to \(arrivalEnd.formatted(style))."
        } else {
            when = "Your appointment is scheduled for \(scheduled.formatted(style))."
        }
        message = """
        Thank you for scheduling with GunnAire Heating and Air Conditioning.

        \(type.displayName) appointment confirmed
        \(when)

        Please reply to this email if you need to make a change.

        GunnAire Heating and Air Conditioning
        """
    }

    func matches(_ call: ServiceCall, now: Date = Date()) -> Bool {
        guard !call.isDeleted, call.status == .scheduled, call.technicianJobPresence == .scheduled,
              call.googleEventManagedByApp, call.googleEventConfirmedAt != nil,
              call.googleCalendarPendingAt == nil,
              call.googleEventID == GoogleCalendarScheduleSync.eventID(for: call.id) else { return false }
        return self == Self(customer: call.customer, type: call.type, scheduled: call.scheduledDate,
                            arrivalStart: call.promisedArrivalWindowStart,
                            arrivalEnd: call.promisedArrivalWindowEnd, now: now)
    }

    /// Do not automatically replay any earlier attempt, even an unconfirmed
    /// send recovered after a restart. An operator can review it in Gmail.
    static func alreadyAttempted(jobID: UUID, in history: [CustomerCommunication]) -> Bool {
        history.contains {
            $0.serviceCallID == jobID && $0.workflow == .appointmentConfirmation &&
            $0.direction == "outbound" && $0.channel == "email"
        }
    }

    private static var processing = Set<UUID>()

    func send(jobID: UUID, container: ModelContainer, auth: GoogleAuthManager,
              provider: WorkspaceProviderOperation) async -> String {
        guard Self.processing.insert(jobID).inserted else { return "Confirmation already in progress." }
        defer { Self.processing.remove(jobID) }
        do {
            try provider.check()
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let business = GmailBusinessContext(customerID: customerID, serviceCallID: jobID,
                                                workflow: .appointmentConfirmation)
            let sender = auth.signedInEmail
            try GmailSendWorkflow.requireAccess(context: context, business: business, sender: sender)
            let jobs = try context.fetch(FetchDescriptor<ServiceCall>(predicate: #Predicate { $0.id == jobID }))
            guard jobs.count == 1, let job = jobs.first, matches(job) else { throw GmailComposeError.changed }
            let history = try context.fetch(FetchDescriptor<CustomerCommunication>(
                predicate: #Predicate { $0.serviceCallID == jobID }))
            guard !Self.alreadyAttempted(jobID: jobID, in: history) else {
                return "A confirmation attempt is already recorded. Review customer history and Gmail Sent."
            }
            let outgoing = try GmailOutgoingMessage(to: recipient, subject: "GunnAire appointment confirmation",
                                                    body: message)
            let workflow = try await GmailSendWorkflow.prepare(auth: auth, context: context,
                message: outgoing, business: business, provider: provider, validateAccess: {
                    try GmailSendWorkflow.requireAccess(context: context, business: business, sender: sender)
                    guard self.matches(job) else { throw GmailComposeError.changed }
                })
            let result = await workflow.send()
            switch result.state {
            case .sent: return "Gmail accepted the appointment confirmation."
            case .reviewRequired: return result.message
            case .notSent: return "Confirmation not sent. " + result.message
            }
        } catch {
            return "Confirmation not sent. Review the appointment and Gmail connection before sending from the job."
        }
    }
}
