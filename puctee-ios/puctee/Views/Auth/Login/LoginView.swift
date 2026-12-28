import SwiftUI

struct LoginView: View {
  @Environment(\.accountManager) private var account
  @Bindable var vm: AuthViewModel

  var body: some View {
    AuthForm(vm: vm, title: "Welcome back", hint: "Your next meetup is waiting.") {
      PassageField(label: "Email", id: "login.email", value: $vm.loginEmail)
        .keyboardType(.emailAddress).textContentType(.username)
        .onChange(of: vm.loginEmail) { vm.clearError() }
      PassageField(label: "Password", id: "login.password", value: $vm.loginPassword, secure: true)
        .textContentType(.password)
        .onChange(of: vm.loginPassword) { vm.clearError() }
        .submitLabel(.go).onSubmit(login)
    } actions: {
      Button("Log in", action: login)
        .disabled(!vm.canLogin)
        .accessibilityIdentifier("login.submit")
    }
  }

  private func login() { Task { await vm.login(using: account) } }
}
