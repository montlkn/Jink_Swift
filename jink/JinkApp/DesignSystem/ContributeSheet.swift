import SwiftUI
import UIKit
import MapKit
import Auth
import PhotosUI

// The write half of the community layer. Pick a field to correct (or "a fact"
// note), enter the value with a control suited to the field (text, year wheel,
// date wheel, category chips, maps-style location autocomplete), submit. No
// verification — it lands as a marked community contribution alongside the
// canonical record. Signed-in only.
struct ContributeSheet: View {
    let kind: SavedRef.Kind
    let entityId: String
    let entityTitle: String
    var entitySubtitle: String? = nil
    let accent: Color
    /// When set, opens straight onto this field.
    var preselected: ContributableField? = nil
    /// Overrides the header title (e.g. "STORY" / "FIX" from ContributeFlow)
    /// so two entry points into this same sheet don't read as one screen.
    var headerTitle: String = "CONTRIBUTE"

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    private var service: CommunityContributionService { .shared }

    @State private var selected: ContributableField
    @State private var value = ""
    @State private var submitting = false
    @State private var error: String? = nil
    @State private var addressCompleter = AddressCompleter()
    @FocusState private var textFocused: Bool
    @State private var pickedImages: [UIImage] = []
    @State private var showImagePicker = false
    /// Optional photos attached alongside a NOTE/FIX field (not the dedicated
    /// PHOTO field above, which stands alone). Persists across field switches
    /// — unlike `pickedImages`, picking a different field doesn't clear this.
    @State private var attachedImages: [UIImage] = []
    @State private var showAttachPicker = false
    /// XP this submission earned, shown briefly before the sheet closes.
    @State private var awardedXP: Int? = nil

    // Subject (what this contribution is about). Normally handed in by the
    // surface that opened the screen. When it isn't — the passport "+" and the
    // map's always-on contribute button both open with no entity — the form is
    // identical, with a location row at the top that names the spot.
    @State private var subjectId: String
    @State private var subjectTitle: String
    @State private var subjectSubtitle: String?
    @State private var subjectQuery = ""
    @State private var subjectCompleter = AddressCompleter()
    @State private var resolvingSubject = false

    /// True when the caller handed in no entity: the user names the spot here.
    private var subjectIsFreeform: Bool { entityId.isEmpty }
    /// A freeform subject still needs a location before anything can be filed.
    private var subjectMissing: Bool { subjectId.isEmpty }

    init(kind: SavedRef.Kind, entityId: String, entityTitle: String,
         entitySubtitle: String? = nil, accent: Color,
         preselected: ContributableField? = nil,
         headerTitle: String = "CONTRIBUTE") {
        self.kind = kind
        self.entityId = entityId
        self.entityTitle = entityTitle
        self.entitySubtitle = entitySubtitle
        self.accent = accent
        self.preselected = preselected
        self.headerTitle = headerTitle
        let fallback = Self.structuredFields(kind: kind, freeform: entityId.isEmpty).first
            ?? ContributableFields.note
        _selected = State(initialValue: preselected ?? fallback)
        _subjectId = State(initialValue: entityId)
        _subjectTitle = State(initialValue: entityTitle)
        _subjectSubtitle = State(initialValue: entitySubtitle)
    }

    /// A spot the user pins themselves is a structure until proven otherwise, so
    /// it gets the building register (NAME…USE) rather than the thinner `place`
    /// set — the freeform entry points must offer the same chips as a building.
    private static func structuredFields(kind: SavedRef.Kind, freeform: Bool) -> [ContributableField] {
        ContributableFields.fields(for: freeform ? .building : kind)
    }

