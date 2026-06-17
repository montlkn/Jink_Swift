import SwiftUI

/// Slide-up toast shown at scan-time when one or more stamps are awarded.
struct StampUnlockToast: View {
    let slugs: [String]
    let onTap: () -> Void
    let onDismiss: () -> Void

    // Show the first slug; indicate overflow with "+N more"
    private var primarySlug: String { slugs.first ?? "" }
    private var overflowCount: Int { max(0, slugs.count - 1) }

    private var rarityColor: Color {
        // Best-effort rarity from slug patterns — toast uses stamp series color, not exact rarity
        if primarySlug.contains("stamp_woolworth") || primarySlug.contains("stamp_chrysler") ||
           primarySlug.contains("stamp_flatiron") || primarySlug.contains("stamp_grand_central") ||
           primarySlug.contains("stamp_empire") || primarySlug.contains("stamp_brooklyn") {
            return Color(red: 0.42, green: 0.29, blue: 0.54) // epic purple
        }
        if primarySlug.contains("daily_find") || primarySlug.contains("five_") ||
           primarySlug.contains("architect") || primarySlug.contains("devotee") {
            return Color(red: 0.29, green: 0.42, blue: 0.54) // rare blue
        }
        return Color(red: 0.54, green: 0.25, blue: 0.28) // common red
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                // Icon
                Image(systemName: StampsViewModel.iconName(for: primarySlug))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(rarityColor)
                    .frame(width: 36, height: 36)
                    .background(rarityColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 2) {
                    Text("STAMP EARNED")
                        .font(.appMonospacedCaption(size: 9, weight: .black))
                        .foregroundStyle(rarityColor.opacity(0.8))
                        .tracking(1.2)

                    Text(StampsViewModel.toastTitle(for: primarySlug))
                        .font(.appHeadlineSM)
                        .foregroundStyle(Color(red: 0.18, green: 0.15, blue: 0.12))
                        .lineLimit(1)

                    if overflowCount > 0 {
                        Text("+\(overflowCount) more")
                            .font(.appMonospacedCaption(size: 9, weight: .semibold))
                            .foregroundStyle(Color(red: 0.45, green: 0.38, blue: 0.30).opacity(0.7))
                    }
                }

                Spacer()

                // Dismiss chevron
                Image(systemName: "chevron.right")
                    .font(.appLabelSM)
                    .foregroundStyle(Color(red: 0.45, green: 0.38, blue: 0.30).opacity(0.5))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(red: 0.94, green: 0.92, blue: 0.88))
                    .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(rarityColor.opacity(0.25), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            withAnimation(.easeInOut(duration: 0.3)) { onDismiss() }
        }
    }
}
