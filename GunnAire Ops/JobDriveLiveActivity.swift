//
//  JobDriveLiveActivity.swift
//  GunnAire Ops
//
//  Starts the drive card when a technician marks a job En Route on this
//  device, and ends it once that job is no longer en route (arrived, done,
//  cancelled, deleted or reassigned elsewhere). The card is a Live Activity;
//  iOS 26 shows it on the CarPlay Dashboard without a CarPlay entitlement.
//  Mac Catalyst has no Live Activities, so everything here is a no-op there.
//

import Combine
import Foundation
import SwiftData
import SwiftUI
#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit
#endif

/// Pure decisions, kept free of ActivityKit and SwiftData so they are unit
/// tested on every CI platform.
nonisolated enum JobDriveCardPolicy {
    /// How long after the estimated arrival the system may mark the card stale.
    static let staleAfterExpectedArrival: TimeInterval = 2 * 60 * 60

    static func content(
        customerName: String,
        siteAddress: String?,
        customerAddress: String?,
        expectedArrival: Date
    ) -> JobDriveCardContent {
        JobDriveCardContent(
            customerName: customerName,
            destinationLine: destinationLine(siteAddress) ?? destinationLine(customerAddress),
            expectedArrival: expectedArrival
        )
    }

    /// Collapses a stored multi-line address into one line for a small card.
    static func destinationLine(_ address: String?) -> String? {
        guard let address else { return nil }
        let parts = address
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: ", ")
    }

    static func staleDate(expectedArrival: Date) -> Date {
        expectedArrival.addingTimeInterval(staleAfterExpectedArrival)
    }

    /// A card stays only while its job still exists and is en route.
    static func keepsCard(jobExists: Bool, jobIsEnRoute: Bool) -> Bool {
        jobExists && jobIsEnRoute
    }
}

enum JobDriveLiveActivity {
    /// Call after an En Route update has been saved.
    static func start(for call: ServiceCall, expectedArrival: Date) {
        #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let content = JobDriveCardPolicy.content(
            customerName: call.customerDisplayName,
            siteAddress: call.siteAddress,
            customerAddress: call.customer?.address,
            expectedArrival: expectedArrival
        )
        let activityContent = ActivityContent(
            state: content,
            staleDate: JobDriveCardPolicy.staleDate(expectedArrival: expectedArrival)
        )
        let jobID = call.id.uuidString
        let running = Activity<JobDriveActivityAttributes>.activities
        if let existing = running.first(where: { $0.attributes.jobID == jobID }) {
            Task { await existing.update(activityContent) }
            return
        }
        do {
            _ = try Activity.request(
                attributes: JobDriveActivityAttributes(jobID: jobID),
                content: activityContent,
                pushType: nil
            )
        } catch {
            // The card is a convenience. The En Route update is already saved.
        }
        #endif
    }

    /// Ends every card whose job is gone or no longer en route.
    static func reconcile(in context: ModelContext) {
        #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        for activity in Activity<JobDriveActivityAttributes>.activities {
            let call = UUID(uuidString: activity.attributes.jobID).flatMap { serviceCall(id: $0, in: context) }
            let keep = JobDriveCardPolicy.keepsCard(
                jobExists: call != nil,
                jobIsEnRoute: call?.technicianJobPresence == .enRoute
            )
            if !keep {
                Task { await activity.end(nil, dismissalPolicy: .immediate) }
            }
        }
        #endif
    }

    private static func serviceCall(id: UUID, in context: ModelContext) -> ServiceCall? {
        var descriptor = FetchDescriptor<ServiceCall>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let call = try? context.fetch(descriptor).first, !call.isDeleted else { return nil }
        return call
    }
}

/// Keeps running drive cards in step with saved job changes from any screen,
/// and when the app becomes active (CloudKit may have delivered an arrival
/// recorded on another device).
private struct JobDriveLiveActivitySync: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    let container: ModelContainer

    func body(content: Content) -> some View {
        content
            .onReceive(
                NotificationCenter.default
                    .publisher(for: ModelContext.didSave)
                    .receive(on: DispatchQueue.main)
            ) { _ in
                JobDriveLiveActivity.reconcile(in: container.mainContext)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    JobDriveLiveActivity.reconcile(in: container.mainContext)
                }
            }
    }
}

extension View {
    func jobDriveLiveActivitySync(container: ModelContainer) -> some View {
        modifier(JobDriveLiveActivitySync(container: container))
    }
}
