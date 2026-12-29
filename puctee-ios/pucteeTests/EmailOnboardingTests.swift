import Foundation
import Testing
import UIKit
@testable import puctee

private final class SignupAccount: AccountManager {
  var registrations = 0
  var uploads = 0
  var loads = 0
  var logins = 0
  var rejectPhoto = false
  var rejectProfile = false

  override func signup(username: String, displayName: String, email: String,
                       password: String) async throws {
    if rejectProfile { throw AuthError.serverError(422) }
    registrations += 1
    await Task.yield()
  }

  override func uploadProfileImage(imageData: Data?) async throws {
    guard imageData != nil else { return }
    uploads += 1
    if rejectPhoto { throw URLError(.networkConnectionLost) }
  }

  override func fetchCurrentUser() async {
    loads += 1
    currentUser = User(id: 1, email: "a@example.com", displayName: "Alex", username: "alex")
    isAuthenticated = true
  }

  override func login(email: String, password: String) async throws {
    logins += 1
    try await Task.sleep(for: .milliseconds(50))
    throw URLError(.notConnectedToInternet)
  }
}

@MainActor
struct EmailOnboardingTests {
  @Test func rejectedNameKeepsTheDraftForCorrection() async {
    let account = SignupAccount()
    let vm = AuthViewModel()
    vm.displayName = "Filtered name"
    vm.username = "alex"
    vm.email = "alex@example.com"
    vm.password = "Abcdefg1"
    vm.confirmation = vm.password
    account.rejectProfile = true
    await vm.signup(using: account)
    #expect(vm.error != nil && !vm.busy && account.registrations == 0)
    #expect(vm.displayName == "Filtered name" && vm.username == "alex")
    #expect(vm.email == "alex@example.com" && vm.matches)
    account.rejectProfile = false
    vm.displayName = "Alex"
    await vm.signup(using: account)
    #expect(account.isAuthenticated && account.registrations == 1)
  }

  @Test func leavingSignupClearsTheAbandonedPortrait() async {
    let vm = AuthViewModel()
    vm.path = [.signupName, .signupUserId, .signupEmail, .signupPassword, .signupProfileIcon]
    await vm.photo.loadSyntheticPortrait()
    vm.path.removeLast()
    #expect(vm.photo.data != nil)
    vm.path = []
    #expect(vm.photo.data == nil)
  }

  @Test func photoRetryCannotRegisterAgain() async {
    let account = SignupAccount()
    account.rejectPhoto = true
    let vm = AuthViewModel()
    vm.displayName = "Alex"
    vm.username = "alex"
    vm.email = "a@example.com"
    vm.password = "Abcdefg1"
    vm.confirmation = vm.password
    await vm.photo.loadSyntheticPortrait()
    await vm.signup(using: account)
    #expect(account.registrations == 1 && account.uploads == 1)
    #expect(account.loads == 0)
    account.rejectPhoto = false
    await vm.signup(using: account)
    #expect(account.registrations == 1)
    #expect(account.uploads == 2 && account.loads == 1)
    #expect(account.isAuthenticated)
  }

  @Test func loginDoubleTapMakesOnlyOneRequest() async {
    let vm = AuthViewModel()
    vm.loginEmail = "alex@example.com"
    vm.loginPassword = "password"
    let account = SignupAccount()
    let first = Task { await vm.login(using: account) }
    await Task.yield()
    await vm.login(using: account)
    await first.value
    #expect(account.logins == 1)
    #expect(!account.isAuthenticated)
  }

  @Test(arguments: [true, false])
  func signupDoubleTapWithAndWithoutPhoto(photo: Bool) async {
    let account = SignupAccount()
    let vm = AuthViewModel()
    vm.displayName = "Alex"
    vm.username = "alex"
    vm.email = "alex@example.com"
    vm.password = "Passcode7"
    vm.confirmation = vm.password
    if photo { await vm.photo.loadSyntheticPortrait() }
    let first = Task { await vm.signup(using: account) }
    await Task.yield()
    await vm.signup(using: account)
    await first.value
    #expect(account.registrations == 1 && account.loads == 1 && account.isAuthenticated)
    #expect(account.uploads == (photo ? 1 : 0))
  }

  @Test func skipFailedPhotoKeepsAccountAndDoesNotReupload() async {
    let account = SignupAccount()
    account.rejectPhoto = true
    let vm = AuthViewModel()
    vm.displayName = "Alex"
    vm.username = "alex"
    vm.email = "alex@example.com"
    vm.password = "Passcode7"
    vm.confirmation = vm.password
    await vm.photo.loadSyntheticPortrait()
    await vm.signup(using: account)
    #expect(vm.photoUploadFailed && vm.didRegister)
    await vm.signup(using: account, skipPhoto: true)
    #expect(account.isAuthenticated && account.uploads == 1 && account.registrations == 1)
  }

  @Test func validationCanFailBeRetriedAndFinishAfterBack() async {
    let vm = AuthViewModel()
    vm.path = [.signupName]
    vm.displayName = "  "
    vm.advanceName()
    #expect(vm.path == [.signupName])
    vm.displayName = "  Casey "
    vm.advanceName()
    #expect(vm.displayName == "Casey")
    vm.username = "alex"
    await vm.checkUsername { _ in false }
    #expect(vm.error != nil && vm.path.last == .signupUserId)
    await vm.checkUsername { _ in throw URLError(.notConnectedToInternet) }
    #expect(vm.error != nil && !vm.busy)
    await vm.checkUsername { _ in
      vm.path.removeLast()
      return true
    }
    #expect(vm.path == [.signupName] && vm.error == nil && !vm.busy)
    vm.advanceName()
    await vm.checkUsername { _ in true }
    #expect(vm.username == "alex" && vm.path.last == .signupEmail)
    vm.email = "bad"
    await vm.checkEmail { _ in throw AuthError.invalidEmailFormat }
    #expect(vm.error != nil && vm.path.last == .signupEmail)
    vm.email = "taken@example.com"
    await vm.checkEmail { _ in false }
    #expect(vm.error != nil && vm.path.last == .signupEmail)
    vm.email = "free@example.com"
    await vm.checkEmail { _ in true }
    #expect(vm.error == nil && vm.path.last == .signupPassword)
  }

  @Test func passwordRulesAndBackRetainIntendedFields() {
    let vm = AuthViewModel()
    vm.path = [.signupPassword]
    for invalid in ["123456a", "Abcdef1", "ABCDEFG1", "abcdefgh1", "Abcdefgh"] {
      vm.password = invalid
      #expect(!vm.validPassword)
    }
    vm.password = "ABCDEF1a"
    vm.confirmation = "ABCDEF1"
    #expect(vm.validPassword && !vm.matches)
    vm.confirmation += "a"
    vm.path.append(.signupProfileIcon)
    vm.path.removeLast()
    #expect(vm.validPassword && vm.matches)
  }
}
