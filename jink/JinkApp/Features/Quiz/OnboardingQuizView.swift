import SwiftUI
import Auth

// MARK: - Image cache

/// Disk+memory cached image loader so quiz images don't re-download on every question.
@Observable
private final class CachedImageLoader {
    var image: UIImage? = nil
    private static let cache: URLCache = {
        URLCache(memoryCapacity: 20 * 1024 * 1024,   // 20 MB memory
                 diskCapacity: 100 * 1024 * 1024,     // 100 MB disk
                 diskPath: "quiz_images")
    }()

    func load(url: URL) {
        let req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
        if let cached = Self.cache.cachedResponse(for: req),
           let img = UIImage(data: cached.data) {
            image = img
            return
        }
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                let cached = CachedURLResponse(response: response, data: data)
                Self.cache.storeCachedResponse(cached, for: req)
                if let img = UIImage(data: data) {
                    await MainActor.run { image = img }
                }
            } catch {}
        }
    }
    
    static func prefetch(url: URL) async {
        let req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
        if cache.cachedResponse(for: req) != nil { return }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let cached = CachedURLResponse(response: response, data: data)
            cache.storeCachedResponse(cached, for: req)
        } catch {}
    }
}

private struct CachedAsyncImage: View {
    let url: URL
    @State private var loader = CachedImageLoader()

