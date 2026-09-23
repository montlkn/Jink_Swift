import SwiftUI

// MARK: - Full rating sheet

/// Every stop of the last wheel route, each with a 1-5 accuracy dial and an
/// optional note. Opened from the map tab (abandoned route) or at the end of a
/// walk that left stops unrated. Ratings already given mid-walk are prefilled.
struct RouteRatingSheet: View {
    let context: RouteRatingContext
    var onClose: () -> Void

    @State private var service = RouteRatingService.shared
    @State private var draft: [String: Int] = [:]
    @State private var notes: [String: String] = [:]
    @State private var noteOpen: Set<String> = []
    @State private var seeded = false
    @FocusState private var focusedNote: String?

    private var stops: [WheelRatingSession.Stop] { service.session?.stops ?? [] }

    private var intro: String {
        switch context {
        case .abandoned:
            return "Did you jink the last route? Tell Kit how close each stop was to what it said, and to what you were after."
        case .postRoute, .inRoute:
            return "Route done. How close was each stop to what Kit said, and to what you were after?"
        }
    }

    private var titleLine: String? {
        guard let s = service.session else { return nil }
        return (s.resolvedNoun ?? s.intentLabel).uppercased()
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "RATE THE ROUTE",
                status: titleLine,
                context: .sheet,
                rightView: {
                    AnyView(
                        Button("Not now", action: onClose)
                            .font(.appCaptionBold)
                            .foregroundStyle(.secondary)
                    )
                }
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(intro)
                        .font(.appTitle5)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                        .padding(.bottom, 20)

                    ForEach(stops) { stop in
                        row(stop)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)

            footer
        }
        .terminalHeaderScreenChrome()
        .onAppear(perform: seed)
    }

    private func seed() {
        guard !seeded, let s = service.session else { return }
        seeded = true
        draft = s.ratings
        notes = s.notes
        noteOpen = Set(s.notes.keys)
    }

    private func binding(_ id: String) -> Binding<Int?> {
        Binding(get: { draft[id] }, set: { draft[id] = $0 })
    }

    private func row(_ stop: WheelRatingSession.Stop) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(stop.index + 1)")
                    .font(.appMonospacedCaption(size: 11, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(AppColors.accent, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(stop.name)
                        .font(.appHeadlineSM)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(stop.kind.uppercased())
                        .font(.appMonospacedCaption(size: 8, weight: .black))
                        .tracking(1)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            if let said = stop.pitch ?? stop.writeup, !said.isEmpty {
                Text("KIT SAID")
                    .font(.appMonospacedCaption(size: 8, weight: .black))
                    .tracking(1)
                    .foregroundStyle(.tertiary)
                Text(said)
                    .font(.appSubheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            RatingDial(value: binding(stop.id))
                .padding(.top, 2)

            if noteOpen.contains(stop.id) {
                TextField("What was off, or right?", text: Binding(
                    get: { notes[stop.id] ?? "" },
                    set: { notes[stop.id] = String($0.prefix(500)) }
                ), axis: .vertical)
                .font(.appSubheadline)
                .lineLimit(1...4)
                .focused($focusedNote, equals: stop.id)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10).fill(AppColors.ink.hairline.opacity(0.25)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppColors.ink.hairline, lineWidth: 1))
            } else {
                Button {
                    noteOpen.insert(stop.id)
                    focusedNote = stop.id
                } label: {
                    Text("+ ADD A NOTE")
                        .font(.appMonospacedCaption(size: 10, weight: .black))
                        .tracking(1)
                        .foregroundStyle(AppColors.accent)
                }
                .buttonStyle(.plain)
            }

            Rectangle()
                .fill(AppColors.ink.hairline)
                .frame(height: 1)
                .padding(.top, 8)
        }
        .padding(.bottom, 16)
    }

    private var ratedCount: Int { stops.filter { draft[$0.id] != nil }.count }

    private var footer: some View {
        VStack(spacing: 8) {
            Button(action: submit) {
                Text(ratedCount == 0 ? "RATE AT LEAST ONE STOP" : "SEND \(ratedCount) OF \(stops.count)")
                    .font(.appHeadline.bold())
                    .kerning(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .foregroundStyle(.white)
                    .background(ratedCount == 0 ? AppColors.ink.hairline : AppColors.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(ratedCount == 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 24)
        .background(.regularMaterial)
    }

    private func submit() {
        guard let s = service.session else { onClose(); return }
        for stop in stops {
            guard let r = draft[stop.id] else { continue }
            let note = notes[stop.id]
            let cleanNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
            let savedNote = s.notes[stop.id]
            let unchanged = s.ratings[stop.id] == r
                && (cleanNote?.isEmpty ?? true ? nil : cleanNote) == savedNote
            // A mid-walk rating the user left alone keeps its in_route label.
            if unchanged { continue }
            service.rate(stopId: stop.id, rating: r, note: note, context: context)
        }
        service.finishRating()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onClose()
    }
}

// MARK: - In-route prompt

/// Shown over the walk right after a stop is checked in. One dial, save or skip.
struct StopRatingPrompt: View {
    let stop: WheelRatingSession.Stop
    let onSave: (Int) -> Void
    let onSkip: () -> Void

    @State private var value: Int? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("HOW CLOSE WAS KIT?")
                    .font(.appMonospacedCaption(size: 10, weight: .black))
                    .tracking(1.2)
                    .foregroundStyle(AppColors.accent)
                Spacer()
                Button("Skip", action: onSkip)
                    .font(.appCaptionBold)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
            }
            Text(stop.name)
                .font(.appHeadlineSM)
                .lineLimit(2)
            if let said = stop.pitch ?? stop.writeup, !said.isEmpty {
                Text(said)
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            RatingDial(value: $value, compact: true)
            Button {
                if let value { onSave(value) }
            } label: {
                Text("SAVE")
                    .font(.appMonospacedCaption(size: 12, weight: .black))
                    .tracking(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .foregroundStyle(.white)
                    .background(value == nil ? AppColors.ink.hairline : AppColors.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(value == nil)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.primary.opacity(0.1), lineWidth: 1))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }
}

// MARK: - Map tab

/// The small tab at the top of the wheel screen while the last wheel route is owed a rating.
struct RateLastRouteTab: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .trailing, spacing: 2) {
                Text("Did you jink the last route?")
                    .font(.appCaption2Semi)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 4) {
                    Text("RATE IT HERE")
                        .font(.appMonospacedCaption(size: 9, weight: .black))
                        .tracking(1)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 8, weight: .black))
                }
                .foregroundStyle(AppColors.accent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(AppColors.accent.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Did you jink the last route? Rate it here")
    }
}
