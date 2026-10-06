import SwiftUI
import CoreLocation

/// Bottom-anchored confirm card shown when the user taps an AR label. This is
/// the verify gate: nothing is logged until CONFIRM, and dismissing it costs
/// nothing. Richer than the in-world pill (address, archetype, thumbnail)
/// without leaving the camera.
struct ARSelectionCard: View {
    let candidate: OverlayCandidate
    let distanceM: Double?
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    private var accent: Color {
        AppColors.archetypeColor(for: candidate.aesthetic ?? "")
    }

    private var distanceText: String? {
        guard let distanceM else { return nil }
        let feet = (distanceM * 3.28084 / 5).rounded() * 5
        return "\(Int(feet)) FT"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Terminal-register header row
            HStack(spacing: 8) {
                Text("// IDENTIFY")
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
                .accessibilityLabel("Not this building")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(candidate.displayName.uppercased())
                        .font(.appHeadlineSM)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let address = candidate.address, address != candidate.displayName {
                        Text(address.uppercased())
                            .font(.appMonospacedCaption(size: 10, weight: .regular))
                            .tracking(0.5)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        if let aesthetic = candidate.aesthetic, !aesthetic.isEmpty {
                            HStack(spacing: 5) {
                                Rectangle().fill(accent).frame(width: 8, height: 8)
                                Text(aesthetic.styleDisplayLabel().uppercased())
                                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                                    .tracking(1)
                                    .foregroundStyle(accent)
                            }
                        }
                        if let distanceText {
                            Text(distanceText)
                                .font(.appMonospacedCaption(size: 10, weight: .semibold))
                                .tracking(1)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
                // Quality-first chain (architect page → Wikipedia → Look Around →
                // aerial), prewarmed on candidate load so this renders instantly
                // instead of cold-fetching a top-down aerial on tap.
                LookAroundThumb(
                    bin: candidate.bin,
                    name: candidate.hasRealName ? candidate.displayName : nil,
                    address: candidate.address,
                    borough: nil,
                    lat: candidate.footprint.centroid.latitude,
                    lng: candidate.footprint.centroid.longitude
                )
                .frame(width: 72, height: 72)
                .clipped()
                .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)

            Text("LOG IT TO COLLECT IT")
                .font(.appMonospacedCaption(size: 9, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(.secondary.opacity(0.8))
                .padding(.horizontal, 16)
                .padding(.top, 10)

            Button(action: onConfirm) {
                Text("CONFIRM & LOG")
                    .font(.appSubheadlineSemi)
                    .tracking(1)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(AppColors.accent, in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 14)
        }
        .background(Color(uiColor: .systemBackground))
        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
        .padding(.horizontal, 16)
    }
}