    var body: some View {
        Group {
            if let img = loader.image {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
            } else {
                Color(.systemGray6)
                    .overlay(ProgressView().scaleEffect(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .aspectRatio(1.0, contentMode: .fit)
        .clipped()
        .task(id: url.absoluteString) { loader.load(url: url) }
    }
}

// MARK: - OnboardingQuizView

struct OnboardingQuizView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Binding var isPresented: Bool
    @State private var vm = QuizViewModel()
    @State private var showResults = false
    @State private var showPreScreen = false

    @ViewBuilder private var quizContent: some View {
        if vm.isLoading {
            ProgressView("Loading quiz…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.isAllDone {
            VStack(spacing: 24) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(AppColors.accent)
                Text("All Done!")
                    .font(.appDisplaySM)
                Text("You've answered all available questions for now. Check back later for more.")
                    .font(.appBody)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
                Button("Done") { isPresented = false }
                    .font(.appHeadline)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                    .background(AppColors.accent, in: Capsule())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 40)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.questions.isEmpty && !vm.isLoading {
            VStack(spacing: 16) {
                Text("Could not load quiz.")
                    .foregroundStyle(.secondary)
                if let err = vm.errorMessage {
                    Text(err).font(.appCaption).foregroundStyle(.red)
                }
                Button("Retry") {
                    Task {
                        if let userId = appState.currentUser?.id.uuidString {
                            await vm.fetchQuestions(userId: userId)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if showPreScreen {
            QuizPreScreenView(onStart: {
                withAnimation { showPreScreen = false }
            })
        } else if let question = vm.currentQuestion {
            QuizQuestionView(
                vm: vm,
                question: question,
                onNext: {
                    if vm.isLastQuestion {
                        Task {
                            if let userId = appState.currentUser?.id.uuidString {
                                await vm.submit(userId: userId)
                                if vm.isDone { showResults = true }
                            }
                        }
                    } else {
                        vm.advance()
                    }
                }
            )
        }
    }

    var body: some View {
        NavigationStack {
            quizContent
            .navigationDestination(isPresented: $showResults) {
                QuizResultsView(isFirstTime: vm.isFirstQuizSubmission, onComplete: { isPresented = false })
            }
            .navigationBarHidden(false)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { isPresented = false }
                }
            }
        }
        .task {
            if let userId = appState.currentUser?.id.uuidString {
                await vm.fetchQuestions(userId: userId)
                if vm.isFirstTimeUser { showPreScreen = true }
                // Prefetch all option images in background so they hit cache when rendered
                Task {
                    let urls = vm.questions.flatMap { $0.options }.compactMap { $0.imageUrl }.compactMap { URL(string: $0) }
                    await withTaskGroup(of: Void.self) { group in
                        for url in urls {
                            group.addTask { await CachedImageLoader.prefetch(url: url) }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - QuizPreScreenView

private struct QuizPreScreenView: View {
    let onStart: () -> Void

    var body: some View {
        VStack(spacing: 32) {
            Spacer()
            
            Image(systemName: "sparkles")
                .font(.system(size: 60))
                .foregroundStyle(AppColors.accent)
            
            VStack(spacing: 16) {
                Text("Finding Your Vibe")
                    .font(.appDisplaySM)
                
                Text("Don't worry about whether you \"like\" the specific example shown—just focus on whether the aesthetic or vibe feels like you.")
                    .font(.appBody)
                    .multilineTextAlignment(.center)
                    .lineSpacing(6)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
            }
            
            Spacer()
            
            Button(action: onStart) {
                Text("GOT IT")
                    .font(.appHeadline.bold())
                    .kerning(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .foregroundStyle(.white)
                    .background(AppColors.accent, in: Capsule())
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
    }
}

// MARK: - QuizQuestionView

private struct QuizQuestionView: View {
    @Bindable var vm: QuizViewModel
    let question: QuizQuestion
    let onNext: () -> Void

    // XP counter — 10 XP per answered question, animates up
    private static let xpPerQuestion = 10
    @State private var displayedXP: Int = 0
    @State private var xpBumpScale: CGFloat = 1.0

    // Image questions: 2-col grid. Text-only: single column.
    private var hasImages: Bool { question.options.contains { $0.imageUrl != nil } }
    private var columns: [GridItem] {
        hasImages
            ? [GridItem(.flexible()), GridItem(.flexible())]
            : [GridItem(.flexible())]
    }

    var body: some View {
        VStack(spacing: 0) {
            // ── Progress ─────────────────────────────────────────
            VStack(spacing: 10) {
                HStack {
                    if vm.canGoBack {
                        Button { vm.goBack() } label: {
                            Image(systemName: "chevron.left")
                                .font(.appBodyBold)
                                .foregroundStyle(.primary)
                        }
                    } else {
                        Spacer().frame(width: 28)
                    }
                    Spacer()
                    // XP counter
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.appCaption2Bold)
                            .foregroundStyle(AppColors.accent)
                        Text("+\(displayedXP) XP")
                            .font(.appCaptionBold)
                            .foregroundStyle(AppColors.accent)
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(AppColors.accent.opacity(0.1), in: Capsule())
                    .scaleEffect(xpBumpScale)
                    .animation(.spring(response: 0.3, dampingFraction: 0.5), value: xpBumpScale)
                    .onChange(of: vm.currentIndex) { _, newIndex in
                        let earned = newIndex * Self.xpPerQuestion
                        withAnimation(.easeOut(duration: 0.4)) { displayedXP = earned }
                        xpBumpScale = 1.25
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.5).delay(0.05)) {
                            xpBumpScale = 1.0
                        }
                    }
                    Spacer()
                    
                    // Skip button
                    Button("Skip") {
                        if vm.isLastQuestion {
                            onNext()
                        } else {
                            vm.skip()
                        }
                    }
                    .font(.appCaptionBold)
                    .foregroundStyle(.secondary)
                    .frame(width: 44)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(.systemGray5))
                        Capsule()
                            .fill(AppColors.accent)
                            .frame(width: geo.size.width * vm.progress)
                            .animation(.spring(duration: 0.4), value: vm.progress)
                    }
                }
                .frame(height: 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 16)

            // ── Content ───────────────────────────────────────────
            ScrollView {
                VStack(spacing: 24) {
                    // Question text
                    Text(question.questionText)
                        .font(.appDisplaySM)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20)

                    // Options
                    LazyVGrid(columns: columns, spacing: hasImages ? 14 : 10) {
                        ForEach(question.options) { option in
                            OptionCard(
                                option: option,
                                isSelected: vm.selectedOptionId == option.id,
                                hasImages: hasImages,
                                onTap: {
                                    vm.selectOption(option.id)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                        onNext()
                                    }
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 32)
            }

            // ── Bottom bar ────────────────────────────────────────
            Group {
                if vm.isLastQuestion {
                    Button(action: onNext) {
                        if vm.isSubmitting {
                            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
                        } else {
                            Text("SUBMIT")
                                .font(.appHeadline.bold())
                                .kerning(1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .foregroundStyle(.white)
                                .background(
                                    vm.selectedOptionId != nil ? AppColors.accent : Color(.systemGray4),
                                    in: Capsule()
                                )
                        }
                    }
                    .disabled(vm.selectedOptionId == nil || vm.isSubmitting)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                } else if vm.canGoBack {
                    Button { vm.goBack() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.left")
                            Text("Back")
                        }
                        .font(.appSubheadlineBold)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                    }
                    .padding(.horizontal, 20)
                } else {
                    Spacer().frame(height: 52)
                }
            }
            .background(.ultraThinMaterial)
        }
    }
}

// MARK: - OptionCard

private struct OptionCard: View {
    let option: QuestionOption
    let isSelected: Bool
    let hasImages: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 0) {
                if let imageUrl = option.imageUrl, let url = URL(string: imageUrl) {
                    CachedAsyncImage(url: url)
                        .clipShape(RoundedRectangle(cornerRadius: 11))
                }

                if let text = option.optionText, !text.isEmpty {
                    Text(text)
                        .font(.workSans(size: hasImages ? 16 : 20, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(isSelected ? AppColors.accent : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, hasImages ? 8 : 14)
                        .frame(maxWidth: .infinity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        isSelected ? AppColors.accent : Color(.systemGray4),
                        lineWidth: isSelected ? 2.5 : 1
                    )
            )
            .animation(.easeOut(duration: 0.15), value: isSelected)
        }
        .buttonStyle(.plain)
    }
}
