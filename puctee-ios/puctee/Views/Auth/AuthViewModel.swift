import PhotosUI
import SwiftUI

@Observable @MainActor
final class AuthViewModel {
  enum Step: Hashable {
    case signupName, signupUserId, signupEmail, signupPassword, signupProfileIcon, login
  }

  enum Work {
    case checking, login, signup, photo, uploading, loadingAccount

    var label: LocalizedStringKey {
      switch self {
      case .checking: "Checking…"
      case .login: "Logging in…"
      case .signup: "Creating your account…"
      case .photo: "Loading photo…"
      case .uploading: "Uploading photo…"
      case .loadingAccount: "Opening your account…"
      }
    }
  }

  var path: [Step] = [] {
    didSet {
      error = nil
      // An availability check can finish after the user has gone back.
      validationID = nil
      if work == .checking { work = nil }
    }
  }
  var displayName = ""
  var username = ""
  var email = ""
  var password = ""
  var confirmation = ""
  var loginEmail = ""
  var loginPassword = ""
  var selectedPhotoItem: PhotosPickerItem?
  var profileImageData: Data?
  private(set) var work: Work?
  private(set) var error: String?
  private(set) var didRegister = false
  private(set) var photoUploadFailed = false
  private var validationID: UUID?
  private var didUpload = false

  var busy: Bool { work != nil }
  var canLogin: Bool { !loginEmail.trimmed.isEmpty && loginPassword.count >= 8 && !busy }
  var matches: Bool { password == confirmation && !confirmation.isEmpty }
  var validPassword: Bool {
    password.count >= 8 && ["[a-z]", "[A-Z]", "[0-9]"].allSatisfy {
      password.range(of: $0, options: .regularExpression) != nil
    }
  }

  func clearError() { error = nil }

  func advanceName() {
    guard path.last == .signupName, !busy, !displayName.trimmed.isEmpty else { return }
    displayName = displayName.trimmed
    path.append(.signupUserId)
  }

  func checkUsername(using validate: (String) async throws -> Bool = {
    try await AuthService.shared.validateUsername($0)
  }) async {
    await check(.signupUserId, input: username.trimmed, using: validate)
  }

  func checkEmail(using validate: (String) async throws -> Bool = {
    try await AuthService.shared.validateEmail($0)
  }) async {
    await check(.signupEmail, input: email.trimmed, using: validate)
  }

  private func check(_ step: Step, input: String, using validate: (String) async throws -> Bool) async {
    guard path.last == step, !input.isEmpty, !busy else { return }
    let id = UUID()
    validationID = id
    error = nil
    work = .checking
    defer {
      if validationID == id {
        validationID = nil
        work = nil
      }
    }
    do {
      let available = try await validate(input)
      guard validationID == id, !Task.isCancelled,
            input == (step == .signupEmail ? email : username).trimmed else { return }
      guard available else {
        error = step == .signupEmail
          ? String(localized: "This email is already in use.")
          : String(localized: "That username is taken. Try another.")
        return
      }
      if step == .signupEmail {
        email = input
        path.append(.signupPassword)
      } else {
        username = input
        path.append(.signupEmail)
      }
    } catch AuthError.invalidEmailFormat {
      if validationID == id { error = String(localized: "Enter a valid email address.") }
    } catch {
      if validationID == id { self.error = Self.networkError }
    }
  }

  func loadPhoto() async {
    guard let item = selectedPhotoItem, !didRegister else { return }
    work = .photo
    error = nil
    defer { if item == selectedPhotoItem { work = nil } }
    do {
      guard let data = try await item.loadTransferable(type: Data.self),
            let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.85)
      else { throw AuthError.invalidResponse }
      guard !Task.isCancelled, item == selectedPhotoItem else { return }
      profileImageData = jpeg
    } catch {
      guard !Task.isCancelled, item == selectedPhotoItem else { return }
      self.error = String(localized: "Couldn’t load that photo. Choose another.")
    }
  }

  func signup(using account: AccountManager, skipPhoto: Bool = false) async {
    guard !busy, !account.isAuthenticated else { return }
    error = nil
    defer { work = nil }
    if !didRegister {
      guard !displayName.trimmed.isEmpty, !username.trimmed.isEmpty, !email.trimmed.isEmpty,
            validPassword, matches else { return }
      work = .signup
      do {
        try await account.signup(username: username.trimmed, displayName: displayName.trimmed,
                                 email: email.trimmed, password: password)
        didRegister = true
        password = ""
        confirmation = ""
      } catch AuthError.serverError(400) {
        error = String(localized: "That email or username is taken. Go back to change it.")
        return
      } catch AuthError.serverError(422) {
        error = String(localized: "Check your name, username, email and password.")
        return
      } catch {
        self.error = String(localized: "Couldn’t create your account. Try again.")
        return
      }
    }
    // The session is already saved. Retrying a photo or profile read must
    // never issue another registration, including after a network interruption.
    if !skipPhoto, !didUpload, let data = profileImageData {
      work = .uploading
      do {
        try await account.uploadProfileImage(imageData: data)
        didUpload = true
      } catch {
        photoUploadFailed = true
        self.error = String(localized: "Your account is ready. The photo didn’t upload.")
        return
      }
    }
    photoUploadFailed = false
    if skipPhoto { profileImageData = nil }
    work = .loadingAccount
    await account.fetchCurrentUser()
    if account.currentUser == nil {
      error = String(localized: "Your account is ready. Try loading it again.")
    }
  }

  func login(using account: AccountManager) async {
    guard canLogin, !account.isAuthenticated else { return }
    error = nil
    work = .login
    defer { work = nil }
    do {
      try await account.login(email: loginEmail.trimmed, password: loginPassword)
      loginPassword = ""
    } catch AuthError.serverError(401) {
      error = String(localized: "Couldn’t log in. Check your email and password.")
    } catch {
      self.error = Self.networkError
    }
  }

  private static var networkError: String { String(localized: "Check your connection and try again.") }
}

extension String {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
