import AuthenticationServices
import SwiftUI

extension AccountProvider {
  var profileLabel: LocalizedStringKey {
    switch self {
    case .apple: "Apple · Sign up"
    case .google: "Google · Sign up"
    }
  }
}

struct ProviderButtons: View {
  @Environment(\.accountManager) private var account
  @Environment(\.colorScheme) private var scheme
  let vm: AuthViewModel
  let context: ASAuthorizationAppleIDButton.ButtonType

  var body: some View {
    VStack(spacing: 12) {
      if let provider = vm.pendingAccount {
        Button("Retry opening your account") { Task { await vm.signIn(provider, using: account) } }
          .buttonStyle(PassageButtonStyle())
          .accessibilityIdentifier("provider.retrySession")
        Button("Choose another account", action: vm.discardPendingSession)
          .buttonStyle(PassageButtonStyle(.quiet))
      } else {
        AppleProviderButton(type: context) {
          Task { await vm.signIn(.apple, using: account) }
        }
        .id(scheme)
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .accessibilityIdentifier("auth.apple")
        GoogleProviderButton(context: context) {
          Task { await vm.signIn(.google, using: account) }
        }
      }

      if context != .continue {
        HStack(spacing: 12) {
          line
          Text(context == .signIn ? "or log in with email" : "or sign up with email")
            .font(.subheadline)
            .foregroundStyle(Color.passageSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
          line
        }
      }
    }
    .disabled(vm.busy)
  }

  private var line: some View {
    Rectangle().fill(Color.passageTrack).frame(height: 1).accessibilityHidden(true)
  }
}

struct ProviderProfileView: View {
  let vm: AuthViewModel
  @Bindable var draft: ProviderDraft

  var body: some View {
    AuthForm(vm: vm, title: "Your Puctee profile", hint: "Friends will see your name and username.",
             provider: draft.identity.provider) {
      SignupPhotoPicker(vm: vm, compact: true)
      PassageField(label: "Name", id: "provider.name", value: $draft.displayName)
        .textContentType(.name)
        .disabled(vm.didRegister)
      PassageField(label: "Username", id: "provider.username", value: $draft.username)
        .textContentType(.username)
        .disabled(vm.didRegister)
        .onChange(of: draft.username) { vm.clearError() }
    } actions: {
      SignupActions(vm: vm, provider: true)
        .disabled(!draft.valid)
    }
  }
}

struct ProviderFailureView: View {
  let issue: ProviderIssue
  let retry: () -> Void
  let email: (Bool) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    let login = issue.failure == .emailInUse
    ScrollView {
      VStack(spacing: 14) {
        Image(systemName: "exclamationmark.circle")
          .font(.title)
          .foregroundStyle(Color.accentColor)
          .frame(width: 72, height: 72)
          .background(Color.passageWash, in: Circle())
          .accessibilityHidden(true)
        Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
        Text(detail).foregroundStyle(Color.passageSecondary)
        Button("Try again") {
          retry()
          dismiss()
        }
        .buttonStyle(PassageButtonStyle())
        .accessibilityIdentifier("provider.retry")
        Button(login ? "Log in" : "Sign up with email") {
          email(login)
          dismiss()
        }
        .buttonStyle(PassageButtonStyle(.secondary))
        .accessibilityIdentifier("provider.email")
        Button("Cancel") { dismiss() }
          .buttonStyle(PassageButtonStyle(.quiet))
          .accessibilityIdentifier("provider.cancel")
      }
      .foregroundStyle(Color.passageInk)
      .multilineTextAlignment(.center)
      .padding(24)
    }
    .scrollBounceBehavior(.basedOnSize)
    .presentationDetents(type.isAccessibilitySize ? [.large] : [.height(460), .large])
    .presentationDragIndicator(.visible)
    .presentationBackground(Color.passageTicket)
  }

  private var title: LocalizedStringKey {
    switch issue.provider {
    case .apple: "Couldn’t connect to Apple"
    case .google: "Couldn’t connect to Google"
    }
  }

  private var detail: LocalizedStringKey {
    switch issue.failure {
    case .verifiedEmailRequired:
      "A verified email is required. Try again or sign up with email."
    case .emailInUse:
      "This email is already in use. Log in with your original sign-in method."
    default:
      "Try again or use another sign-in method."
    }
  }
}
