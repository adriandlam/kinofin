import KinofinKit
import SwiftUI

extension EnvironmentValues {
    /// Where artwork comes from; nil draws only the empty fill.
    @Entry var images: ImageLoader?
    /// Servers that are down: a title whose every copy is on one dims to 50%.
    @Entry var downServers: Set<String> = []
    /// Finished downloads by title and by show, "server/id": these never dim.
    @Entry var downloadedIDs: Set<String> = []
}

/// An image from the server over the plain fill. One the memory cache holds draws at once; one that arrives later
/// fades in over 0.15 s.
struct Artwork: View {
    let ref: ImageRef?
    var contentMode: ContentMode = .fill
    /// Where a fitted image sits in its slot: a logo keeps to the bottom left, where the facts under it start.
    var alignment: Alignment = .center
    @Environment(\.images) private var images
    @Environment(\.downServers) private var downServers
    @State private var loaded: (ref: ImageRef, image: CGImage)?
    /// One of a server that is away is asked for again once that is back.
    private struct Asked: Equatable { let ref: ImageRef?; let away: Bool }

    var body: some View {
        // The same picture at another width stands until its own is in, or a grid would go grey as Poster Size changes.
        let shown =
            loaded.flatMap { $0.ref.at(width: ref?.maxWidth ?? 0) == ref ? $0.image : nil }
            ?? ref.flatMap { images?.memory.image(for: $0) }
        // The image fills an overlay of a clear view that takes the slot's size: filled, a 16:9 image in a 520 pt
        // slot is 675 pt tall, and a flexible frame never shrinks a larger child.
        Color.clear
            .overlay(alignment: alignment) {
                if let shown {
                    Image(decorative: shown, scale: 2)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .transition(.opacity)
                }
            }
            .clipped()
        .task(id: Asked(ref: ref, away: ref.map { downServers.contains($0.serverID) } == true)) {
            guard let ref, let images, loaded?.ref != ref else { return }
            // Already here, by another view's asking: taken now, or this one, drawn the plain fill a moment before
            // it landed, would have nothing to draw it again.
            if let held = images.memory.image(for: ref) {
                loaded = (ref, held)
                return
            }
            async let own = images.image(ref)
            // One kept smaller stands until then. It is looked for meanwhile: before, it would hold up every picture.
            if shown == nil, let smaller = await images.smaller(ref), !Task.isCancelled {
                withAnimation(Motion.artwork) { loaded = smaller }
            }
            guard let image = await own, !Task.isCancelled else { return }
            withAnimation(Motion.artwork) { loaded = (ref, image) }
        }
    }
}
