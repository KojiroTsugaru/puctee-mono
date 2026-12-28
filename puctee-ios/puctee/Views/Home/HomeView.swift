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
  @State private var showProfile = false
  @State private var showSidebar = false
  @State private var pendingCreation: Plan?
  @State private var createdID: Int?
  @ObservedObject private var invitation = Invitation.shared
  @ObservedObject private var notifications = NotificationManager.shared
  
  @Environment(\.planManager) private var planManager
  @Environment(\.friendManager) private var friendManager
  @Environment(\.trustStatsManager) private var trustStatsManager
  @Environment(\.accountManager) private var accountManager
  @Environment(\.colorScheme) private var colorScheme
  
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
          .safeAreaInset(edge: .bottom, spacing: 0) { dock }
        }
        .disabled(showSidebar)
        .accessibilityHidden(showSidebar)

        if showSidebar {
          Color.black.opacity(0.4)
            .ignoresSafeArea()
            .onTapGesture {
              withAnimation(.easeInOut) {
                showSidebar = false
              }
            }
        }
        
        HomeSideBarMenu {
          showSidebar = false
          showProfile = true
        }
          .frame(width: UIScreen.main.bounds.width * 0.6)
          .background(colorScheme == .dark ? Color.black : Color.white)
          .offset(x: showSidebar ? -UIScreen.main.bounds.width * 0.4 : -UIScreen.main.bounds.width)
          .animation(reduceMotion ? nil : .easeInOut, value: showSidebar)
          .accessibilityHidden(!showSidebar)
      }
      .background(Color.passageCanvas.ignoresSafeArea())
      .navigationBarHidden(true)
      .navigationDestination(isPresented: $notifications.showInbox) { NotificationListView() }
      .navigationDestination(item: $invitation.destination) { id in
        PlanDetailView(id: id)
      }
      .navigationDestination(item: $createdID) { id in
        PlanDetailView(id: id, confirmCreation: true)
      }
      .navigationDestination(isPresented: $showProfile) {
        UserProfileView(userProfileType: .me {
          selectedTab = .past
          showProfile = false
        })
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

  private var header: some View {
    HomeHeader(showSidebar: $showSidebar) { showProfile = true }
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
