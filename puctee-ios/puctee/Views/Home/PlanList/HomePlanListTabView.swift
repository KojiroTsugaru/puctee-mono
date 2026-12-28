import SwiftUI

struct HomePlanListTabView: View {
  enum ListTab: CaseIterable { case upcoming, past }
  @Binding var selectedTab: ListTab
  @Environment(\.planManager) private var plans
  @ObservedObject private var arrivals = ArrivalCheckCoordinator.shared
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let schedule = plans.schedule(at: plans.scheduleTime, reminders: arrivals.scheduledPlanIDs)
    VStack(alignment: .leading, spacing: 16) {
      ViewThatFits(in: .horizontal) {
        HStack {
          heading.fixedSize()
          Spacer()
          tabs(pending: !schedule.pending.isEmpty).fixedSize()
        }
        VStack(alignment: .leading, spacing: 10) {
          heading
          tabs(pending: !schedule.pending.isEmpty)
        }
      }
      if plans.loading && plans.hasSnapshot {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
          .accessibilityLabel("Loading plans…")
      }
      if plans.loadFailed {
        VStack(spacing: 10) {
          Text(plans.hasSnapshot ? "Couldn’t refresh plans." : "Couldn’t load plans.")
          Button("Retry") { Task { await plans.fetchPlans() } }
            .buttonStyle(PassageButtonStyle(.secondary))
            .accessibilityIdentifier("schedule.retry")
        }
      } else if !plans.hasSnapshot {
        ProgressView("Loading plans…")
          .frame(maxWidth: .infinity, minHeight: 140)
          .accessibilityIdentifier("schedule.loading")
      }
      if plans.hasSnapshot || !plans.myPlans.isEmpty {
        switch selectedTab {
        case .upcoming:
          if let first = schedule.future.first { PlanTicket(plan: first, opensDetail: true) }
          if schedule.future.isEmpty && schedule.inProgress.isEmpty { HomePlanEmptyView(tab: .upcoming) }
          PlanRows("In progress", plans: schedule.inProgress)
          PlanRows("Later", plans: Array(schedule.future.dropFirst()))
        case .past:
          if schedule.past.isEmpty { HomePlanEmptyView(tab: .past) }
          PlanRows("Pending penalties", plans: schedule.pending)
          PlanRows("Completed & cancelled", plans: schedule.history)
        }
      }
    }
    .foregroundStyle(Color.passageInk)
  }

  private var heading: some View {
    Text(selectedTab == .past ? "Past plans" : "Up next")
      .font(.title.bold())
      .accessibilityAddTraits(.isHeader)
  }

  private func tabs(pending: Bool) -> some View {
    let layout = typeSize >= .accessibility3 ? AnyLayout(VStackLayout(spacing: 0))
                                             : AnyLayout(HStackLayout(spacing: 0))
    return layout {
      ForEach(ListTab.allCases, id: \.self) { tab in
        Button {
          selectedTab = tab
        } label: {
          HStack(spacing: 4) {
            Text(tab == .past ? "Past" : "Upcoming").font(.subheadline.bold())
            if tab == .past && pending {
              Image(systemName: "exclamationmark.circle").font(.caption)
                .foregroundStyle(Color(.accent)).accessibilityLabel("Pending penalties")
            }
          }
          .foregroundStyle(selectedTab == tab ? Color.passageInk : .passageSecondary)
          .padding(.horizontal, 12)
          .frame(maxWidth: .infinity, minHeight: 44)
          .background(selectedTab == tab ? Color.passageTicket : .clear,
                      in: RoundedRectangle(cornerRadius: 12))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(tab == .past ? "schedule.past" : "schedule.upcoming")
        .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
      }
    }
    .padding(3)
    .background(Color.passageTrack, in: RoundedRectangle(cornerRadius: 15))
  }
}

struct PlanRows: View {
  let title: LocalizedStringKey
  let plans: [Plan]

  init(_ title: LocalizedStringKey, plans: [Plan]) {
    self.title = title
    self.plans = plans
  }

  var body: some View {
    if !plans.isEmpty {
      LazyVStack(alignment: .leading, spacing: 0) {
        Text(title)
          .font(.title3.bold())
          .padding(.top, 6)
          .padding(.bottom, 4)
          .accessibilityAddTraits(.isHeader)
        ForEach(plans, id: \.id) { plan in
          if plan.id != plans.first?.id { Divider() }
          NavigationLink { PlanDetailView(id: plan.id) } label: {
            PlanListCellView(plan: plan)
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("schedule.row.\(plan.id)")
        }
      }
    }
  }
}
