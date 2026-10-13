import SwiftUI
import CoreLocation

// MARK: - RouteStopPin
// Numbered map pin for a discovery-route stop, tinted by source. Buildings
// take their archetype color; lore and wiki get fixed inks so the three
// sources read apart at a glance.

struct RouteStopPin: View {
    let stop: RouteStop
    let index: Int
    let isHighlighted: Bool

    private var tint: Color {
        switch stop.source {
        case .building: return archetypeColor(for: stop.primaryAesthetic)
        case .lore: return Color(hex: "#7A5CFA")
        case .wiki: return Color(hex: "#5C7A8A")
        // A venue takes the tint of the building it sits in — on the map it is
        // that building, just with the lights on.
        case .venue: return archetypeColor(for: stop.primaryAesthetic)
        }
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(tint)
                .frame(width: isHighlighted ? 30 : 22, height: isHighlighted ? 30 : 22)
                .overlay(Rectangle().stroke(.white, lineWidth: isHighlighted ? 2.5 : 1.5))
                .shadow(color: tint.opacity(0.55), radius: isHighlighted ? 7 : 4)
            Text("\(index + 1)")
                .font(.appMonospacedCaption(size: isHighlighted ? 13 : 10, weight: .bold))
                .foregroundStyle(.white)
        }
        .animation(.spring(duration: 0.25), value: isHighlighted)
    }
}

// MARK: - RoutePreviewCard
// Bottom step-through card for the map's route-preview takeover mode. Pages
// through the route's stops (name, source badge, image, writeup) with a
// persistent Start-walk CTA that gets emphasized on the final stop.

struct RoutePreviewCard: View {
    let route: DiscoveryRoute
    @Binding var currentIndex: Int
    /// Live user location — anchors the first stop's "from you" distance.
    var userCoordinate: CLLocationCoordinate2D? = nil
    let onStartWalk: () -> Void
    let onExit: () -> Void

    private var stop: RouteStop { route.stops[currentIndex] }
    private var isLastStop: Bool { currentIndex == route.stops.count - 1 }

    /// "180 M FROM YOU" for the first stop, "120 M FROM STOP n" after.
    private var legLabel: String? {
        let from: CLLocationCoordinate2D? = currentIndex == 0
            ? userCoordinate
            : route.stops[currentIndex - 1].coordinate
        guard let from else { return nil }
        let meters = from.distance(to: stop.coordinate)
        let dist = meters < 950
            ? "\(max(10, Int((meters / 10).rounded() * 10))) M"
            : String(format: "%.1f KM", meters / 1000)
        return currentIndex == 0 ? "\(dist) FROM YOU" : "\(dist) FROM STOP \(currentIndex)"
    }

    private var badgeTint: Color {
        switch stop.source {
        case .building: return archetypeColor(for: stop.primaryAesthetic)
        case .lore: return Color(hex: "#7A5CFA")
        case .wiki: return Color(hex: "#5C7A8A")
        // A venue takes the tint of the building it sits in — on the map it is
        // that building, just with the lights on.
        case .venue: return archetypeColor(for: stop.primaryAesthetic)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Same kind row as every sheet: what this is, where you are in it.
            HStack(alignment: .center, spacing: 8) {
                DossierKindRow(
                    label: "Kit's route",
                    color: AppColors.accent,
                    trailing: "\(currentIndex + 1)/\(route.stops.count) · \(route.tourDistanceLabel) · \(route.tourMinutes) MIN"
                )
                Button(action: onExit) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(AppColors.ink.secondary)
                        .frame(width: 30, height: 30)
                        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.6), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close route")
            }

            Rectangle().fill(AppColors.ink.hairline).frame(height: 1)

            HStack(alignment: .top, spacing: 12) {
                stopImage
                    .frame(width: 80, height: 80)
                    .clipShape(Rectangle())
                    .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Rectangle().fill(badgeTint).frame(width: 8, height: 8)
                        Text(([stop.source.badgeLabel] + [legLabel].compactMap { $0 }).joined(separator: " · "))
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(badgeTint)
                            .lineLimit(1)
                    }
                    Text(stop.title)
                        .font(.appTitle3)
                        .foregroundStyle(AppColors.ink.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let writeup = stop.writeup, !writeup.isEmpty {
                Text(writeup)
                    .font(.appCallout)
                    .foregroundStyle(AppColors.ink.secondary)
                    .lineSpacing(2)
                    .lineLimit(4)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                stepButton(icon: "chevron.left", disabled: currentIndex == 0) {
                    currentIndex -= 1
                }
                stepButton(icon: "chevron.right", disabled: isLastStop) {
                    currentIndex += 1
                }
                // The app's primary action: a solid ink bar.
                Button(action: onStartWalk) {
                    HStack(spacing: 6) {
                        Image(systemName: "figure.walk")
                            .font(.system(size: 13, weight: .bold))
                        Text("Walk it")
                            .font(.appSubheadlineSemi)
                    }
                    .foregroundStyle(AppColors.paper.card)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(AppColors.ink.primary, in: Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(DossierSheet.margin)
        .background(AppColors.paper.card, in: Rectangle())
        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.6), lineWidth: 1))
        .shadow(color: AppColors.ink.primary.opacity(0.12), radius: 14, x: 0, y: 4)
        .animation(.easeInOut(duration: 0.18), value: currentIndex)
    }

    /// Building stops resolve through BuildingImageProvider (the app-wide
    /// image chain) via LookAroundThumb; lore/wiki stops use their own URL.
    @ViewBuilder
    private var stopImage: some View {
        if stop.source == .building, let bin = stop.bin {
            LookAroundThumb(
                bin: bin,
                name: stop.title,
                address: stop.address,
                lat: stop.latitude,
                lng: stop.longitude,
                architect: stop.architect,
                snapshotSize: CGSize(width: 300, height: 300)
            )
            .id(stop.id)
        } else if let imageURL = stop.imageURL {
            // Same cached loader the lore/wiki sheets use — plain AsyncImage
            // was flaky with Wikipedia thumb URLs.
            CachedAsyncImage(url: imageURL, contentMode: .fill)
        } else {
            Color.primary.opacity(0.06)
                .overlay {
                    Image(systemName: stop.source == .lore ? "text.book.closed" : "globe")
                        .font(.system(size: 20, weight: .ultraLight))
                        .foregroundStyle(.tertiary)
                }
        }
    }

    private func stepButton(icon: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : .primary)
                .frame(width: 40, height: 40)
                .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.6), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}
