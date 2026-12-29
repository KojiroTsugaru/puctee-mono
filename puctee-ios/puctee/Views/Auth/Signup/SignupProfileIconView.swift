import PhotosUI
import SwiftUI

struct SignupProfileIconView: View {
  @Bindable var vm: AuthViewModel

  var body: some View {
    AuthForm(vm: vm, title: "Add a photo", hint: "Help friends spot you at the meeting point.", step: 5) {
      SignupPhotoPicker(vm: vm)
    } actions: {
      SignupActions(vm: vm)
    }
  }
}

struct SignupPhotoPicker: View {
  @Bindable var vm: AuthViewModel
  var compact = false

  var body: some View {
    @Bindable var photo = vm.photo
    let data = photo.data
    let registered = vm.didRegister
    let diameter: CGFloat = compact ? 74 : 126
    let stack = compact ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 12))
    PhotosPicker(selection: $photo.item, matching: .images) {
      stack {
        if let data, let image = UIImage(data: data) {
          Image(uiImage: image).resizable().scaledToFill()
            .frame(width: diameter, height: diameter).clipShape(Circle())
        } else {
          Image(systemName: compact ? "photo" : "camera")
            .font(.title)
            .frame(width: diameter, height: diameter)
            .background(Color.passageWash, in: Circle())
        }
        if !registered {
          Text(data == nil ? "Choose photo" : "Change photo")
            .font(.headline)
        }
      }
      .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
      .foregroundStyle(Color(.accent))
    }
    .disabled(vm.didRegister)
    .accessibilityIdentifier("signup.photo")
    .task(id: photo.item) { await vm.loadPhoto() }
    if photo.failed {
      Button("Remove photo") {
        photo.clear()
        vm.clearError()
      }
      .buttonStyle(PassageButtonStyle(.quiet))
    }
  }
}

struct SignupActions: View {
  @Environment(\.accountManager) private var account
  let vm: AuthViewModel
  var provider = false

  var body: some View {
    Button(submitTitle) { Task { await vm.signup(using: account) } }
      .disabled(vm.photo.failed || vm.photo.loading)
      .accessibilityIdentifier("signup.register")
    if vm.photoUploadFailed {
      Button("Continue without a photo") {
        Task { await vm.signup(using: account, skipPhoto: true) }
      }
      .buttonStyle(PassageButtonStyle(.quiet))
      .accessibilityIdentifier("signup.skipUpload")
    }
  }

  private var submitTitle: LocalizedStringKey {
    if vm.photoUploadFailed { return "Retry upload" }
    if vm.didRegister { return "Retry" }
    return vm.photo.data == nil && !provider ? "Register without a photo" : "Create account"
  }
}
