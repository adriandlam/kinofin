import KinofinKit
import KinofinModels
import SwiftUI

/// Favourite: a glass circle over artwork. Turning it on, the heart grows past its size and settles while a ring
/// spreads from it and thins away (`HeartPop`, the app's one bounce); with Reduce Motion it just appears.
struct HeartButton: View {
    let on: Bool
    let toggle: () -> Void
    @State private var grown = true
    @State private var ring = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: toggle) {
            ZStack {
                Image(systemName: on ? "heart.fill" : "heart")
                    .foregroundStyle(on ? Palette.favorite : Palette.onMedia)
                    .scaleEffect(grown ? 1 : HeartPop.initialScale)
                    .contentTransition(.identity)
            }
        }
        .buttonStyle(GlassCapsuleStyle(circle: true))
        .help(on ? "Remove from Favorites" : "Add to Favorites")
        .accessibilityLabel(on ? "Remove from Favorites" : "Add to Favorites")
        .onChange(of: on) { _, now in
            guard now, !reduceMotion else { return }
            // From small and ringless, without animation; then the grow and the spreading ring together.
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) { (grown, ring) = (false, false) }
            withAnimation(Motion.heartOvershoot) { grown = true }
            withAnimation(Motion.easeOut(HeartPop.duration)) { ring = true }
        }
        .overlay {
            if on, !reduceMotion {
                RingPulse(fire: ring)
            }
        }
    }
}

/// Shuffle beside a show's Play: its episodes in a random order. Off with nothing to play, it fades as Play does.
struct ShuffleButton: View {
    let action: () async -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        PendingButton(action: action) { PendingIcon(systemName: "shuffle", pending: $0).opacity(isEnabled ? 1 : 0.5) }
            .animation(Motion.easeOut(Motion.fade), value: isEnabled)
            .buttonStyle(GlassCapsuleStyle(circle: true))
            .help("Shuffle")
            .accessibilityLabel("Shuffle")
    }
}

/// The spreading ring: 60% at the heart's size, gone at twice it.
private struct RingPulse: View {
    let fire: Bool

    var body: some View {
        Circle()
            .stroke(Palette.favorite, lineWidth: HeartPop.ringLineWidth)
            .frame(width: 20, height: 20)
            .scaleEffect(fire ? HeartPop.ringScale : 1)
            .opacity(fire ? 0 : HeartPop.ringOpacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A page's action row: its Play, the heart, the download glyph for what has a file, then ⋯ with the rest of the
    /// title's menu.
    func actions(_ page: TitlePage) -> some View {
        modifier(PageActions(page: page))
    }
}

private struct PageActions: ViewModifier {
    let page: TitlePage
    @Environment(LibraryModel.self) private var library

    func body(content: Content) -> some View {
        let merged = page.merged
        HStack(spacing: 8) {
            content
            HeartButton(on: merged.isFavorite) { Task { await library.setFavorite(merged, !merged.isFavorite) } }
            if library.downloadOffer(merged) != nil {
                DownloadButton(item: merged, copies: page.copies, download: library.download(of: merged))
            } else if merged.representative.type == .series, merged.copies.contains(where: { !library.downloads.forbiddenServers.contains($0.serverID) }) {
                EpisodesDownloadButton(show: merged, season: page.season)
            }
            MoreButton(page: page)
        }
    }
}
