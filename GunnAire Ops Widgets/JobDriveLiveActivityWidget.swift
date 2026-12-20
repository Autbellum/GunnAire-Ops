//
//  JobDriveLiveActivityWidget.swift
//  GunnAire Ops Widgets
//
//  Lock Screen, Dynamic Island and the small family that iOS 26 shows on the
//  CarPlay Dashboard (and in the Apple Watch Smart Stack).
//

import ActivityKit
import SwiftUI
import WidgetKit

@main
struct GunnAireOpsWidgets: WidgetBundle {
    var body: some Widget {
        JobDriveLiveActivityWidget()
    }
}

struct JobDriveLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JobDriveActivityAttributes.self) { context in
            JobDriveCardView(content: context.state, isStale: context.isStale)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("En route", systemImage: "car.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("About \(Text(context.state.expectedArrival, style: .time))")
                        .font(.caption)
                        .monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.customerName)
                            .font(.headline)
                            .lineLimit(1)
                        if let destination = context.state.destinationLine {
                            Text(destination)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: "car.fill")
                    .foregroundStyle(.orange)
            } compactTrailing: {
                Text(context.state.expectedArrival, style: .time)
                    .monospacedDigit()
            } minimal: {
                Image(systemName: "car.fill")
                    .foregroundStyle(.orange)
            }
        }
        .supplementalActivityFamilies([.small])
    }
}

/// One view for the Lock Screen (medium) and the small family used by the
/// CarPlay Dashboard and Apple Watch.
struct JobDriveCardView: View {
    @Environment(\.activityFamily) private var activityFamily
    let content: JobDriveCardContent
    let isStale: Bool

    var body: some View {
        switch activityFamily {
        case .small:
            VStack(alignment: .leading, spacing: 2) {
                Label("Next job", systemImage: "car.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                Text(content.customerName)
                    .font(.headline)
                    .lineLimit(1)
                if let destination = content.destinationLine {
                    Text(destination)
                        .font(.caption)
                        .lineLimit(1)
                }
                arrivalText
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "car.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text("En route to")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(content.customerName)
                        .font(.headline)
                        .lineLimit(1)
                    if let destination = content.destinationLine {
                        Text(destination)
                            .font(.subheadline)
                            .lineLimit(2)
                    }
                    arrivalText
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding()
        }
    }

    @ViewBuilder
    private var arrivalText: some View {
        if isStale {
            Text("Arrival estimate has passed")
        } else {
            Text("Arrive about \(Text(content.expectedArrival, style: .time))")
                .monospacedDigit()
        }
    }
}
