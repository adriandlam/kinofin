import KinofinKit
import KinofinModels
import SwiftUI

/// Home's featured title: the backdrop runs under the sidebar and toolbar, the logo or title, the facts, a line of
/// synopsis and the actions sit at its bottom left. Up to five, each 8 s, held while the pointer is on it.
struct HeroView: View {
    let items: [MergedItem]?
    /// The title that shows, and its number. By the number alone another one came to stand under the pointer, with its
    /// Play, as soon as a film joined before it.
    @State private var shown: String?
    @State private var place = 0
    @State private var hovering = false
    @State private var inSight = true
    @State private var dwell = HeroDwell()
    /// Which way a page that was asked for came: 1 from the right (the next), -1 from the left. 0 for one reached by
    /// waiting.
    @State private var travel: CGFloat = 0
    /// A drag turns one page, when it has gone far enough, not when it's let go.
    @State private var turned = false
    @GestureState private var dragging = false
    @Environment(LibraryModel.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.appearsActive) private var appearsActive

    /// The least it's given: otherwise the window's whole height, the shelves starting below it (owner, 2026-12-01).
    static let height: CGFloat = 520

    /// The hero's height in a page `length` tall: what the first shelf, 32 pt above it and 24 under leave, and never
    /// less than `height`. A movie's page uses it too.
    static func height(in length: CGFloat, shelf: CGFloat) -> CGFloat { max(length - shelf - 32 - 24, height) }

    var body: some View {
        let items = items ?? []
        let page = Self.page(of: shown, at: place, in: items.map(\.id))
        let current = items.isEmpty ? nil : items[page]
        // Held under the pointer, while a title plays over the window, and while the window isn't the one in use:
        // nothing turns or ticks behind a sheet, Settings or another app, nor scrolled away or under a title's page, where
        // each page it came to was asked for all the same. Nor, as on the iPhone, under Reduce Motion, or for VoiceOver
        // and Switch Control, which would find another title's Play where they were.
        let held =
            hovering || !inSight || !library.path.isEmpty || library.playing != nil || !appearsActive || reduceMotion
            || voiceOver || switchControl
        ZStack(alignment: .bottomLeading) {
            if let current {
                HeroInfo(item: current)
                    .id(current.id)
                    .transition(Motion.heroInfo(reduceMotion: reduceMotion, travel: travel))
                    .padding(.leading, 40)
                    .padding(.bottom, 36)
            }
            if items.count > 1 {
                PageDots(count: items.count, page: page, dwell: dwell, held: held) { go($0, travel: $0 > page ? 1 : -1) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    // The last dot ends on the margin; each carries 3 pt of target past itself.
                    .padding(.trailing, 37)
                    .padding(.bottom, 42)
            }
        }
        // The words and the dots keep to the hero's bottom; the scrim, which used to fill this stack, is behind now.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        // Mirrored and blurred on under the glass sidebar, as the TV app's backdrops are. The scrim goes with it: left
        // on the hero alone, the copy under the sidebar was brighter than the picture beside it and stopped in a hard
        // edge where the hero fades into the page (owner, 2026-12-02).
        .background {
            ZStack {
                Palette.fill
                // Every backdrop, the others clear: one made when its page came drew the plain fill until its
                // picture arrived, so a turn went to grey and the picture popped in after it.
                ForEach(items) { item in
                    Artwork(ref: item.image(.backdrop, maxWidth: 2560))
                        .opacity(item.id == current?.id ? 1 : 0)
                }
                if current != nil { HeroScrim() }
            }
            .backgroundExtensionEffect()
        }
        .background {
            SweepReader(on: items.count > 1 && library.playing == nil && library.commandBar == nil) { turn in
                go((page + turn + items.count) % items.count, travel: CGFloat(turn))
            }
        }
        .onChange(of: page, initial: true) { place = page }
        .onChange(of: current?.id, initial: true) { shown = current?.id }
        .onHover { hovering = $0 }
        .onScrollVisibilityChange(threshold: 0.01) { inSight = $0 }
        // As a tile asks for its page (`FetchedWhenPointedAt`), and for each title turned to under the pointer.
        .task(id: hovering ? current?.id : nil) {
            if hovering, let current { await library.detail(current).warmPlay(pointedAt: true) }
        }
        // Dragged sideways, or swept with two fingers, the featured title turns to the next or the one before (owner,
        // 2026-12-02).
        .contentShape(.rect)
        // A click anywhere on it opens the title's page, as the TV app's does: a Details button beside Play said the
        // same thing twice (owner, 2026-12-20).
        .onTapGesture { if let current { library.open(current) } }
        .gesture(
            DragGesture(minimumDistance: 24)
                .updating($dragging) { _, dragging, _ in dragging = true }
                .onChanged { drag in
                    guard !turned, let next = Self.page(after: page, of: items.count, dragged: drag.translation) else { return }
                    turned = true
                    go(next, travel: drag.translation.width < 0 ? 1 : -1)
                }
        )
        .onChange(of: dragging) { _, dragging in if !dragging { turned = false } }
        // Asked for, a page comes at the pace of everything else; the slow dissolve is for the one nobody asked for.
        .animation(travel != 0 ? Motion.easeOut(0.3) : Motion.heroAdvance(reduceMotion: reduceMotion), value: current?.id)
        .task(id: Advance(page: page, count: items.count, held: held)) {
            guard items.count > 1 else { return }
            if held {
                dwell.hold(page, at: .now)
                return
            }
            dwell.run(page, at: .now)
            try? await Task.sleep(for: .seconds(dwell.remaining))
            guard !Task.isCancelled else { return }
            go((page + 1) % items.count, travel: 0)
        }
    }

    private func go(_ index: Int, travel: CGFloat) {
        self.travel = travel
        // By its name, which a click on the dot of the title that shows lost: the next film to join took its place.
        (shown, place) = (items?[index].id, index)
    }

    /// Where the title that shows stands by now. One that has left gives its place to the next.
    static func page(of shown: String?, at place: Int, in ids: [String]) -> Int {
        ids.firstIndex { $0 == shown } ?? min(place, max(ids.count - 1, 0))
    }

    /// The page a sideways drag turns to: left for the next, right for the one before, round the ends. nil for a
    /// drag that is short or mostly up and down.
    static func page(after page: Int, of count: Int, dragged: CGSize) -> Int? {
        guard count > 1, abs(dragged.width) >= 40, abs(dragged.width) > abs(dragged.height) else { return nil }
        return (page + (dragged.width < 0 ? 1 : -1) + count) % count
    }

    /// Runs the time left when the page changes or the pointer leaves.
    private struct Advance: Hashable {
        let page: Int
        let count: Int
        let held: Bool
    }
}

/// The shade over a hero's picture, Home's and every page's the same: dark under the words at the bottom and the
/// left, and the last of it the page's own colour, so the hero runs into what is under it without an edge.
struct HeroScrim: View {
    var body: some View {
        ZStack {
            LinearGradient(
                stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.75), location: 1)],
                startPoint: .top, endPoint: .bottom)
            LinearGradient(
                stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.6)],
                startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, Palette.window], startPoint: .init(x: 0.5, y: 0.92), endPoint: .bottom)
        }
    }
}

