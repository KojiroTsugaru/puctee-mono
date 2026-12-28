import SwiftUI

struct SignupNameView: View {
  @Bindable var vm: AuthViewModel

  var body: some View {
    AuthForm(vm: vm, title: "Create your account", hint: "Choose how to join Puctee.", step: 1) {
      PassageField(label: "Name", id: "signup.name", value: $vm.displayName)
        .textContentType(.name)
        .submitLabel(.next).onSubmit(vm.advanceName)
    } actions: {
      Button("Next", action: vm.advanceName)
        .accessibilityIdentifier("signup.next")
        .disabled(vm.displayName.trimmed.isEmpty)
    }
  }
}
