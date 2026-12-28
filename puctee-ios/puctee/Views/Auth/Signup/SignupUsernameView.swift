import SwiftUI

struct SignupUsernameView: View {
  @Bindable var vm: AuthViewModel

  var body: some View {
    AuthForm(vm: vm, title: "Choose a username", hint: "Friends can find you with this name.", step: 2) {
      PassageField(label: "Username", id: "signup.username", value: $vm.username)
        .onChange(of: vm.username) { vm.clearError() }
        .submitLabel(.next).onSubmit(check)
    } actions: {
      Button("Next", action: check)
        .disabled(vm.username.trimmed.isEmpty)
        .accessibilityIdentifier("signup.next")
    }
  }

  private func check() { Task { await vm.checkUsername() } }
}
