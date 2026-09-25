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

    // MARK: - Client-side validation

    /// A minimally-valid email: non-empty, exactly one `@`, a dot in the domain,
    /// no whitespace. Not RFC-perfect — just enough to stop obvious typos and
    /// empty submissions from burning a network round-trip.
    var isEmailValid: Bool {
        let e = trimmedEmail
        // Counting `@` directly. The old `!e.dropFirst().contains("@")` was true
        // for every normal address, so the CTA stayed disabled and sign-up was
        // dead for every new user from 2026-07-19 until this fix.
        guard !e.contains(" "), e.count >= 5, e.filter({ $0 == "@" }).count == 1,
              let at = e.firstIndex(of: "@") else { return false }
        let local = e[e.startIndex..<at]
        let domain = e[e.index(after: at)...]
        return !local.isEmpty && domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
    }

    /// Validation trims, so the request must too — autofill can leave a
    /// trailing space that passes the check and then fails at Supabase.
    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Supabase's default minimum password length is 6.
    var isPasswordValid: Bool { password.count >= 6 }

    /// Reset transient UI state. Called when the user switches between Sign In /
    /// Sign Up so a stale error or success banner never bleeds across modes.
    func resetTransientState() {
        errorMessage = nil
        showSignUpSuccess = false
        showMagicLinkSent = false
    }

    /// Every real auth path starts here. A guest is holding a throwaway
    /// anonymous session for the Kit proxy, and signing in on top of it would
    /// ask Supabase to reconcile two identities — a fork in the one flow that
    /// must not break. Dropping it first keeps these flows exactly as they
    /// were; nothing is lost, because guest work lives on-device in
    /// `GuestActivityStore` and replays once the account exists.
    private func clearGuestSession() async {
        await SupabaseService.shared.discardAnonymousSession()
    }

    func signIn() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            await clearGuestSession()
            try await client.auth.signIn(email: trimmedEmail, password: password)
        } catch {
            errorMessage = error.userMessage
        }
    }

    func signUp() async {
        isLoading = true
        errorMessage = nil
        showSignUpSuccess = false
        defer { isLoading = false }
        PostHogService.shared.signupStarted(method: "email")
        do {
            await clearGuestSession()
            try await client.auth.signUp(email: trimmedEmail, password: password)
            showSignUpSuccess = true
            PostHogService.shared.signupCompleted(method: "email")
        } catch {
            errorMessage = error.userMessage
        }
    }

    /// Silent sign-in after sign-up, for when the user returns from the
    /// confirmation email. Failure (usually "not confirmed yet") is not shown.
    func signInIfConfirmed() async {
        guard isEmailValid, isPasswordValid else { return }
        do {
            await clearGuestSession()
            try await client.auth.signIn(email: trimmedEmail, password: password)
        } catch {
            print("[AuthViewModel] post-verification sign-in not ready: \(error)")
        }
    }

    func sendMagicLink() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            await clearGuestSession()
            try await client.auth.signInWithOTP(email: trimmedEmail)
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

            PostHogService.shared.signupStarted(method: "google")
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: "164328681699-83thijt0khc7ve5kitloi2q4t653bejn.apps.googleusercontent.com")
            let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: rootVC)
            guard let idToken = result.user.idToken?.tokenString else {
                throw NSError(domain: "AuthViewModel", code: 0, userInfo: [NSLocalizedDescriptionKey: "Failed to get ID token from Google"])
            }

            // No nonce: GIDSignIn.signIn(withPresenting:) does not embed a nonce
            // claim in the ID token, so we must NOT hand Supabase a nonce to
            // compare against — doing so fails validation. (Apple is different:
            // there we request a hashed nonce up front and pass the raw one here.)
            await clearGuestSession()
            let session = try await client.auth.signInWithIdToken(
                credentials: .init(
                    provider: .google,
                    idToken: idToken
                )
            )
            PostHogService.shared.signupCompleted(
                method: "google",
                isNewUser: Self.isNewAccount(session.user)
            )
        } catch {
            errorMessage = error.userMessage
        }
    }

    /// Called from `SignInWithAppleButton`'s `onRequest` — configures the scopes/nonce for the
    /// single authorization request the button itself presents.
    func prepareAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        // Fired here rather than in `signInWithApple`, which only runs once the
        // system sheet has already succeeded. This is the actual start of the
        // flow, so drop-off inside Apple's own UI stays visible.
        PostHogService.shared.signupStarted(method: "apple")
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

            await clearGuestSession()
            let session = try await client.auth.signInWithIdToken(
                credentials: .init(
                    provider: .apple,
                    idToken: idToken,
                    nonce: rawNonce
                )
            )
            PostHogService.shared.signupCompleted(
                method: "apple",
                isNewUser: Self.isNewAccount(session.user)
            )
        } catch {
            errorMessage = error.userMessage
        }
    }

    /// OAuth presents one button for both signup and sign-in, so newness has to
    /// come from the account itself. A minute is comfortably longer than the
    /// round trip that just created the row and far shorter than any plausible
    /// return visit, so the two cases don't overlap in practice.
    private static func isNewAccount(_ user: User) -> Bool {
        Date().timeIntervalSince(user.createdAt) < 60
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
