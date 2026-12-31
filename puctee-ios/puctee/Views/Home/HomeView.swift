//
//  HomeView.swift
//  puctee
//
//  Created by kj on 5/9/25.
//

import SwiftUI

struct HomeView: View {
  @State private var showCreatePlanSheet = false
  @State private var selectedTab = HomePlanListTabView.ListTab.upcoming
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var accountDestination: HomeSideBarMenu.Destination?
  @State private var showSidebar = false
  @State private var pendingCreation: Plan?
  @State private var createdID: Int?
  @ObservedObject private var invitation = Invitation.shared
  @ObservedObject private var notifications = NotificationManager.shared
  
  @Environment(\.planManager) private var planManager
  @Environment(\.friendManager) private var friendManager
  @Environment(\.trustStatsManager) private var trustStatsManager
  @Environment(\.accountManager) private var accountManager
  
  // load data automatically only when homeview appears for the first time
  @State private var didAutoLoadOnAppear = false
  
  var body: some View {
    NavigationStack {
      ZStack(alignment: .bottomTrailing) {
        VStack(spacing: 0) {
          if !typeSize.isAccessibilitySize { header }
          ScrollView {
            VStack(spacing: 24) {
              if typeSize.isAccessibilitySize { header }
              HomePlanListTabView(selectedTab: $selectedTab)
                .padding(.horizontal, 20)
            }
            .padding(.vertical, 12)
          }
          .refreshable { await load(refresh: true) }
          .safeAreaInset(edge: .bottom, spacing: 0) {
            if !showSidebar { dock }
          }
        }
        .disabled(showSidebar)
        .accessibilityHidden(showSidebar)

        if showSidebar {
          Color.black.opacity(0.32).ignoresSafeArea()
            .onTapGesture { closeSidebar() }.accessibilityHidden(true)
            .transition(.opacity)
        }
        GeometryReader { geometry in
          if showSidebar {
            HomeSideBarMenu(close: closeSidebar) { destination in
              closeSidebar()
              accountDestination = destination
            }
            .frame(width: typeSize.isAccessibilitySize ? geometry.size.width - 28 : min(310, geometry.size.width - 36))
            .transition(reduceMotion ? .identity : .move(edge: .leading))
          }
        }
        .allowsHitTesting(showSidebar)
      }
      .background(Color.passageCanvas.ignoresSafeArea())
      .navigationBarHidden(true)
      .navigationDestination(isPresented: $notifications.showInbox) { NotificationListView() }
      .navigationDestination(item: $notifications.planDestination) { id in
        PlanDetailView(id: id)
      }
      .navigationDestination(item: $invitation.destination) { id in
        PlanDetailView(id: id)
      }
      .navigationDestination(item: $createdID) { id in
        PlanDetailView(id: id, confirmCreation: true)
      }
      .navigationDestination(item: $accountDestination) { destination in
        switch destination {
        case .profile:
          UserProfileView(userProfileType: .me {
            selectedTab = .past
            accountDestination = nil
          })
        case .settings: SettingView()
        case .search: FriendSearchView()
        }
      }
      .task {
        guard !didAutoLoadOnAppear else { return }
        await load()
        if !Task.isCancelled { didAutoLoadOnAppear = true }
      }
      .onChange(of: accountManager.isAuthenticated) { _, isAuthed in
        if !isAuthed { didAutoLoadOnAppear = false }
      }
    }
    .sheet(isPresented: $showCreatePlanSheet, onDismiss: {
      if let pendingCreation {
        selectedTab = .upcoming
        createdID = pendingCreation.id
        self.pendingCreation = nil
      }
    }) {
      PlanEditorView { pendingCreation = $0 }
    }
  }

  private func closeSidebar() {
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { showSidebar = false }
  }

  private var header: some View {
    HomeHeader(showSidebar: $showSidebar) { accountDestination = .profile }
  }

  private var dock: some View {
    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6))
                                              : AnyLayout(HStackLayout(spacing: 12))
    return layout {
      Button { invitation.enterCode() } label: {
        Label("Join", systemImage: "number")
      }
      .buttonStyle(PassageButtonStyle(.secondary))
      .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
      .accessibilityIdentifier("plans.enterCode")
      Button { showCreatePlanSheet = true } label: {
        Label("Create plan", systemImage: "plus")
      }
      .buttonStyle(PassageButtonStyle())
      .accessibilityIdentifier("plans.create")
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
    .background(Color.passageCanvas)
    .overlay(alignment: .top) { Divider() }
  }

  private func load(refresh: Bool = false) async {
    async let schedule: Void = planManager.fetchPlans()
    async let invites: Void = friendManager.fetchReceivedInvites()
    async let trust: Void = trustStatsManager.fetchTrustStats(for: accountManager, refresh: refresh)
    async let unread: Void = notifications.messages.fetchUnread()
    _ = await (schedule, invites, trust, unread)
  }
}

#Preview {
  HomeView()
}