/// A sweep of two fingers over the hero (a trackpad, a Magic Mouse), read from its scroll events: sideways, it turns
/// one page once it has gone `distance`; up and down it is the page's own scrolling.
struct HeroSweep {
    static let distance: CGFloat = 40
    private var x: CGFloat = 0
    private var y: CGFloat = 0
    private var turned = false

    /// 1 for the next page, -1 for the one before, nil for nothing yet. `began` and `ended` are the sweep's two ends;
    /// what the fingers leave behind once they lift (`momentum`) turns nothing.
    mutating func read(began: Bool, ended: Bool = false, momentum: Bool, dx: CGFloat, dy: CGFloat) -> Int? {
        if began || ended { self = HeroSweep() }
        guard !momentum, !ended, !turned else { return nil }
        x += dx
        y += dy
        // Twice as far across as down: a page scrolled a little askew turns nothing.
        guard abs(x) >= Self.distance, abs(x) > abs(y) * 2 else { return nil }
        turned = true
        // The picture goes the way the fingers do, as a drag's does: to the left brings the next.
        return x < 0 ? 1 : -1
    }
}

/// Reads the window's scroll events while the pointer is over the view it backs. They go on to the page all the same:
/// it scrolls up and down only, and takes nothing from a sideways sweep.
struct SweepReader: NSViewRepresentable {
    let on: Bool
    let turn: (Int) -> Void

    func makeNSView(context: Context) -> Reader { Reader() }

    func updateNSView(_ view: Reader, context: Context) {
        view.on = on
        view.turn = turn
    }

    final class Reader: NSView {
        var on = false
        var turn: (Int) -> Void = { _ in }
        private var sweep = HeroSweep()
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                nonisolated(unsafe) let event = event
                MainActor.assumeIsolated { self?.read(event) }
                return event
            }
        }

        private func read(_ event: NSEvent) {
            // A wheel that clicks has no phases; only a sweep turns pages.
            guard event.window === window, !event.phase.isEmpty || !event.momentumPhase.isEmpty else { return }
            scrolled(
                at: event.locationInWindow, began: event.phase.contains(.began),
                ended: !event.phase.isDisjoint(with: [.ended, .cancelled]), momentum: !event.momentumPhase.isEmpty,
                dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
        }

        /// One scroll event of this window's, `point` in the window.
        func scrolled(at point: NSPoint, began: Bool, ended: Bool = false, momentum: Bool, dx: CGFloat, dy: CGFloat) {
            // `bounds`, not `visibleRect`: a view isn't clipped to its own, and that is the whole window's, so a sweep
            // along a shelf turned the hero too.
            guard on, !isHiddenOrHasHiddenAncestor, bounds.contains(convert(point, from: nil)) else { return }
            if let step = sweep.read(began: began, ended: ended, momentum: momentum, dx: dx, dy: dy) { turn(step) }
        }
    }
}

