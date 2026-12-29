import SwiftUI

struct RootView: View {
  @Environment(\.accountManager) private var accountManager
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Group {
      if !accountManager.didRestoreSession {
        PassageLaunch()
      } else if accountManager.isAuthenticated, let user = accountManager.currentUser {
        HomeView().id(user.id)
      } else {
        AuthView()
      }
    }
    .background(Color.passageCanvas.ignoresSafeArea())
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: accountManager.didRestoreSession)
    .task { await accountManager.restoreSession() }
  }
}

struct PassageLaunch: View {
  var body: some View {
    VStack(spacing: 20) {
      PassageMark(size: 92)
      Text("Puctee").font(.title.bold())
    }
    .foregroundStyle(Color.passageInk)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.passageCanvas.ignoresSafeArea())
  }
}

#Preview { PassageLaunch() }
