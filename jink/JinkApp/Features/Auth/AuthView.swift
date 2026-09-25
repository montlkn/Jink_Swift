import SwiftUI
import AuthenticationServices

struct AuthView: View {
    /// Why the user is looking at this screen, which decides what it offers.
    ///
    /// `.gateway` is first launch: the guest escape hatch is present, because
    /// the whole point is that nobody has to sign up to see what this is.
    /// `.required` is a later prompt raised by an action that genuinely needs an
    /// account, where "look around first" would be a dead end — they are already
    /// looking around, and the reason line explains what signing in buys.
    enum Purpose: Equatable {
        case gateway
        case required(reason: String)

        var allowsGuest: Bool { self == .gateway }
    }

    var purpose: Purpose = .gateway

    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var vm = AuthViewModel()
    @State private var mode: AuthMode = .signIn

    enum AuthMode { case signIn, signUp }

    /// Whether this build is signed by a team that can carry the Sign in with
    /// Apple entitlement. Personal (free) teams cannot, so the button is hidden.
    /// True since enrolling in the paid Apple Developer Program.
    static let appleSignInAvailable = true

    /// Shared sizing so Sign In, Google, and Apple buttons read as one row.
    static let authButtonHeight: CGFloat = 50
    static let authButtonCornerRadius: CGFloat = 12

    var body: some View {
        NavigationStack {
        VStack(spacing: 32) {
            // Logo / wordmark
            VStack(spacing: 8) {
                Text("jink")
                    .font(.appDisplayLG)
                    .foregroundStyle(AppColors.accent)
                if case .required(let reason) = purpose {
                    Text(reason)
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                } else {
                    Text("Your city, curated.")
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 60)

            // Mode picker
            Picker("", selection: $mode) {
                Text("Sign In").tag(AuthMode.signIn)
                Text("Sign Up").tag(AuthMode.signUp)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .onChange(of: mode) { _, _ in vm.resetTransientState() }

            // Fields
            VStack(spacing: 16) {
                TextField("Email", text: $vm.email)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .textContentType(.emailAddress)
                    .autocorrectionDisabled()
                    .keyboardType(.emailAddress)

                SecureField("Password", text: $vm.password)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(mode == .signUp ? .newPassword : .password)

                // A disabled CTA with no reason reads as a broken button.
                if !vm.email.isEmpty && !vm.isEmailValid && !vm.password.isEmpty {
                    Text("Enter a valid email address.")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if mode == .signUp && !vm.password.isEmpty && !vm.isPasswordValid {
                    Text("Password must be at least 6 characters.")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal)

            // Error
            if let err = vm.errorMessage {
                Text(err)
                    .foregroundStyle(.red)
                    .font(.appCaption)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            // Magic link confirmation
            if vm.showMagicLinkSent {
                Label("Check your email for a sign-in link", systemImage: "envelope.badge")
                    .foregroundStyle(AppColors.success)
                    .font(.appCallout)
            }

            // Sign up confirmation
            if vm.showSignUpSuccess {
                VStack(spacing: 8) {
                    Label("Account created! Check your email.", systemImage: "envelope.circle.fill")
                        .foregroundStyle(AppColors.success)
                        .font(.appCallout.bold())
                    Text("We've sent a verification link to \(vm.email).")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal)
            }

            // CTA
            VStack(spacing: 12) {
                Button(action: handleAction) {
                    Group {
                        if vm.isLoading {
                            ProgressView()
                        } else {
                            Text(ctaLabel)
                        }
                    }
                    .font(.appBody.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: AuthView.authButtonHeight)
                    .background(AppColors.accent)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: AuthView.authButtonCornerRadius))
                }
                .disabled(!ctaEnabled)
                .opacity(ctaEnabled ? 1 : 0.5)

                Button(action: {
                    Task { await vm.signInWithGoogle() }
                }) {
                    HStack {
                        Image(systemName: "g.circle.fill") // Placeholder for Google icon
                        Text("Sign in with Google")
                    }
                    .font(.appBody.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: AuthView.authButtonHeight)
                    .background(Color(.systemGray5))
                    .foregroundStyle(.primary)
                    .clipShape(RoundedRectangle(cornerRadius: AuthView.authButtonCornerRadius))
                }
                .disabled(vm.isLoading)
                .opacity(vm.isLoading ? 0.5 : 1)

                // Hidden until the team enrols in the paid Apple Developer Program.
                // Personal teams cannot be issued the com.apple.developer.applesignin
                // entitlement, so the button would always fail with error 1000 —
                // worse than not offering it. The sign-in path itself is complete:
                // flip this to `true`, add the entitlement back to jink.entitlements,
                // and enable the Apple provider in Supabase.
                if AuthView.appleSignInAvailable {
                    SignInWithAppleButton(.signIn) { request in
                        vm.prepareAppleRequest(request)
                    } onCompletion: { result in
                        Task { await vm.signInWithApple(result: result) }
                    }
                    .signInWithAppleButtonStyle(.black)
                    .frame(height: AuthView.authButtonHeight)
                    .clipShape(RoundedRectangle(cornerRadius: AuthView.authButtonCornerRadius))
                    .disabled(vm.isLoading)
                    .opacity(vm.isLoading ? 0.5 : 1)
                }
            }
            .padding(.horizontal)

            // Magic link as secondary option
            if mode == .signIn {
                Button(action: {
                    Task { await vm.sendMagicLink() }
                }) {
                    Text("Trouble signing in? Send a magic link")
                        .font(.appCaption)
                        .foregroundStyle(AppColors.accent)
                }
                .disabled(!vm.isEmailValid || vm.isLoading)
            }

            // The escape hatch. Scanning a building and reading its lore needs
            // no account to be worth anything, so nothing is gained by demanding
            // one up front and a first-run user is lost by it. What a guest does
            // is kept locally and folded into the account if they make one.
            if purpose.allowsGuest {
                Button(action: { appState.isGuest = true }) {
                    Text("Look around first")
                        .font(.appBody)
                        .foregroundStyle(.secondary)
                        .underline()
                }
                .disabled(vm.isLoading)
            }

            Spacer()
        }
        }
        // Coming back from the confirmation email: the tap confirmed the
        // account, so try the credentials still in the form, quietly. Not yet
        // confirmed just leaves the "check your email" state as it was.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, mode == .signUp, vm.showSignUpSuccess, !vm.isLoading else { return }
            Task { await vm.signInIfConfirmed() }
        }
    }

    private var ctaLabel: String {
        switch mode {
        case .signIn: return "Sign In"
        case .signUp: return vm.showSignUpSuccess ? "I've Confirmed My Email" : "Create Account"
        }
    }

    /// Gate the primary CTA on client-side validity so we never burn a network
    /// round-trip on an empty/malformed submission. After sign-up the same
    /// button becomes "I've confirmed" and signs in, so it stays enabled.
    private var ctaEnabled: Bool {
        !vm.isLoading && vm.isEmailValid && vm.isPasswordValid
    }

    private func handleAction() {
        Task {
            switch mode {
            case .signIn: await vm.signIn()
            case .signUp:
                // The email link confirms the account on Supabase's side even
                // when the hand-back to the app fails, so signing in with the
                // same credentials is the reliable way out of "waiting".
                if vm.showSignUpSuccess { await vm.signIn() } else { await vm.signUp() }
            }
        }
    }
}

#Preview {
    AuthView()
        .environment(AppState())
}
