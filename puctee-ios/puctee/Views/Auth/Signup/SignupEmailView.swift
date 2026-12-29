import SwiftUI

struct SignupEmailView: View {
  @Bindable var vm: AuthViewModel

  var body: some View {
    AuthForm(vm: vm, title: "What’s your email?", hint: "You’ll use it to log in.", step: 3) {
      PassageField(label: "Email", id: "signup.email", value: $vm.email)
        .keyboardType(.emailAddress).textContentType(.emailAddress)
        .onChange(of: vm.email) { vm.clearError() }
        .submitLabel(.next).onSubmit(check)
    } actions: {
      Button("Next", action: check)
        .disabled(vm.email.trimmed.isEmpty)
        .accessibilityIdentifier("signup.next")
    }
  }

  private func check() { Task { await vm.checkEmail() } }
}
