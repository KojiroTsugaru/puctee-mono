import SwiftUI

struct ArrivalResultPage: View {
  let reminder: ArrivalReminder
  let result: LocationCheckResponse
  let onNext: () -> Void
  @Environment(\.planManager) private var plans
  @Environment(\.locale) private var locale

  private var heading: LocalizedStringKey {
    if result.isArrived { return "Right on time!" }
    return result.distance == nil ? "Missed check-in" : "Marked late"
  }

  var body: some View {
    let plan = reminder.plan(in: plans.myPlans)
    let color: Color = result.isArrived ? .passageSuccess : Color(.accent)
    VStack(spacing: 16) {
      Image(systemName: result.isArrived ? "checkmark" : "clock.badge.exclamationmark")
        .font(.title).foregroundStyle(color)
        .frame(width: 72, height: 72)
        .background(color.opacity(0.13), in: Circle())
        .accessibilityHidden(true)
      Text(heading)
        .font(.title.bold()).accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(result.distance == nil ? "arrival.missed" : "arrival.recorded")
      VStack(spacing: 4) {
        Text(reminder.title)
        if let place = plan?.location.name { Text(place).accessibilityIdentifier("arrival.place") }
      }
      .foregroundStyle(Color.passageSecondary)
      if result.isArrived || result.distance == nil {
        VStack(spacing: 4) {
          Text("Scheduled start").font(.caption.bold()).foregroundStyle(Color.passageSecondary)
          Text(reminder.startTime, style: .time)
            .font(.largeTitle.bold()).monospacedDigit().foregroundStyle(Color(.accent))
        }
        .accessibilityElement(children: .combine)
      }
      if let distance = result.distance {
        let meters = Measurement(value: distance * 1000, unit: UnitLength.meters)
        let value = meters.formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                                   numberFormatStyle: .number.precision(.fractionLength(0))).locale(locale))
        Text("\(value) from the meeting point")
          .font(result.isArrived ? .subheadline : .title2.bold())
          .foregroundStyle(result.isArrived ? Color.passageSecondary : Color(.accent))
          .accessibilityIdentifier("arrival.distance")
      }
      if plan?.viewerPenaltyStatus == .required, let penalty = plan?.penalties?.first {
        Text("Late penalty · \(penalty.content)").font(.subheadline).foregroundStyle(Color.passageSecondary)
          .accessibilityIdentifier("arrival.penalty")
      }
      Button(action: onNext) {
        HStack { Text("Next"); Image(systemName: "arrow.right").accessibilityHidden(true) }
      }
      .buttonStyle(PassageButtonStyle())
      .accessibilityIdentifier("arrival.next")
    }
  }
}
