import SwiftUI
import UIKit
import MapKit
import CoreLocation
import Auth
import Supabase

// Shared community-post compose sheet + place search, extracted from the
// deleted shutter ScanView. Used by the AR overlay's community mode and the
// wrong-building correction flow.

// MARK: - Combined Place Searcher

struct PlaceResult: Hashable {
    let title: String
    let subtitle: String
    var bin: String? = nil  // non-nil for DB results, nil for MapKit results
}

@Observable
final class PlaceSearcher: NSObject, MKLocalSearchCompleterDelegate {
    var query = "" {
        didSet {
            let q = query.trimmingCharacters(in: .whitespaces)
            completer.queryFragment = q
            if q.isEmpty {
                dbResults = []
            } else {
                searchDB(q)
            }
        }
    }
    
    var results: [PlaceResult] {
        var merged = dbResults
        // Filter out MapKit results that roughly match DB results by title
        let mapKitConverted = mapKitResults.map { PlaceResult(title: $0.title, subtitle: $0.subtitle) }
        for mk in mapKitConverted {
            if !merged.contains(where: { $0.title.lowercased() == mk.title.lowercased() }) {
                merged.append(mk)
            }
        }
        return merged
    }

    private var completer = MKLocalSearchCompleter()
    private var mapKitResults: [MKLocalSearchCompletion] = []
    private var dbResults: [PlaceResult] = []
    private var searchTask: Task<Void, Never>? = nil

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = .pointOfInterest
    }
    
    func setRegion(latitude: Double, longitude: Double) {
        completer.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            latitudinalMeters: 500, longitudinalMeters: 500
        )
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        self.mapKitResults = completer.results
    }
    
    private func searchDB(_ q: String) {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000) // debounce
            if Task.isCancelled { return }
            let p = "%\(q)%"
            struct SimpleBuilding: Decodable {
                let bin: String?
                let building_name: String?
                let address: String?
            }
            if let rows: [SimpleBuilding] = try? await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("bin, building_name, address")
                .or("building_name.ilike.\(p),address.ilike.\(p)")
                .limit(10)
                .execute().value {

                let mapped = rows.compactMap { row -> PlaceResult? in
                    let name = row.building_name ?? row.address ?? ""
                    guard !name.isEmpty else { return nil }
                    let subtitle = row.building_name != nil ? (row.address ?? "Jink Database") : "Jink Database"
                    let cleanBin = row.bin.map { $0.replacingOccurrences(of: ".0", with: "") }
                    return PlaceResult(title: name, subtitle: subtitle, bin: cleanBin)
                }
                
                await MainActor.run {
                    if !Task.isCancelled {
                        self.dbResults = mapped
                    }
                }
            }
        }
    }
}

// MARK: - Community Post Compose Sheet
struct CommunityPostSheet: View {
    let image: UIImage
    let latitude: Double
    let longitude: Double
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var caption: String = ""
    @State private var placeName: String = ""
    @State private var linkUrl: String = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String? = nil
    @State private var imageExpanded = false
    
