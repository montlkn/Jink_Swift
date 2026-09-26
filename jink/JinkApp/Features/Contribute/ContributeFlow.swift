import SwiftUI
import CoreLocation

/// What the flow is attached to. A resolved building carries a BIN; a
/// freeform pin (no nearby building, or the user rejected the guess) carries
/// only a coordinate. Scoped to the generic entry points (map `+`, AR MAKE A
/// POST, Passport `+`) — a lore/plaque/wiki subject never reaches this flow;
/// DossierActionStrip and CommunityContributionSection already call
/// ContributeSheet directly with their own entity and aren't rewired here.
struct ContributeSubject: Equatable {
    var bin: String? = nil
    var title: String? = nil
    var address: String? = nil
    var coordinate: CLLocationCoordinate2D? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bin == rhs.bin && lhs.title == rhs.title && lhs.address == rhs.address
    }
}

enum ContributeKind: String, CaseIterable {
    case photo = "POST"
    case event = "EVENT"
    case story = "STORY"
    case correction = "FIX"
}

/// Single entry point for the app's three generic "add something" affordances
/// (map `+`, AR's MAKE A POST, Passport `+`), which used to each duplicate
/// their own picker → nearest-building resolve → compose chain. Four equal
/// kind chips.
///
/// Composers are PUSHED into one NavigationStack, not presented as a second
/// sheet — presenting a new sheet from inside another sheet's `onDismiss`
/// raced `ContributePickerWrapper`'s own manual `picker.dismiss(animated:)`
/// (a pre-existing quirk there) and silently dropped the whole flow instead
/// of showing the composer. Push doesn't have that race.
struct ContributeFlow: View {
    var subject: ContributeSubject = ContributeSubject()
    var image: UIImage? = nil
    /// For `contribute_opened` analytics — the caller states its own name
    /// rather than this view guessing it from other params.
    var entry: String = "unknown"

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(LocationService.self) private var locationService

    private enum Step: Hashable {
        case compose(ContributeKind)
    }

    @State private var resolvedSubject: ContributeSubject
    @State private var pickedImage: UIImage?
    @State private var showPicker = false
    @State private var path = NavigationPath()
    /// Which kind the photo picker was opened for — POST's and EVENT's chips
    /// both route through the same picker sheet.
    @State private var pendingPhotoKind: ContributeKind = .photo