    /// Structured fields for this subject, plus the universal note + link + photo.
    private var options: [ContributableField] {
        Self.structuredFields(kind: kind, freeform: subjectIsFreeform)
            + [ContributableFields.note, ContributableFields.link, ContributableFields.photo]
    }
    private var canSubmit: Bool {
        guard !submitting, !subjectMissing else { return false }
        if selected.input == .image { return !pickedImages.isEmpty }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if selected.input == .link { return Self.isPlausibleURL(trimmed) }
        return true
    }
    private static func isPlausibleURL(_ s: String) -> Bool {
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host?.contains(".") == true
    }
    private var currentYear: Int { Calendar.current.component(.year, from: Date()) }

    // Exactly the screen shape PassagesView / StampsView / ListsView use: an
    // opaque page, a TerminalHeader whose chevron calls dismiss(), the nav bar
    // hidden, and terminalHeaderScreenChrome() re-enabling the system
    // interactive pop. Pushed into a NavigationStack, that gives a real parent
    // underneath the back-swipe — no hand-rolled drag, nothing to reveal.
    var body: some View {
        ZStack {
            AppColors.paper.background
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismissKeyboard() }   // tap off an input = hide keyboard

            VStack(alignment: .leading, spacing: 0) {
                TerminalHeader(
                    title: headerTitle,
                    backAction: { dismiss() }
                )

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        // The location row is the first row of the SAME form —
                        // never a gate that hides the rest of it.
                        if subjectIsFreeform {
                            subjectPicker
                        } else {
                            subjectBlock
                        }

                        // Field picker
                        VStack(alignment: .leading, spacing: 8) {
                            fieldLabel("WHAT ARE YOU ADDING?")
                            FieldChips(options: options, selectedKey: selected.key, accent: accent) { field in
                                selectField(field)
                            }
                        }

                        // Value entry — control depends on the field's input type.
                        VStack(alignment: .leading, spacing: 8) {
                            fieldLabel(editorTitle)
                            valueEditor
                        }

                        // Optional photos alongside a text field (NOTE, FIX, etc).
                        // The dedicated PHOTO field above is its own thing —
                        // this doesn't apply there.
                        if selected.input != .image {
                            attachPhotosRow
                        }

                        if let error {
                            Text(error)
                                .font(.appMonospacedCaption(size: 11, weight: .medium))
                                .foregroundStyle(AppColors.error)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text("Added as a community contribution, shown alongside the record — not a replacement. You can edit or remove it anytime.")
                            .font(.appMonospacedCaption(size: 10, weight: .regular))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)

                        Color.clear.frame(height: 8)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                }
                .scrollDismissesKeyboard(.interactively)

                submitButton
            }

            if let awardedXP {
                xpConfirmation(awardedXP)
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .onAppear { seedIfNeeded(for: selected) }
    }

