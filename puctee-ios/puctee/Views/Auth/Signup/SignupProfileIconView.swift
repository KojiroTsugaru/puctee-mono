import PhotosUI
import SwiftUI

struct SignupProfileIconView: View {
  @Environment(\.accountManager) private var account
  @Bindable var vm: AuthViewModel

  var body: some View {
    let data = vm.profileImageData
    let registered = vm.didRegister
    AuthForm(vm: vm, title: "Add a photo", hint: "Help friends spot you at the meeting point.", step: 5) {
      PhotosPicker(selection: $vm.selectedPhotoItem, matching: .images) {
        VStack(spacing: 12) {
          if let data, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill()
              .frame(width: 126, height: 126).clipShape(Circle())
          } else {
            Image(systemName: "camera")
              .font(.largeTitle)
              .frame(width: 126, height: 126)
              .background(Color.passageWash, in: Circle())
          }
          if !registered {
            Text(data == nil ? "Choose photo" : "Change photo")
              .font(.headline)
          }
        }
        .frame(maxWidth: .infinity).foregroundStyle(Color.accentColor)
      }
      .disabled(vm.didRegister)
      .accessibilityIdentifier("signup.photo")
      .task(id: vm.selectedPhotoItem) { await vm.loadPhoto() }
    } actions: {
      Button(submitTitle) { Task { await vm.signup(using: account) } }
        .accessibilityIdentifier("signup.register")
      if vm.photoUploadFailed {
        Button("Continue without a photo") {
          Task { await vm.signup(using: account, skipPhoto: true) }
        }
        .buttonStyle(PassageButtonStyle(.quiet))
        .accessibilityIdentifier("signup.skipUpload")
      }
    }
  }

  private var submitTitle: LocalizedStringKey {
    if vm.photoUploadFailed { return "Retry upload" }
    if vm.didRegister { return "Retry" }
    return vm.profileImageData == nil ? "Register without a photo" : "Create account"
  }
}
