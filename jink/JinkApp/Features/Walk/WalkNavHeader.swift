import SwiftUI

// MARK: - NavHeader

struct WalkNavHeader: View {
    let vm: WalkViewModel
    let onPause: () -> Void
    /// Quit the walk for good (banks accrued XP). Optional so legacy call
    /// sites render unchanged.
    var onQuit: (() -> Void)? = nil
    var xpScale: Double = 1

    var body: some View {
        HStack {
            Button(action: onPause) {
                HStack(spacing: 6) {
                    Image(systemName: "pause.fill")
                        .font(.appCaptionBold)
                    Text("PAUSE")
                        .font(.appCaptionBold)
                        .kerning(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
            }
            .foregroundStyle(.primary)

            if let onQuit {
                Button(action: onQuit) {
                    Image(systemName: "xmark")
                        .font(.appCaptionBold)
                        .padding(9)
                        .background(.regularMaterial, in: Circle())
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
            }

            Spacer()

            HStack(spacing: 8) {
                if XPEconomy.spendingEnabled, vm.walkXP > 0 {
                    Text("+\(vm.walkXP) XP")
                        .font(.appCaptionBold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppColors.accent, in: Capsule())
                        .scaleEffect(xpScale)
                        .transition(.scale.combined(with: .opacity))
                }

                if !vm.buildings.isEmpty {
                    Text("\(vm.currentBuildingIndex + 1) of \(vm.buildings.count)")
                        .font(.appCaptionBold)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.primary.opacity(0.15), lineWidth: 1))
                }
            }
            .animation(.spring(duration: 0.3), value: vm.walkXP)
        }
    }
}