    /// Filed-and-paid confirmation. Deliberately the same typographic register
    /// as the rest of the ledger — a stamp, not a game popup.
    private func xpConfirmation(_ xp: Int) -> some View {
        ZStack {
            AppColors.paper.background.opacity(0.94).ignoresSafeArea()
            VStack(spacing: 10) {
                Text("FILED")
                    .font(.appMonospacedCaption(size: 12, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(AppColors.ink.tertiary)
                Text("+\(xp) XP")
                    .font(.appMonospacedCaption(size: 34, weight: .bold))
                    .foregroundStyle(accent)
                Text(ContributableFields.label(forKey: selected.key))
                    .font(.appMonospacedCaption(size: 11, weight: .medium))
                    .tracking(1.2)
                    .foregroundStyle(AppColors.ink.secondary)
            }
        }
        .transition(.opacity)
        .allowsHitTesting(false)
    }

    // MARK: - Location row (first row when no subject was handed in)

    private var subjectPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            fieldLabel("WHERE IS THIS?")
            if !subjectMissing {
                // Chosen: show it the way a handed-in subject is shown, with a
                // way back to searching.
                HStack(alignment: .firstTextBaseline) {
                    subjectBlock
                    Spacer()
                    Button("Change") {
                        subjectId = ""
                        subjectQuery = ""
                        subjectCompleter.suggestions = []
                    }
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .foregroundStyle(accent)
                }
            }
            Text("Search the building, address, or spot you want to add something to.")
                .font(.appMonospacedCaption(size: 10, weight: .regular))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            boxed {
                TextField("Search an address or place", text: $subjectQuery)
                    .font(.appBody)
                    .focused($textFocused)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onChange(of: subjectQuery) { _, new in subjectCompleter.update(new) }
            }

            if resolvingSubject {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Locating…")
                        .font(.appMonospacedCaption(size: 10, weight: .regular))
                        .foregroundStyle(.secondary)
                }
            }

            if !subjectCompleter.suggestions.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(subjectCompleter.suggestions.prefix(6).enumerated()), id: \.offset) { _, s in
                        Button {
                            resolveSubject(s)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.title)
                                    .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary)
                                if !s.subtitle.isEmpty {
                                    Text(s.subtitle)
                                        .font(.appMonospacedCaption(size: 10, weight: .regular))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                    }
                }
                .overlay(Rectangle().stroke(Color.primary.opacity(0.4), lineWidth: 1))
            }
        }
    }

    /// Turn a picked completion into a stable subject id. Coordinates (5dp ≈ 1m)
    /// make the id reproducible for the same spot; the text form is the fallback
    /// when the geocode can't be resolved.
    private func resolveSubject(_ completion: MKLocalSearchCompletion) {
        dismissKeyboard()
        subjectCompleter.suggestions = []
        let title = completion.title
        let subtitle = completion.subtitle
        subjectQuery = [title, subtitle].filter { !$0.isEmpty }.joined(separator: ", ")
        resolvingSubject = true
        Task {
            var id: String? = nil
            if let response = try? await MKLocalSearch(request: .init(completion: completion)).start(),
               let coord = response.mapItems.first?.placemark.coordinate {
                id = String(format: "loc:%.5f,%.5f", coord.latitude, coord.longitude)
            }
            await MainActor.run {
                resolvingSubject = false
                subjectTitle = title
                subjectSubtitle = subtitle.isEmpty ? nil : subtitle
                subjectId = id ?? "loc:\(subjectQuery.lowercased())"
                seedIfNeeded(for: selected)
            }
        }
    }

    // MARK: - Subject + chrome

    private var subjectBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(subjectTitle)
                .font(.appHeadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let sub = subjectSubtitle, !sub.isEmpty {
                Text(sub.uppercased())
                    .font(.appMonospacedCaption(size: 10, weight: .regular))
                    .tracking(0.5)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(1.5)
            .foregroundStyle(.secondary)
    }

    private var editorTitle: String {
        switch selected.input {
        case .multiline: return "THE FACT"
        case .category:  return "\(selected.label) — PICK ONE"
        case .location:  return "\(selected.label) — SEARCH"
        case .year, .date: return selected.label
        case .text:      return "\(selected.label) — VALUE"
        case .link:      return "\(selected.label) — URL"
        case .image:     return "\(selected.label) — CAPTION OPTIONAL"
        }
    }

    // MARK: - Value editor (per input type)

    @ViewBuilder
    private var valueEditor: some View {
        switch selected.input {
        case .text:
            boxed {
                TextField(selected.placeholder, text: $value)
                    .font(.appBody)
                    .focused($textFocused)
                    .submitLabel(.done)
                    .onSubmit { dismissKeyboard() }
            }

        case .link:
            VStack(alignment: .leading, spacing: 6) {
                boxed {
                    TextField(selected.placeholder, text: $value)
                        .font(.appBody)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($textFocused)
                        .submitLabel(.done)
                        .onSubmit { dismissKeyboard() }
                }
                if !value.isEmpty && !Self.isPlausibleURL(value) {
                    Text("Needs a full link, starting with http:// or https://")
                        .font(.appMonospacedCaption(size: 10, weight: .regular))
                        .foregroundStyle(.tertiary)
                }
            }

        case .image:
            VStack(alignment: .leading, spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(pickedImages.enumerated()), id: \.offset) { i, img in
                            ZStack(alignment: .topTrailing) {
                                Image(uiImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 90, height: 90)
                                    .clipped()
                                Button {
                                    pickedImages.remove(at: i)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 16))
                                        .foregroundStyle(.white, .black.opacity(0.6))
                                        .padding(3)
                                }
                            }
                            .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                        }
                        Button {
                            showImagePicker = true
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 18, weight: .semibold))
                                Text("ADD")
                                    .font(.appMonospacedCaption(size: 9, weight: .bold))
                            }
                            .frame(width: 90, height: 90)
                            .foregroundStyle(.secondary)
                            .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                boxed {
                    TextField("Add a caption (optional)", text: $value)
                        .font(.appBody)
                        .focused($textFocused)
                        .submitLabel(.done)
                        .onSubmit { dismissKeyboard() }
                }
            }
            .sheet(isPresented: $showImagePicker) {
                MultiImagePicker(selectionLimit: 10) { images in
                    pickedImages.append(contentsOf: images)
                }
            }

        case .multiline:
            boxed {
                ZStack(alignment: .topLeading) {
                    if value.isEmpty {
                        Text(selected.placeholder)
                            .font(.appBody)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8).padding(.leading, 5)
                    }
                    TextEditor(text: $value)
                        .font(.appBody)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                        .focused($textFocused)
                }
            }

        case .year:
            Picker("", selection: Binding(
                get: { Int(value) ?? currentYear },
                set: { value = String($0) }
            )) {
                ForEach(yearRange, id: \.self) { Text(String($0)).tag($0) }
            }
            .pickerStyle(.wheel)
            .frame(maxWidth: .infinity)
            .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))

        case .date:
            DatePicker(
                "",
                selection: Binding(
                    get: { Self.dateFormatter.date(from: value) ?? Date() },
                    set: { value = Self.dateFormatter.string(from: $0) }
                ),
                in: Self.earliestDate...Date(),
                displayedComponents: .date
            )
            .datePickerStyle(.wheel)
            .labelsHidden()
            .frame(maxWidth: .infinity)
            .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))

        case .category:
            FieldChips(
                options: selected.options.map { ContributableField(key: $0, label: $0.uppercased(), placeholder: "") },
                selectedKey: value,
                accent: accent
            ) { picked in
                value = picked.key
                dismissKeyboard()
            }

        case .location:
            VStack(alignment: .leading, spacing: 0) {
                boxed {
                    TextField(selected.placeholder, text: $value)
                        .font(.appBody)
                        .focused($textFocused)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onChange(of: value) { _, newValue in addressCompleter.update(newValue) }
                        .onSubmit { dismissKeyboard() }
                }
                if !addressCompleter.suggestions.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(addressCompleter.suggestions.prefix(5).enumerated()), id: \.offset) { _, s in
                            Button {
                                value = [s.title, s.subtitle].filter { !$0.isEmpty }.joined(separator: ", ")
                                addressCompleter.suggestions = []
                                dismissKeyboard()
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.title)
                                        .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    if !s.subtitle.isEmpty {
                                        Text(s.subtitle)
                                            .font(.appMonospacedCaption(size: 10, weight: .regular))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                        }
                    }
                    .overlay(Rectangle().stroke(Color.primary.opacity(0.4), lineWidth: 1))
                    .padding(.top, 4)
                }
            }
        }
    }

    private var attachPhotosRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldLabel("PHOTOS — OPTIONAL")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(attachedImages.enumerated()), id: \.offset) { i, img in
                        ZStack(alignment: .topTrailing) {
                            Image(uiImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 72, height: 72)
                                .clipped()
                            Button {
                                attachedImages.remove(at: i)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.white, .black.opacity(0.6))
                                    .padding(3)
                            }
                        }
                        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                    }
                    Button {
                        showAttachPicker = true
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 15, weight: .semibold))
                            Text("ADD")
                                .font(.appMonospacedCaption(size: 8, weight: .bold))
                        }
                        .frame(width: 72, height: 72)
                        .foregroundStyle(.secondary)
                        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .sheet(isPresented: $showAttachPicker) {
            MultiImagePicker(selectionLimit: 10) { images in
                attachedImages.append(contentsOf: images)
            }
        }
    }

    private func boxed<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(8)
            .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
    }

    private var yearRange: [Int] { Array((1600...currentYear).reversed()) }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy"
        return f
    }()
    private static let earliestDate: Date = {
        DateComponents(calendar: .current, year: 1600, month: 1, day: 1).date ?? Date.distantPast
    }()

    // MARK: - Submit

    private var submitButton: some View {
        VStack(spacing: 6) {
            // Say WHY it's off rather than leaving a dead grey bar.
            if subjectMissing {
                Text("Pick a location above to file this.")
                    .font(.appMonospacedCaption(size: 10, weight: .regular))
                    .foregroundStyle(.tertiary)
            }
            Button(action: submit) {
                HStack(spacing: 8) {
                    if submitting { ProgressView().tint(.white) }
                    Text(submitting ? "SUBMITTING…" : "SUBMIT")
                        .font(.appMonospacedCaption(size: 15, weight: .bold))
                        .tracking(2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .foregroundStyle(.white)
                .background(canSubmit ? AppColors.accent : Color.gray.opacity(0.4))
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }

    private func submit() {
        guard let uid = appState.currentUser?.id.uuidString else {
            error = "Sign in to contribute."
            return
        }
        dismissKeyboard()
        submitting = true
        error = nil
        Task {
            let handle = await service.authorName(for: uid)
            let outcome: CommunityContributionService.SubmitOutcome
            if selected.input == .image {
                let datas = pickedImages.compactMap { img -> Data? in
                    img.resizedToFit(maxDimension: 1920).jpegData(compressionQuality: 0.75)
                }
                if datas.count < pickedImages.count {
                    print("[ContributeSheet] \(pickedImages.count - datas.count) image(s) failed JPEG encoding")
                }
                outcome = await service.submitPhotos(
                    entityType: kind.rawValue,
                    entityId: subjectId,
                    images: datas,
                    caption: value,
                    userId: uid,
                    authorName: handle
                )
            } else {
                outcome = await service.submit(
                    entityType: kind.rawValue,
                    entityId: subjectId,
                    fieldKey: selected.key,
                    value: value,
                    userId: uid,
                    authorName: handle
                )
                // Best-effort: a photo attach failing shouldn't undo or block
                // the text submission that already succeeded.
                if case .success = outcome, !attachedImages.isEmpty {
                    let datas = attachedImages.compactMap { img -> Data? in
                        img.resizedToFit(maxDimension: 1920).jpegData(compressionQuality: 0.75)
                    }
                    let photoOutcome = await service.submitPhotos(
                        entityType: kind.rawValue,
                        entityId: subjectId,
                        images: datas,
                        caption: nil,
                        userId: uid,
                        authorName: handle
                    )
                    if case .failure(let detail) = photoOutcome {
                        print("[ContributeSheet] attached-photo submit failed — \(detail)")
                    }
                }
            }
            await MainActor.run {
                submitting = false
                switch outcome {
                case .success(let xp):
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    // Show what it earned before leaving. 0 means this field was
                    // already paid for — say nothing rather than flash "+0".
                    if xp > 0 {
                        withAnimation(.easeOut(duration: 0.18)) { awardedXP = xp }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { dismiss() }
                    } else {
                        dismiss()
                    }
                case .failure(let detail):
                    // Surface the real cause. The generic line hid missing
                    // buckets / RLS blocks and made this undiagnosable.
                    print("[ContributeSheet] submit failed — \(detail)")
                    error = "Couldn't submit. \(detail)"
                }
            }
        }
    }

    // MARK: - Field switching + keyboard

    /// Change the active field: clear the carried value, seed sensible defaults
    /// for wheel inputs, and focus text where a keyboard is wanted.
    private func selectField(_ field: ContributableField) {
        guard field.key != selected.key else { return }
        withAnimation(.easeInOut(duration: 0.12)) { selected = field }
        value = ""
        error = nil
        addressCompleter.suggestions = []
        pickedImages = []
        seedIfNeeded(for: field)
        // Only text-entry inputs should raise the keyboard.
        switch field.input {
        case .text, .multiline, .location, .link:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { textFocused = true }
        case .year, .date, .category, .image:
            dismissKeyboard()
        }
    }

    /// Wheel inputs display a value even before interaction — seed it so the
    /// shown default is what gets submitted (matches picker semantics).
    private func seedIfNeeded(for field: ContributableField) {
        guard value.isEmpty else { return }
        switch field.input {
        case .year: value = String(currentYear)
        case .date: value = Self.dateFormatter.string(from: Date())
        default:    break
        }
    }

    private func dismissKeyboard() {
        textFocused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
    }
}

// MARK: - Navigation stack detection
//
// The contribute screen must be PUSHED so the back-swipe reveals its real
// parent. Two of its entry points render inside dossier sheets, and only some
// of those sheets wrap their content in a NavigationStack (BuildingInfoView and
// LoreEventSheet do; LoreDetailSheet, PlaqueSheet and PlacePin do not — those
// files are owned by other work right now). This probe walks the responder
// chain the same way SwipeBackEnablerView does and reports whether there is a
// UINavigationController to push into, so the caller picks the push when one
// exists and supplies its own stack when it doesn't.
struct NavigationStackProbe: UIViewRepresentable {
    let onResolve: (Bool) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            var responder: UIResponder? = uiView
            while let r = responder {
                if r is UINavigationController { onResolve(true); return }
                responder = r.next
            }
            onResolve(false)
        }
    }
}

// MARK: - Field chips (also reused for category picking)

private struct FieldChips: View {
    let options: [ContributableField]
    let selectedKey: String
    let accent: Color
    let onPick: (ContributableField) -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(options) { field in
                let isOn = field.key == selectedKey
                Button { onPick(field) } label: {
                    Text(field.label)
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(isOn ? .white : .primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(isOn ? accent : Color.clear)
                        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Multi-image picker (PHPickerViewController, selectionLimit configurable)

private struct MultiImagePicker: UIViewControllerRepresentable {
    let selectionLimit: Int
    let onPicked: ([UIImage]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = selectionLimit
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: MultiImagePicker
        init(_ parent: MultiImagePicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.dismiss()
            let providers = results.map(\.itemProvider).filter { $0.canLoadObject(ofClass: UIImage.self) }
            guard !providers.isEmpty else { return }
            var images: [UIImage?] = Array(repeating: nil, count: providers.count)
            let group = DispatchGroup()
            for (i, provider) in providers.enumerated() {
                group.enter()
                provider.loadObject(ofClass: UIImage.self) { image, _ in
                    images[i] = image as? UIImage
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                self.parent.onPicked(images.compactMap { $0 })
            }
        }
    }
}

private extension UIImage {
    func resizedToFit(maxDimension: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxDimension else { return self }
        let scale = maxDimension / longest
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}

// MARK: - Address autocomplete (maps-style)

@Observable
final class AddressCompleter: NSObject, MKLocalSearchCompleterDelegate {
    var suggestions: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        // Bias toward NYC so local streets/landmarks rank first.
        completer.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 40.73, longitude: -73.99),
            latitudinalMeters: 60_000, longitudinalMeters: 60_000
        )
    }

    func update(_ query: String) {
        let t = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 3 else { suggestions = []; return }
        completer.queryFragment = t
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        suggestions = completer.results
    }
    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        suggestions = []
    }
}
