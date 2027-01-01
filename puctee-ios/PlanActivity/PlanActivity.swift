import ActivityKit
import SwiftUI
import WidgetKit

private typealias Context = ActivityViewContext<UpcomingPlanAttributes>

@main
struct PlanActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: UpcomingPlanAttributes.self) { context in
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          mark(24)
          PhaseLabel(context: context)
          Spacer(minLength: 4)
          Countdown(context: context)
        }
        Details(context: context)
      }
      .padding()
      .widgetURL(context.attributes.url)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) { mark(24) }
        DynamicIslandExpandedRegion(.center) { PhaseLabel(context: context) }
        DynamicIslandExpandedRegion(.trailing) { Countdown(context: context) }
        DynamicIslandExpandedRegion(.bottom) {
          Details(context: context).padding(.horizontal, 6)
        }
      } compactLeading: {
        mark(18)
      } compactTrailing: {
        Countdown(context: context, compact: true)
      } minimal: {
        mark(18)
      }
      .widgetURL(context.attributes.url)
    }
  }

  private func mark(_ size: CGFloat) -> some View {
    Image("PassageMark").resizable().frame(width: size, height: size)
      .accessibilityLabel("Puctee")
  }
}

private struct Details: View {
  let context: Context
  var body: some View {
    let state = context.state
    VStack(alignment: .leading, spacing: 3) {
      Text(verbatim: state.title).font(.headline)
      HStack(spacing: 5) {
        Text(state.date, style: .time).fixedSize()
        Text(verbatim: state.location).truncationMode(.tail)
      }.font(.caption).foregroundStyle(.secondary)
    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct PhaseLabel: View {
  let context: Context

  var body: some View {
    label.font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.75)
  }

  @ViewBuilder private var label: some View {
    if context.isStale {
      Text("Open plan")
    } else {
      switch context.state.phase {
      case .checkIn: Text("Tap to check in")
      case .confirmed: Text("Checked in ✓")
      case .starting: Text("Starting now")
      case .upcoming: Text("Starts in")
      case .ended: Text("Open plan")
      }
    }
  }
}

private struct Countdown: View {
  let context: Context
  var compact = false

  var body: some View {
    let state = context.state
    if let end = state.deadline, !context.isStale {
      Text(timerInterval: state.date.addingTimeInterval(-900)...end, countsDown: true, showsHours: false)
        .monospacedDigit().font(compact ? .caption : .title3.bold())
        .frame(width: compact ? 43 : 70).minimumScaleFactor(0.75)
        .foregroundStyle(Color("AccentColor"))
        .accessibilityLabel(state.phase == .checkIn ? Text("Tap to check in") : Text("Starts in"))
    } else {
      Image(systemName: state.phase == .confirmed ? "checkmark.circle.fill" : "clock")
    }
  }
}

#if DEBUG
#Preview("Upcoming plan", as: .content, using: UpcomingPlanAttributes(
  occurrence: "preview", planID: 1, recipient: 2
)) {
  PlanActivity()
} contentStates: {
  UpcomingPlanAttributes.ContentState(phase: .upcoming, title: "Dinner with friends",
    location: "Shibuya Station", start: Int(Date.now.timeIntervalSince1970) + 900,
    milestone: 900, arrivalEnabled: true)
  UpcomingPlanAttributes.ContentState(phase: .checkIn, title: "Dinner with friends",
    location: "Shibuya Station", start: Int(Date.now.timeIntervalSince1970) - 1,
    milestone: 0, arrivalEnabled: true)
  UpcomingPlanAttributes.ContentState(phase: .confirmed, title: "Dinner with friends",
    location: "Shibuya Station", start: Int(Date.now.timeIntervalSince1970) - 30,
    milestone: 0, arrivalEnabled: true)
}
#endif
