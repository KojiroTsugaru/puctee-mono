import AuthenticationServices
import GoogleSignIn
import SwiftUI

struct GoogleProviderButton: View {
  let context: ASAuthorizationAppleIDButton.ButtonType
  let action: () -> Void
  @Environment(\.isEnabled) private var enabled

  // Use the original full-color mark bundled by the pinned Google Sign-In SDK.
  static var mark: UIImage? {
    guard let url = Bundle.main.url(forResource: "GoogleSignIn_GoogleSignIn", withExtension: "bundle"),
          let bundle = Bundle(url: url) else { return nil }
    return UIImage(named: "google", in: bundle, compatibleWith: nil)
  }

  private var title: LocalizedStringKey {
    switch context {
    case .signIn: "Sign in with Google"
    case .signUp: "Sign up with Google"
    default: "Continue with Google"
    }
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        if let mark = Self.mark {
          Image(uiImage: mark).renderingMode(.original).accessibilityHidden(true)
        }
        Text(title)
          .font(.custom("GoogleSans-Medium", size: 16, relativeTo: .headline))
          .fixedSize(horizontal: false, vertical: true)
          .multilineTextAlignment(.center)
          .foregroundStyle(Color(white: 31 / 255))
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, minHeight: 52)
      .background(.white, in: RoundedRectangle(cornerRadius: 14))
      .overlay(RoundedRectangle(cornerRadius: 14)
        .strokeBorder(Color(red: 116 / 255, green: 119 / 255, blue: 117 / 255)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .opacity(enabled ? 1 : 0.52)
    .accessibilityIdentifier("auth.google")
  }
}

/// An SDK callback belongs to a single interactive request, even when delivered twice.
@MainActor
final class GoogleAuthorization {
  static let shared = GoogleAuthorization()
  private var awaitingCallback = false

  static var scheme: String? {
    guard let identifier = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String,
          identifier.hasSuffix(".apps.googleusercontent.com") else { return nil }
    return identifier.split(separator: ".").reversed().joined(separator: ".")
  }

  static var configured: Bool {
    guard let scheme, let info = Bundle.main.infoDictionary,
          let config = GIDSignIn.sharedInstance.configuration,
          let server = config.serverClientID, !server.isEmpty,
          let types = info["CFBundleURLTypes"] as? [[String: Any]] else { return false }
    return config.clientID == info["GIDClientID"] as? String
      && server == info["GIDServerClientID"] as? String
      && types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains(scheme) == true }
  }

  func handle(_ url: URL, using receive: (URL) -> Bool = { GIDSignIn.sharedInstance.handle($0) }) -> Bool {
    guard let scheme = Self.scheme, url.scheme?.lowercased() == scheme else { return false }
    if awaitingCallback && receive(url) { awaitingCallback = false }
    // An expired or rejected Google callback must never fall through to invitation routing.
    return true
  }

  func duringAuthorization<T>(_ request: () async throws -> T) async rethrows -> T {
    awaitingCallback = true
    defer { awaitingCallback = false }
    return try await request()
  }

  func authorize(window: UIWindow, nonce: String) async throws -> ProviderCredential {
    guard var presenter = window.rootViewController, Self.configured else { throw ProviderFailure.failed }
    while let child = presenter.presentedViewController { presenter = child }
    do {
      let result = try await duringAuthorization {
        try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter, hint: nil,
                                                 additionalScopes: nil, nonce: nonce)
      }
      let user = try await result.user.refreshTokensIfNeeded()
      guard let token = user.idToken?.tokenString, !token.isEmpty,
            let subject = user.userID, !subject.isEmpty else { throw ProviderFailure.failed }
      return ProviderCredential(identityToken: token, authorizationCode: nil,
                                subject: subject, name: user.profile?.name)
    } catch let error as NSError where error.domain == kGIDSignInErrorDomain &&
                                          error.code == GIDSignInError.canceled.rawValue {
      throw ProviderFailure.cancelled
    }
  }

  static func signOut() {
    GIDSignIn.sharedInstance.signOut()
  }

  /// Only revoke access for the Google account that created this Puctee session.
  static func disconnect(identity: ProviderIdentity) async -> Bool {
    let sdk = GIDSignIn.sharedInstance
    defer { sdk.signOut() }
    do {
      let user: GIDGoogleUser
      if let current = sdk.currentUser {
        user = current
      } else {
        user = try await sdk.restorePreviousSignIn()
      }
      guard user.userID == identity.subject,
            user.configuration.clientID == sdk.configuration?.clientID else { return false }
      try await sdk.disconnect()
      return true
    } catch {
      return false
    }
  }
}