private struct HeroInfo: View {
    let item: MergedItem
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let base = item.representative
        VStack(alignment: .leading, spacing: 0) {
            // The title opens its page, for the keyboard and VoiceOver as the picture does for the pointer.
            Button { library.open(item) } label: { HeroHeading(name: base.name, content: HeroContent.for(item)) }
                .buttonStyle(.plain)
            // The Tomatometer as the title's page has it (`CriticsRules`), asked for the hero's titles only.
            MetadataRow(item: base, critics: library.criticsScore(item), ends: base.type == .series ? nil : PageRules.endsAt(item))
                .padding(.top, 10)
                .task(id: item.id) { await library.loadCritics(item) }
            if let overview = base.overview {
                Text(overview)
                    .font(.system(size: 13))
                    .lineSpacing(5)
                    .foregroundStyle(Palette.onMediaSecondary)
                    .lineLimit(2)
                    .padding(.top, 10)
            }
            HeroPlayButton(item: item).padding(.top, 22)
        }
        .frame(width: 560, alignment: .leading)
        .foregroundStyle(Palette.onMedia)
    }
}

/// The facts about a title as on iPhone: "Horror, 2021, 10 min" (a show's season count for the length) and the age rating
/// as an outlined tag, then its scores on a line of their own (owner, 2026-12-22).
struct MetadataRow: View {
    let item: BaseItem
    var seasons: Int?
    /// Rotten Tomatoes' Tomatometer: any copy's, else Trakt's or Seerr's (`CriticsRules`).
    var critics: CriticsScore?
    /// On a title's page, signed in to Trakt: its community score and the person's own rating.
    var trakt: TraktFacts?
    /// "Ends at 9:42 PM", for the pointer. A title's page says it under Play.
    var ends: String?

    struct TraktFacts: Equatable {
        var score: TraktScore?
        var mine: Int?
    }

    var body: some View {
        FactLines(
            line: PageMetadata(item: item, seasons: seasons).line, help: ends ?? "", critics: critics,
            star: AudienceStar(score: item.communityRating, help: "Community rating", trakt: trakt?.score), mine: trakt?.mine)
    }
}

/// A title's facts, then its scores, in the library or not (`RequestPage`).
struct FactLines: View {
    let line: MetadataLine
    var help = ""
    let critics: CriticsScore?
    let star: AudienceStar?
    let mine: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(line.text).help(help)
                if let rating = line.rating {
                    Text(rating)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 4)
                        .frame(height: 16)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(lineWidth: 1))
                        .accessibilityLabel("Rated \(rating)")
                }
            }
            // The critics', then the audience's, as the phone orders its badges. Its line is always held: a score that
            // lands later moves nothing.
            Text(" ").hidden().accessibilityHidden(true).overlay(alignment: .leading) {
                HStack(spacing: 12) {
                    if let critics { CriticsFact(score: critics) }
                    if let star { StarScoreFact(star: star) }
                    if let mine { TraktMineFact(rating: mine) }
                }
                .fixedSize()
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Palette.onMediaSecondary)
    }
}

/// A community rating in a title's facts: a star, then the score out of 10 to one decimal. Trakt's score is on hover,
/// or is the star when TMDB has none: one audience score in the row is enough (owner, 2026-12-17: "Ratings look
/// confusing now theres so many"); `AudienceStar` decides which.
struct StarScoreFact: View {
    let star: AudienceStar

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "star.fill").font(.system(size: 10))
            Text(star.text)
        }
        .help(star.hover)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(star.accessibilityLabel)
    }
}

/// The person's own Trakt rating in a title's facts, as the phone's badge has it: a red heart, then its stars, "4/5".
struct TraktMineFact: View {
    let rating: Int

    var help: String { "Your Trakt rating: \(TraktRules.starCount(rating)), \(TraktRating.word(rating))" }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "heart.fill").font(.system(size: 10)).foregroundStyle(Palette.red)
            Text(RatingBadge(mine: rating).value)
        }
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
    }
}

/// Rotten Tomatoes' Tomatometer in a title's facts, as the phone's badge draws it: a red tomato under a green leaf at
/// 60% and above, a green splat below, then the percentage.
struct CriticsFact: View {
    let score: CriticsScore

