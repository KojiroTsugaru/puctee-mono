import SwiftUI

struct SignupNameView: View {
  @Bindable var vm: AuthViewModel

  var body: some View {
    AuthForm(vm: vm, title: "Create your account", hint: "This is the name friends see on a plan.", step: 1) {
      AuthField(label: "Name", id: "signup.name", value: $vm.displayName)
        .textContentType(.name)
        .submitLabel(.next).onSubmit(vm.advanceName)
    } actions: {
      Button("Next", action: vm.advanceName)
        .accessibilityIdentifier("signup.next")
        .disabled(vm.displayName.trimmed.isEmpty)
    }
  }
}
