import AuthenticationServices
import SwiftUI

extension AccountProvider {
  @MainActor
  func authorize(nonce: String) async throws -> ProviderCredential {
    guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive })?.keyWindow
    else { throw ProviderFailure.failed }
    switch self {
    case .apple: return try await AppleAuthorization(window: window).authorize(nonce: nonce)
    case .google: return try await GoogleAuthorization.shared.authorize(window: window, nonce: nonce)
    }
  }
}

/// The native button starts an asynchronous challenge before presenting the system sheet.
struct AppleProviderButton: UIViewRepresentable {
  let type: ASAuthorizationAppleIDButton.ButtonType
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var enabled

  func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
    let button = ASAuthorizationAppleIDButton(type: type, style: scheme == .dark ? .white : .black)
    button.cornerRadius = 14
    button.accessibilityIdentifier = "auth.apple"
    button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    return button
  }

  func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
    button.isEnabled = enabled
  }
}

@MainActor
private final class AppleAuthorization: NSObject, ASAuthorizationControllerDelegate,
                                        ASAuthorizationControllerPresentationContextProviding {
  private let window: UIWindow
  private var controller: ASAuthorizationController?
  private var continuation: CheckedContinuation<ProviderCredential, Error>?

  init(window: UIWindow) { self.window = window }

  func authorize(nonce: String) async throws -> ProviderCredential {
    let request = ASAuthorizationAppleIDProvider().createRequest()
    request.requestedScopes = [.email, .fullName]
    request.nonce = nonce
    let controller = ASAuthorizationController(authorizationRequests: [request])
    self.controller = controller
    controller.delegate = self
    controller.presentationContextProvider = self
    defer { self.controller = nil }
    return try await withCheckedThrowingContinuation { continuation in
      self.continuation = continuation
      controller.performRequests()
    }
  }

  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window }

  func authorizationController(controller: ASAuthorizationController,
                               didCompleteWithAuthorization authorization: ASAuthorization) {
    guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
          let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }),
          !token.isEmpty, !credential.user.isEmpty else {
      finish(.failure(ProviderFailure.failed))
      return
    }
    finish(.success(ProviderCredential(
      identityToken: token,
      authorizationCode: credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) },
      subject: credential.user,
      name: credential.fullName.map { PersonNameComponentsFormatter.localizedString(
        from: $0, style: .default, options: []) }
    )))
  }

  func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
    let cancelled = (error as? ASAuthorizationError)?.code == .canceled
    finish(.failure(cancelled ? ProviderFailure.cancelled : ProviderFailure.failed))
  }

  private func finish(_ result: Result<ProviderCredential, Error>) {
    let pending = continuation
    continuation = nil
    pending?.resume(with: result)
  }
}
