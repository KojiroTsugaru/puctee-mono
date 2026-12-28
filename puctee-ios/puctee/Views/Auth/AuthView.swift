import SwiftUI

struct AuthView: View {
  @State private var vm = AuthViewModel()

  var body: some View {
    NavigationStack(path: $vm.path) {
      AuthRootView(vm: vm)
        .navigationDestination(for: AuthViewModel.Step.self) { step in
          switch step {
          case .signupName: SignupNameView(vm: vm)
          case .signupUserId: SignupUsernameView(vm: vm)
          case .signupEmail: SignupEmailView(vm: vm)
          case .signupPassword: SignupPasswordView(vm: vm)
          case .signupProfileIcon: SignupProfileIconView(vm: vm)
          case .login: LoginView(vm: vm)
          }
        }
    }
  }
}

struct AuthForm<Fields: View, Actions: View>: View {
  let vm: AuthViewModel
  let title: LocalizedStringKey
  let hint: LocalizedStringKey
  var step: Int?
  @ViewBuilder let fields: Fields
  @ViewBuilder let actions: Actions

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        if let step, step > 1 {
          VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
              ForEach(1...5, id: \.self) { index in
                Capsule().fill(index <= step ? Color.accentColor : .passageTrack)
                  .frame(height: 4)
              }
            }
            .accessibilityHidden(true)
            stepLabel(step)
          }
        }
        VStack(alignment: .leading, spacing: 8) {
          Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
          Text(hint).foregroundStyle(Color.passageSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)

        PassageTicket {
          VStack(alignment: .leading, spacing: 16) {
            if step == 1 { stepLabel(1) }
            fields.disabled(vm.busy)
            if let message = vm.error {
              Text(message)
                .foregroundStyle(Color.accentColor)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("auth.error")
                .onAppear { AccessibilityNotification.Announcement(message).post() }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(18)
        } footer: {
          VStack(spacing: 10) {
            if let work = vm.work {
              ProgressView { Text(work.label) }.accessibilityIdentifier("auth.progress")
            } else {
              actions
            }
          }
          .buttonStyle(PassageButtonStyle())
          .padding(16)
        }
        if step == 1 { AuthLegalNotice() }
      }
      .padding(.horizontal, 24)
      .padding(.vertical, 20)
    }
    .scrollDismissesKeyboard(.interactively)
    .foregroundStyle(Color.passageInk)
    .background(Color.passageCanvas.ignoresSafeArea())
    .navigationTitle(step == nil ? "Log in" : "Puctee")
    .toolbar(.visible, for: .navigationBar)
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(vm.didRegister || (vm.busy && vm.work != .checking))
  }

  private func stepLabel(_ step: Int) -> some View {
    Text("Step \(step) of 5")
      .textCase(.uppercase)
      .tracking(1.2)
      .font(.caption.bold())
      .foregroundStyle(Color.accentColor)
  }
}

struct AuthField: View {
  let label: LocalizedStringKey
  let id: String
  @Binding var value: String
  var secure = false
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(label).font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.passageSecondary)
        .accessibilityHidden(true)
      Group {
        if secure {
          SecureField(label, text: $value)
        } else {
          TextField(label, text: $value)
        }
      }
      .accessibilityIdentifier(id)
      .focused($focused)
      .autocorrectionDisabled()
      .textInputAutocapitalization(.never)
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .frame(minHeight: 48)
      .overlay(RoundedRectangle(cornerRadius: 11)
        .stroke(focused ? Color.accentColor : .passageSecondary.opacity(0.55),
                lineWidth: focused ? 2 : 1))
    }
  }
}

#Preview { AuthView() }
