import SwiftUI

struct PassageDialog<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    GeometryReader { proxy in
      ScrollView {
        content
          .padding(22)
          .frame(maxWidth: .infinity)
          .foregroundStyle(Color.passageInk)
          .background {
            RoundedRectangle(cornerRadius: 26).fill(Color.passageTicket)
              .shadow(color: .black.opacity(0.08), radius: 18, y: 8)
          }
          .padding(20)
          .frame(minHeight: proxy.size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .background(Color.black.opacity(0.36).ignoresSafeArea())
    .accessibilityAddTraits(.isModal)
  }
}

extension ArrivalReminder {
  func plan(in plans: [Plan]) -> Plan? {
    plans.first {
      $0.id == planId && $0.startTime == startTime && $0.access(for: userId, at: .now) != .unavailable
    }
  }
}

struct ArrivalPrompt: View {
  let reminder: ArrivalReminder
  @EnvironmentObject private var arrivals: ArrivalCheckCoordinator
  @Environment(\.planManager) private var plans
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let reason = arrivals.retryReasons[reminder.planId]
    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
                                              : AnyLayout(HStackLayout())
    PassageDialog {
      VStack(alignment: .leading, spacing: 18) {
        layout {
          Text("Arrival").font(.caption.bold()).tracking(1.4).textCase(.uppercase)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(timerInterval: reminder.startTime...reminder.deadline, countsDown: true)
            .font(.title2.bold()).monospacedDigit().multilineTextAlignment(.trailing)
            .accessibilityLabel("Time left to check in")
            .accessibilityValue(Text(timerInterval: reminder.startTime...reminder.deadline, countsDown: true))
            .accessibilityIdentifier("arrival.remaining")
        }
        .foregroundStyle(Color(.accent))
        Text(reason == nil ? "Check in now?" : "Try checking in again?")
          .font(.title.bold()).accessibilityAddTraits(.isHeader)
        Divider()
        HStack(spacing: 12) {
          Image(systemName: "mappin.and.ellipse").foregroundStyle(Color(.accent)).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 4) {
            if let place = reminder.plan(in: plans.myPlans)?.location.name {
              Text(place).font(.headline)
            }
            Text("\(reminder.title) · \(reminder.startTime, style: .time)")
              .font(.subheadline).foregroundStyle(Color.passageSecondary)
          }
        }
        .accessibilityElement(children: .combine)
        Divider()
        Group {
          if let reason { Text(reason) }
          else { Text("Use your current location for this check-in. You have one minute from the start time.") }
        }
        .foregroundStyle(Color.passageSecondary)
        .fixedSize(horizontal: false, vertical: true)
        VStack(spacing: 8) {
          Button(reason == nil ? "Check in" : "Retry") { arrivals.respond(to: reminder, confirm: true) }
            .buttonStyle(PassageButtonStyle())
            .accessibilityIdentifier("arrival.confirm")
          Button("Decline", role: .cancel) { arrivals.respond(to: reminder, confirm: false) }
            .buttonStyle(PassageButtonStyle(.quiet))
            .accessibilityIdentifier("arrival.decline")
        }
      }
    }
  }
}

struct ArrivalNotice: View {
  let notice: ArrivalCheckCoordinator.Notice
  @EnvironmentObject private var arrivals: ArrivalCheckCoordinator
  @Environment(\.openURL) private var openURL

  var body: some View {
    PassageDialog {
      VStack(spacing: 18) {
        Text("Arrival check-in").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        Text(notice.text).foregroundStyle(Color.passageSecondary)
        if notice.settings != nil, let url = URL(string: UIApplication.openSettingsURLString) {
          Button("Open Settings") {
            arrivals.dismissNotice(notice.id, openingSettings: true)
            openURL(url)
          }.buttonStyle(PassageButtonStyle())
        }
        Button("Close") { arrivals.dismissNotice(notice.id) }
          .buttonStyle(PassageButtonStyle(notice.settings != nil ? .quiet : .primary))
      }
    }
  }
}

struct ArrivalReadStatus: View {
  let reading: ArrivalCheckCoordinator.Reading
  @EnvironmentObject private var arrivals: ArrivalCheckCoordinator

  var body: some View {
    PassageDialog {
      VStack(spacing: 16) {
        Text("My check-in result").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        Text(reading.reminder.title).foregroundStyle(Color.passageSecondary)
        switch reading.status {
        case .loading:
          ProgressView("Loading result…")
        case .pending:
          Text("Your result isn’t ready yet. Try again in a moment.")
            .accessibilityIdentifier("arrival.pending")
        case .failed:
          Text("Couldn’t load your result. Check your connection and try again.")
            .accessibilityIdentifier("arrival.readFailed")
        case .unavailable:
          Text("This result is no longer available.")
            .accessibilityIdentifier("arrival.unavailable")
        }
        if reading.status == .failed || reading.status == .pending {
          Button("Retry") { arrivals.openResult(reading.reminder) }
            .buttonStyle(PassageButtonStyle())
            .accessibilityIdentifier("arrival.retryResult")
        }
        Button("Close") { arrivals.closeResult() }
          .buttonStyle(PassageButtonStyle(.quiet))
          .accessibilityIdentifier("arrival.close")
      }
      .multilineTextAlignment(.center)
    }
  }
}
