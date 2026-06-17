import SwiftUI
import Auth

struct BetaFeedbackView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var featureIdea = ""
    @State private var painPoint = ""
    @State private var isSubmitting = false
    @State private var didSubmit = false

    private var canSubmit: Bool {
        !featureIdea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !painPoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("BETA FEEDBACK")
                        .font(.appMonospacedCaption(size: 11, weight: .semibold))
                        .foregroundStyle(AppColors.accent)
                    Text("Help shape Jink")
                        .font(.appTitle2)
                        .foregroundStyle(.primary)
                }
                Spacer()
                Button(action: { dismiss() }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.appBodyLG)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 24)

            if didSubmit {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.appNumericMD)
                        .foregroundStyle(AppColors.accent)
                    Text("Thanks for the feedback.")
                        .font(.appBodySMSemi)
                    Text("We read every response.")
                        .font(.appFootnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 20) {
                        feedbackField(
                            label: "HOW DOES THE MAP FEEL?",
                            placeholder: "Kit's picks, zooming in for the archive, starting a jink, the way Kit talks — what works, what you'd build...",
                            text: $featureIdea
                        )

                        feedbackField(
                            label: "WHAT'S FRUSTRATING?",
                            placeholder: "Anything confusing, slow, or that doesn't make sense — the map, search, scanning, your passport...",
                            text: $painPoint
                        )
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }

                Button(action: submitFeedback) {
                    Group {
                        if isSubmitting {
                            ProgressView()
                                .tint(.black)
                        } else {
                            Text("Submit")
                                .font(.appCalloutSemi)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(canSubmit ? AppColors.accent : Color.gray.opacity(0.3))
                    .foregroundStyle(canSubmit ? .black : .secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(!canSubmit || isSubmitting)
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
        }
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private func feedbackField(label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.appMonospacedCaption(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            TextEditor(text: text)
                .frame(minHeight: 100)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    if text.wrappedValue.isEmpty {
                        Text(placeholder)
                            .font(.appFootnote)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 20)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    private func submitFeedback() {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        isSubmitting = true
        Task {
            do {
                try await FeedbackService.shared.submit(
                    userId: userId,
                    featureIdea: featureIdea.trimmingCharacters(in: .whitespacesAndNewlines),
                    painPoint: painPoint.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                await MainActor.run {
                    didSubmit = true
                    isSubmitting = false
                }
                try? await Task.sleep(for: .seconds(1.5))
                await MainActor.run { dismiss() }
            } catch {
                await MainActor.run { isSubmitting = false }
                print("[BetaFeedbackView] Submit error: \(error)")
            }
        }
    }
}

#Preview {
    BetaFeedbackView()
        .environment(AppState())
}
