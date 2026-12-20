//
//  JobDriveActivityAttributes.swift
//  Shared by the GunnAire Ops app and the GunnAire Ops Widgets extension.
//
//  The drive card is a Live Activity. Since iOS 26 the system also shows a
//  Live Activity's small family on the CarPlay Dashboard, which needs no
//  CarPlay entitlement. It is display-only in the car: only an approved
//  CarPlay app can be opened from it there.
//

import Foundation
#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit
#endif

/// What the drive card shows. Kept to the minimum a technician needs while
/// driving: who, roughly where, and the staff-selected arrival estimate. It
/// carries no phone number, notes, prices or other customer detail.
nonisolated struct JobDriveCardContent: Codable, Hashable, Sendable {
    var customerName: String
    /// One-line job-site address, or nil when the job has none.
    var destinationLine: String?
    /// Marked time plus the estimate the technician picked. It does not use
    /// GPS or live traffic, so the card always says "about".
    var expectedArrival: Date
}

nonisolated struct JobDriveActivityAttributes: Codable, Hashable, Sendable {
    /// `ServiceCall.id` as a string, so the app can match a running card to
    /// its job and end it once the job is no longer en route.
    var jobID: String
}

#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
extension JobDriveActivityAttributes: ActivityAttributes {
    typealias ContentState = JobDriveCardContent
}
#endif