    @State private var placeSearcher = PlaceSearcher()
    @State private var showCompletions = false

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "COMMUNITY_POST",
                status: "SYNCED",
                context: .sheet
            )

            ScrollView {
                VStack(spacing: 20) {
                    // Preview image — tap to expand
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(height: 200)
                        .clipped()
                        .cornerRadius(12)
                        .padding(.horizontal)
                        .onTapGesture { imageExpanded = true }

                    // Place name field (Searchable)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Place name")
                            .font(.appHeadline)
                        TextField("Search nearby places...", text: $placeName)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.next)
                            .onChange(of: placeName) { _, newValue in
                                placeSearcher.query = newValue
                                showCompletions = !newValue.isEmpty
                            }

                        if showCompletions && !placeSearcher.results.isEmpty {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(placeSearcher.results, id: \.self) { result in
                                        Button {
                                            placeName = result.title
                                            showCompletions = false
                                        } label: {
                                            VStack(alignment: .leading) {
                                                Text(result.title)
                                                    .foregroundStyle(.primary)
                                                if !result.subtitle.isEmpty {
                                                    Text(result.subtitle)
                                                        .font(.appCaption)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            .padding(.vertical, 8)
                                            .padding(.horizontal, 12)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        Divider()
                                    }
                                }
                            }
                            .frame(maxHeight: 150)
                            .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
                        }
                    }
                    .padding(.horizontal)

                    // Caption field
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What did you find?")
                            .font(.appHeadline)
                        TextField("An interesting detail, a memory, a hidden gem...", text: $caption)
                            .submitLabel(.send)
                            .onSubmit {
                                if !caption.trimmingCharacters(in: .whitespaces).isEmpty && !isSubmitting {
                                    submitPost()
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(.horizontal)

                    // Optional link field
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Link (optional)")
                            .font(.appHeadline)
                        TextField("https://…", text: $linkUrl)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)
                        if !linkUrl.isEmpty && !Self.isPlausibleURL(linkUrl) {
                            Text("Needs a full link, starting with http:// or https://")
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal)

                    // Location indicator
                    HStack(spacing: 6) {
                        Image(systemName: "location.fill")
                            .font(.appCaption)
                            .foregroundStyle(AppColors.accent)
                        Text(String(format: "%.4f, %.4f", latitude, longitude))
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)

                    if let err = errorMessage {
                        Text(err)
                            .font(.appCaption)
                            .foregroundStyle(.red)
                            .padding(.horizontal)
                    }

                    Spacer()

                    Button(action: submitPost) {
                        HStack {
                            if isSubmitting { ProgressView().tint(.white) }
                            Text(isSubmitting ? "Posting..." : "Post to Community")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(caption.trimmingCharacters(in: .whitespaces).isEmpty ? Color.gray : AppColors.accent)
                        .foregroundStyle(.white)
                        .cornerRadius(12)
                    }
                    .disabled(caption.trimmingCharacters(in: .whitespaces).isEmpty || isSubmitting)
                    .padding(.horizontal)
                    .padding(.bottom, 20)
                }
            }
        }
        .background(Color(.systemBackground))
        .terminalHeaderScreenChrome()
        .fullScreenCover(isPresented: $imageExpanded) {
            FullScreenImageViewer(image: Image(uiImage: image), onDismiss: { imageExpanded = false })
        }
        .onAppear {
            placeSearcher.setRegion(latitude: latitude, longitude: longitude)
            Task {
                let loc = CLLocation(latitude: latitude, longitude: longitude)
                guard let placemark = try? await CLGeocoder().reverseGeocodeLocation(loc).first else { return }
                let street = [placemark.subThoroughfare, placemark.thoroughfare].compactMap { $0 }.joined(separator: " ")
                let resolved = placemark.name.flatMap { $0.isEmpty ? nil : $0 }
                    ?? (street.isEmpty ? nil : street)
                    ?? placemark.locality
                if let resolved, placeName.isEmpty {
                    placeName = resolved
                }
            }
        }
    }

    private static func isPlausibleURL(_ s: String) -> Bool {
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host?.contains(".") == true
    }

    private func submitPost() {
        guard appState.currentUser?.id.uuidString != nil else {
            errorMessage = "Not signed in"
            return
        }
        let resized = image.resizedToFit(maxDimension: 1920)
        guard let imageData = resized.jpegData(compressionQuality: 0.75) else {
            errorMessage = "Image error"
            return
        }
        let trimmedLink = linkUrl.trimmingCharacters(in: .whitespaces)
        if !trimmedLink.isEmpty && !Self.isPlausibleURL(trimmedLink) {
            errorMessage = "That link doesn't look valid."
            return
        }
        isSubmitting = true
        Task {
            do {
                try await CommunityPostService.shared.submitPost(
                    userId: appState.currentUser!.id.uuidString,
                    imageData: imageData,
                    caption: caption.trimmingCharacters(in: .whitespaces),
                    latitude: latitude,
                    longitude: longitude,
                    placeName: placeName.trimmingCharacters(in: .whitespaces),
                    linkUrl: trimmedLink.isEmpty ? nil : trimmedLink
                )
                PostHogService.shared.capture("community_post_submitted")
                dismiss()
            } catch {
                errorMessage = "Failed to post. \(error.userMessage)"
                isSubmitting = false
            }
        }
    }
}

// MARK: - Full Screen Image Viewer
struct FullScreenImageViewer: View {
    let image: Image
    let onDismiss: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            image
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(20)
            }
        }
    }
}

// MARK: - Capture Notification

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
