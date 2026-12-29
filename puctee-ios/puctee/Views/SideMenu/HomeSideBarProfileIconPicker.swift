import PhotosUI
import SwiftUI

struct AccountPhotoButton: View {
  let user: User
  let size: CGFloat
  let identifier: String
  @State private var showing = false

  var body: some View {
    Button { showing = true } label: {
      ProfilePortrait(user: user, size: size)
        .overlay(alignment: .bottomTrailing) {
          Image(systemName: "plus")
            .font(.system(size: 13, weight: .bold)).foregroundStyle(Color.passageOnAccent)
            .frame(width: 26, height: 26)
            .background(Color(.accent), in: Circle())
            .overlay(Circle().stroke(Color.passageTicket, lineWidth: 2))
        }
    }
    .accessibilityLabel("Change photo")
    .accessibilityValue(user.profileImageUrl == nil ? Text("Initials") : Text("Profile photo"))
    .accessibilityIdentifier(identifier)
    .sheet(isPresented: $showing) { HomeSideBarProfileIconPicker() }
  }
}

struct HomeSideBarProfileIconPicker: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accountManager) private var account
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var selection = PhotoSelection()
  @State private var saving = false
  @State private var failed = false

  var body: some View {
    let loading = selection.loading
    VStack(spacing: 0) {
      PassageSheetHeader(title: Text("Change profile photo"), closeID: "photo.close") { dismiss() }
        .disabled(saving)
      ScrollView {
        VStack(spacing: 14) {
          if let data = selection.data, let preview = UIImage(data: data) {
            Image(uiImage: preview).resizable().scaledToFill()
              .frame(width: 126, height: 126).clipShape(Circle())
              .accessibilityLabel("New profile photo")
          } else if let user = account.currentUser {
            ProfilePortrait(user: user, size: 126)
          }
          PhotosPicker(selection: $selection.item, matching: .images) {
            if loading {
              ProgressView("Loading photo…")
            } else {
              Text("Change photo")
            }
          }
          .buttonStyle(PassageButtonStyle(.quiet))
          .accessibilityIdentifier("photo.choose")
          .disabled(saving || selection.loading)
          .task(id: selection.item) {
            if selection.item != nil { failed = false }
            await selection.loadSelection()
          }
          if selection.failed {
            Text("Couldn’t load that photo. Choose another.").foregroundStyle(Color(.accent))
          } else if failed {
            Text("Couldn’t save this photo. Try again.")
              .foregroundStyle(Color(.accent)).accessibilityIdentifier("photo.error")
          }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
      }
      .scrollBounceBehavior(.basedOnSize)
      Button(action: save) {
        if saving { ProgressView("Saving…") }
        else if failed { Text("Retry upload") }
        else { Text("Save") }
      }
      .buttonStyle(PassageButtonStyle())
      .disabled(selection.data == nil || selection.failed || selection.loading || saving)
      .accessibilityIdentifier("photo.save")
      .padding(.horizontal, 20).padding(.bottom, 14)
    }
    .foregroundStyle(Color.passageInk)
    .background(Color.passageTicket)
    .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(failed ? 442 : 380), .large])
    .presentationDragIndicator(.visible)
    .interactiveDismissDisabled(saving)
  }

  private func save() {
    guard let data = selection.data, account.currentUser != nil,
          !selection.failed, !selection.loading, !saving else { return }
    saving = true
    let ticket = account.session
    Task {
      defer { saving = false }
      guard account.session == ticket else { return }
      do {
        try await account.uploadProfileImage(imageData: data)
        if account.session == ticket { dismiss() }
      } catch {
        if account.session == ticket { failed = true }
      }
    }
  }
}
