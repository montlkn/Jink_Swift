import SwiftUI
import AuthenticationServices

struct AuthView: View {
    @Environment(AppState.self) private var appState
    @State private var vm = AuthViewModel()
    @State private var mode: AuthMode = .signIn

    enum AuthMode { case signIn, signUp }

    /// Whether this build is signed by a team that can carry the Sign in with
    /// Apple entitlement. Personal (free) teams cannot, so the button is hidden.
    /// True since enrolling in the paid Apple Developer Program.
    static let appleSignInAvailable = true

    var body: some View {
        NavigationStack {
        VStack(spacing: 32) {
            // Logo / wordmark
            VStack(spacing: 8) {
                Text("jink")
                    .font(.appDisplayLG)
                    .foregroundStyle(AppColors.accent)
                Text("Architecture, rediscovered.")
                    .font(.appSubheadline)
                    .foregroundStyle(.secondary)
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
                    if vm.isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(ctaLabel)
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(AppColors.accent)
                .disabled(!ctaEnabled)

                Button(action: {
                    Task { await vm.signInWithGoogle() }
                }) {
                    HStack {
                        Image(systemName: "g.circle.fill") // Placeholder for Google icon
                        Text("Sign in with Google")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.primary)
                .disabled(vm.isLoading)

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
                    .frame(height: 44)
                    .disabled(vm.isLoading)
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

            Spacer()
        }
        }
    }

    private var ctaLabel: String {
        switch mode {
        case .signIn: return "Sign In"
        case .signUp: return "Create Account"
        }
    }

    /// Gate the primary CTA on client-side validity so we never burn a network
    /// round-trip on an empty/malformed submission, and block re-submits after a
    /// successful sign-up.
    private var ctaEnabled: Bool {
        guard !vm.isLoading, vm.isEmailValid, vm.isPasswordValid else { return false }
        if mode == .signUp && vm.showSignUpSuccess { return false }
        return true
    }

    private func handleAction() {
        Task {
            switch mode {
            case .signIn: await vm.signIn()
            case .signUp: await vm.signUp()
            }
        }
    }
}

#Preview {
    AuthView()
        .environment(AppState())
}
