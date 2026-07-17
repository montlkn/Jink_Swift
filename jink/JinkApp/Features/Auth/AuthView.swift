import SwiftUI
import AuthenticationServices

struct AuthView: View {
    @Environment(AppState.self) private var appState
    @State private var vm = AuthViewModel()
    @State private var mode: AuthMode = .signIn

    enum AuthMode { case signIn, signUp, magicLink }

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

            // Fields
            VStack(spacing: 16) {
                TextField("Email", text: $vm.email)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)

                if mode != .magicLink {
                    SecureField("Password", text: $vm.password)
                        .textFieldStyle(.roundedBorder)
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
                .disabled(vm.isLoading || vm.email.isEmpty || (mode == .signUp && vm.showSignUpSuccess))

                if mode != .magicLink {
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
                    mode = .magicLink
                    Task { await vm.sendMagicLink() }
                }) {
                    Text("Trouble signing in? Send a magic link")
                        .font(.appCaption)
                        .foregroundStyle(AppColors.accent)
                }
                .disabled(vm.email.isEmpty || vm.isLoading)
            }

            Spacer()
        }
        }
    }

    private var ctaLabel: String {
        switch mode {
        case .signIn: return "Sign In"
        case .signUp: return "Create Account"
        case .magicLink: return "Send Magic Link"
        }
    }

    private func handleAction() {
        Task {
            switch mode {
            case .signIn: await vm.signIn()
            case .signUp: await vm.signUp()
            case .magicLink: await vm.sendMagicLink()
            }
        }
    }
}

#Preview {
    AuthView()
        .environment(AppState())
}
