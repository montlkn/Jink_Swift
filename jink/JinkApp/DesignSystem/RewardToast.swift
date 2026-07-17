import SwiftUI

/// Slide-up toast shown post-scan summarizing what the scan actually earned:
/// XP, stamps, or both. Generalizes the old stamp-only StampUnlockToast.
struct RewardToast: View {
    let xpAwarded: Int
    let stampSlugs: [String]
    let onTap: () -> Void
    let onDismiss: () -> Void

    private var primarySlug: String { stampSlugs.first ?? "" }
    private var overflowCount: Int { max(0, stampSlugs.count - 1) }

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

    private var accentColor: Color {
        stampSlugs.isEmpty ? AppColors.accent : rarityColor
    }

    private var eyebrowText: String {
        if xpAwarded > 0 && !stampSlugs.isEmpty { return "XP + STAMP EARNED" }
        if !stampSlugs.isEmpty { return "STAMP EARNED" }
        return "LOGGED"
    }

    private var titleText: String {
        if !stampSlugs.isEmpty { return StampsViewModel.toastTitle(for: primarySlug) }
        return "+\(xpAwarded) XP"
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: stampSlugs.isEmpty ? "bolt.fill" : StampsViewModel.iconName(for: primarySlug))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 36, height: 36)
                    .background(accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 2) {
                    Text(eyebrowText)
                        .font(.appMonospacedCaption(size: 9, weight: .black))
                        .foregroundStyle(accentColor.opacity(0.8))
                        .tracking(1.2)

                    Text(titleText)
                        .font(.appHeadlineSM)
                        .foregroundStyle(Color(red: 0.18, green: 0.15, blue: 0.12))
                        .lineLimit(1)

                    if !stampSlugs.isEmpty && xpAwarded > 0 {
                        Text("+\(xpAwarded) XP\(overflowCount > 0 ? " · +\(overflowCount) more stamps" : "")")
                            .font(.appMonospacedCaption(size: 9, weight: .semibold))
                            .foregroundStyle(Color(red: 0.45, green: 0.38, blue: 0.30).opacity(0.7))
                    } else if overflowCount > 0 {
                        Text("+\(overflowCount) more")
                            .font(.appMonospacedCaption(size: 9, weight: .semibold))
                            .foregroundStyle(Color(red: 0.45, green: 0.38, blue: 0.30).opacity(0.7))
                    }
                }

                Spacer()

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
                    .stroke(accentColor.opacity(0.25), lineWidth: 0.8)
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
