import Foundation
import Supabase
import GoogleSignIn
import AuthenticationServices
import CryptoKit
import UIKit

@Observable
final class AuthViewModel {
    var email = ""
    var password = ""
    var isLoading = false
    var errorMessage: String? = nil
    var showMagicLinkSent = false
    var showSignUpSuccess = false

    private var client: SupabaseClient { SupabaseService.shared.client }
    private(set) var currentAppleNonce: String?

    func signIn() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            try await client.auth.signIn(email: email, password: password)
        } catch {
            errorMessage = error.userMessage
        }
    }

    func signUp() async {
        isLoading = true
        errorMessage = nil
        showSignUpSuccess = false
        defer { isLoading = false }
        do {
            try await client.auth.signUp(email: email, password: password)
            showSignUpSuccess = true
        } catch {
            errorMessage = error.userMessage
        }
    }

    func sendMagicLink() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            try await client.auth.signInWithOTP(email: email)
            showMagicLinkSent = true
        } catch {
            errorMessage = error.userMessage
        }
    }

    func signInWithGoogle() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let rootVC = await MainActor.run {
                UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .flatMap { $0.windows }
                    .first { $0.isKeyWindow }?
                    .rootViewController
            }

            guard let rootVC = rootVC else {
                throw NSError(domain: "AuthViewModel", code: 0, userInfo: [NSLocalizedDescriptionKey: "Failed to find root view controller"])
            }

            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: "164328681699-83thijt0khc7ve5kitloi2q4t653bejn.apps.googleusercontent.com")
            let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: rootVC)
            guard let idToken = result.user.idToken?.tokenString else {
                throw NSError(domain: "AuthViewModel", code: 0, userInfo: [NSLocalizedDescriptionKey: "Failed to get ID token from Google"])
            }

            let rawNonce = String.randomNonce()
            // In a production app, you might want to hash the nonce, but Supabase signInWithIdToken
            // often takes the raw nonce to match what's in the ID token.
            // Check your Supabase configuration if this needs to be the SHA256 of the nonce.

            try await client.auth.signInWithIdToken(
                credentials: .init(
                    provider: .google,
                    idToken: idToken,
                    nonce: rawNonce
                )
            )
        } catch {
            errorMessage = error.userMessage
        }
    }

    /// Called from `SignInWithAppleButton`'s `onRequest` — configures the scopes/nonce for the
    /// single authorization request the button itself presents.
    func prepareAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        let rawNonce = String.randomNonce()
        currentAppleNonce = rawNonce
        request.requestedScopes = [.fullName, .email]
        request.nonce = rawNonce.sha256
    }

    /// Called from `SignInWithAppleButton`'s `onCompletion` with the result of that same request.
    func signInWithApple(result: Result<ASAuthorization, Error>) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let authorization = try result.get()
            guard let rawNonce = currentAppleNonce,
                  let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8) else {
                throw NSError(domain: "AuthViewModel", code: 0, userInfo: [NSLocalizedDescriptionKey: "Failed to get ID token from Apple"])
            }

            try await client.auth.signInWithIdToken(
                credentials: .init(
                    provider: .apple,
                    idToken: idToken,
                    nonce: rawNonce
                )
            )
        } catch {
            errorMessage = error.userMessage
        }
    }
}

extension String {
    static func randomNonce(length: Int = 32) -> String {
        precondition(length > 0)
        let charset: [Character] = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        var result = ""
        var remainingLength = length

        while remainingLength > 0 {
            let randoms: [UInt8] = (0..<16).map { _ in UInt8.random(in: 0...255) }
            randoms.forEach { random in
                if remainingLength == 0 { return }
                if random < charset.count {
                    result.append(charset[Int(random)])
                    remainingLength -= 1
                }
            }
        }
        return result
    }

    var sha256: String {
        let hashed = SHA256.hash(data: Data(utf8))
        return hashed.map { String(format: "%02x", $0) }.joined()
    }
}