    init(subject: ContributeSubject = ContributeSubject(), image: UIImage? = nil, entry: String = "unknown") {
        self.subject = subject
        self.image = image
        self.entry = entry
        _resolvedSubject = State(initialValue: subject)
        _pickedImage = State(initialValue: image)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                // AR already knows it's a photo post before this view opens —
                // no kind to ask, so skip straight to the composer instead of
                // adding a screen the old MAKE A POST button never had.
                if image != nil {
                    directPhotoComposer
                } else {
                    chooser
                }
            }
            .navigationDestination(for: Step.self) { step in
                switch step {
                case .compose(let kind):
                    composer(for: kind)
                }
            }
        }
        // Deferred to onDismiss rather than done inline in onPick: pushing
        // the nav path at the same instant the picker sheet is dismissing
        // raced the two animations.
        .sheet(isPresented: $showPicker, onDismiss: {
            if pickedImage != nil {
                path.append(Step.compose(pendingPhotoKind))
            }
        }) {
            ContributePickerWrapper(
                onPick: { pickedImage, location in
                    self.pickedImage = pickedImage
                    if let location {
                        resolveBuilding(at: location)
                    }
                    showPicker = false
                },
                onCancel: { showPicker = false }
            )
            .ignoresSafeArea()
        }
        .onAppear {
            PostHogService.shared.capture("contribute_opened", properties: [
                "entry": entry, "preselected_kind": "none"
            ])
        }
    }

    /// AR's entry: no kind picker, no forced EVENT/POST choice — the
    /// composer's own modeSwitch stays visible, matching prior AR behavior.
    @ViewBuilder
    private var directPhotoComposer: some View {
        if let pickedImage {
            let coord = resolvedSubject.coordinate ?? locationService.location?.coordinate
            if let coord {
                CommunityPostSheet(
                    image: pickedImage,
                    latitude: coord.latitude,
                    longitude: coord.longitude,
                    buildingBin: resolvedSubject.bin,
                    buildingAddress: resolvedSubject.address
                )
            } else {
                WaitingForFixView(onCancel: { dismiss() })
            }
        }
    }

    // MARK: - Step 1: subject preview + kind picks

    private var chooser: some View {
        VStack(spacing: 0) {
            TerminalHeader(title: "CONTRIBUTE", backAction: { dismiss() }, context: .sheet)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if resolvedSubject.title != nil || resolvedSubject.address != nil {
                        subjectPreview
                    }
                    kindChips
                }
                .padding(20)
            }
        }
        .background(AppColors.paper.background.ignoresSafeArea())
    }

    /// Read-only — set by whoever opened the flow (AR's confirmed candidate,
    /// a dossier's known entity). This flow never asks the user to search for
    /// a place itself: ContributeSheet already owns that UI for FIX/STORY, and
    /// the photo path resolves silently from the photo's own coordinate.
    private var subjectPreview: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("AT")
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
            Text(resolvedSubject.title ?? resolvedSubject.address ?? "")
                .font(.appSubheadlineSemi)
            if let address = resolvedSubject.address, address != resolvedSubject.title {
                Text(address)
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var kindChips: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What are you adding?")
                .font(.appHeadline)
            ForEach(ContributeKind.allCases, id: \.self) { candidate in
                Button {
                    PostHogService.shared.capture("contribute_kind_changed", properties: ["from": "none", "to": candidate.rawValue])
                    switch candidate {
                    case .photo, .event:
                        pendingPhotoKind = candidate
                        showPicker = true
                    case .story, .correction:
                        path.append(Step.compose(candidate))
                    }
                } label: {
                    HStack {
                        Text(candidate.rawValue)
                            .font(.appMonospacedCaption(size: 13, weight: .bold))
                        Spacer()
                    }
                    .foregroundStyle(.primary)
                    .padding(.vertical, 14)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                    .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func resolveBuilding(at location: CLLocationCoordinate2D) {
        // A picked photo always gets a fresh lookup — the flow starts with no
        // subject on this path (map `+` / Passport `+`), so there's nothing
        // stale to carry over. AR hands the flow an image up front and never
        // takes this branch.
        resolvedSubject.coordinate = location
        Task {
            let building = await ExploreViewModel().nearestBuilding(lat: location.latitude, lng: location.longitude)
            resolvedSubject.bin = building?.bin
            resolvedSubject.title = building?.name
            resolvedSubject.address = building?.address
        }
    }

    // MARK: - Step 2: hand off to the existing composer, each as its own sheet

    @ViewBuilder
    private func composer(for kind: ContributeKind) -> some View {
        switch kind {
        case .photo, .event:
            if let pickedImage {
                let coord = resolvedSubject.coordinate ?? locationService.location?.coordinate
                if let coord {
                    CommunityPostSheet(
                        image: pickedImage,
                        latitude: coord.latitude,
                        longitude: coord.longitude,
                        buildingBin: resolvedSubject.bin,
                        buildingAddress: resolvedSubject.address,
                        initialMode: kind == .event ? .event : .post,
                        hideModeSwitch: true
                    )
                } else {
                    WaitingForFixView(onCancel: { dismiss() })
                }
            }
        case .story, .correction:
            ContributeSheet(
                kind: resolvedSubject.bin != nil ? .building : .place,
                entityId: resolvedSubject.bin ?? "",
                entityTitle: resolvedSubject.title ?? "",
                entitySubtitle: resolvedSubject.address,
                accent: AppColors.accent,
                preselected: kind == .story ? [ContributableFields.note] : [],
                headerTitle: kind.rawValue
            )
            .environment(appState)
        }
    }
}
