import SwiftUI

struct SignupPasswordView: View {
  @Bindable var vm: AuthViewModel

  var body: some View {
    AuthForm(vm: vm, title: "Create a password",
             hint: "Use 8 or more characters with uppercase and lowercase letters and a number.", step: 4) {
      PassageField(label: "Password", id: "signup.password", value: $vm.password, secure: true)
        .textContentType(.newPassword)
      PassageField(label: "Confirm password", id: "signup.confirm", value: $vm.confirmation, secure: true)
        .textContentType(.newPassword)
        .submitLabel(.next).onSubmit(advance)
      if !vm.confirmation.isEmpty && !vm.matches {
        Text("The passwords don’t match.").foregroundStyle(Color.accentColor)
          .accessibilityIdentifier("signup.mismatch")
      }
    } actions: {
      Button("Next", action: advance)
        .accessibilityIdentifier("signup.next")
        .disabled(!vm.validPassword || !vm.matches)
    }
  }

  private func advance() {
    if vm.path.last == .signupPassword && vm.validPassword && vm.matches {
      vm.path.append(.signupProfileIcon)
    }
  }
}