    var body: some View {
        let badge = RatingBadge(critics: score)
        HStack(spacing: 3) {
            if badge.glyph == .tomato {
                Circle().fill(Color(red: 0.98, green: 0.2, blue: 0.08)).frame(width: 10, height: 10)
                    .overlay(alignment: .top) {
                        Image(systemName: "burst.fill").font(.system(size: 5)).foregroundStyle(Color(red: 0.0, green: 0.6, blue: 0.2)).offset(y: -2)
                    }
            } else {
                Image(systemName: "burst.fill").font(.system(size: 10)).foregroundStyle(Color(red: 0.04, green: 0.73, blue: 0.29))
            }
            Text(badge.value)
        }
        .help("Rotten Tomatoes")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge.accessibilityLabel)
    }
}

/// The hero's pages: 6 pt dots, the current one a 24 pt bar filling white while its title shows; a click goes there.
///
/// The bar moves ten times a second, a third of a point each, not as an animation: one ran the whole window's layout
/// and a new frame 120 times a second for as long as Home was open, and kept the system redrawing the glass over it.
private struct PageDots: View {
    let count: Int
    let page: Int
    let dwell: HeroDwell
    let held: Bool
    let select: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                let on = index == page
                let width: CGFloat = on ? 24 : 6
                Button {
                    select(index)
                } label: {
                    Hover { hovering in
                        Capsule()
                            .fill(.white.opacity(hovering && !on ? 0.7 : 0.4))
                            .overlay(alignment: .leading) {
                                if on {
                                    TimelineView(.animation(minimumInterval: 0.1, paused: held)) { time in
                                        // A page just turned to starts empty, before its clock does.
                                        let fill = dwell.page == page ? dwell.fraction(at: time.date) : 0
                                        // Scaled, not resized: nothing is laid out again.
                                        Rectangle().fill(.white).scaleEffect(x: max(0, fill), anchor: .leading)
                                    }
                                }
                            }
                            .clipShape(.capsule)
                            .frame(width: width, height: 6)
                            // A 12 by 22 pt target around a 6 pt dot, which was easy to miss; the dots stay 6 pt apart.
                            .padding(.vertical, 8)
                            .padding(.horizontal, 3)
                            .contentShape(.rect)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Featured \(index + 1) of \(count)")
            }
        }
        .animation(Motion.easeOut(0.2), value: page)
    }
}

/// The one solid button per view: Play, Resume. 36 pt, near-white with a near-black label.
struct SolidCapsuleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.buttonPrimaryLabel)
                .padding(.horizontal, 20)
                .frame(height: 36)
                .background(Palette.buttonPrimary, in: .capsule)
                .solidShade(Capsule(), hovering: hovering, pressed: configuration.isPressed)
                .contentShape(.capsule)
        }
    }
}

/// Buttons over artwork: glass, white label. Plain glass with our wash: interactive glass brings its own springy
/// highlight under the pointer, which isn't Kinofin's motion (hover is colour only, nothing moves when pressed).
struct GlassCapsuleStyle: ButtonStyle {
    var circle = false

    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.onMedia)
                .padding(.horizontal, circle ? 0 : 20)
                .frame(width: circle ? 36 : nil, height: 36)
                .glassEffect(.regular, in: .capsule)
                .glassWash(Capsule(), hovering: hovering, pressed: configuration.isPressed)
                .contentShape(.capsule)
        }
    }
}

/// The hero's Play: for a movie with more than one copy, the detail page's split button, its chevron picking the copy
/// once the copies are known.
private struct HeroPlayButton: View {
    let item: MergedItem
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let movie = item.representative.type == .movie
        let model = library.detail(item)
        PlayButton(
            copies: movie ? model.copies : [], selected: model.selection,
            title: PageRules.resumes(item, home: library.homeModel.projectedSnapshot) ? "Resume" : "Play", timeLeft: TimeLeft.left(item)
        ) {
            if movie, model.selected != nil {
                await model.play()
            } else {
                await library.play(item)
            }
        }
        .task(id: item.id) { await model.warmPlay() }
    }
}

/// How long the featured title has shown: held, it keeps its place, so the bar never runs backward; a new page starts
/// from nothing.
struct HeroDwell {
    static let length: TimeInterval = 8
    private(set) var page = 0
    private var shown: TimeInterval = 0
    private var since: Date?

    func fraction(at now: Date) -> Double {
        min(1, (shown + (since.map { now.timeIntervalSince($0) } ?? 0)) / Self.length)
    }

    /// What's left to run, counted from the last `run`.
    var remaining: TimeInterval { max(0, Self.length - shown) }

    mutating func run(_ page: Int, at now: Date) {
        hold(page, at: now)
        since = now
    }

    mutating func hold(_ page: Int, at now: Date) {
        if page == self.page {
            shown += since.map { now.timeIntervalSince($0) } ?? 0
        } else {
            self.page = page
            shown = 0
        }
        since = nil
    }
}
