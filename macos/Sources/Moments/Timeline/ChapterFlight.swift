import MomentsCore
import SwiftUI

/// Opening a chapter from its card (motion design 5.4): the print in front
/// grows into the cover at the top of the chapter's page and its white
/// border goes; the two prints under it step aside, turn a little more and
/// fade. Closing goes back the same way: the cover shrinks onto the card and
/// the two prints come back under it.
///
/// The prints and the cover are copies drawn over the page (as the photo
/// viewer's flight does), so neither page has to stay on screen for them.
/// Both ends are hidden in one update and the page changes in the next, so
/// the page leaving never shows a second copy under the moving one.
@MainActor
@Observable
final class ChapterFlight {
    /// How far each print underneath steps aside, and how much more it turns.
    static let stepAside = CGFloat(MotionTiming.chapterPrintsAside)
    static let extraTurn: Double = MotionTiming.chapterPrintsTurn
    /// Closing, the prints underneath come back this much later.
    static let backReturnDelay: Double = MotionTiming.chapterPrintsReturnDelay
    /// Longest wait for the other end to be laid out before giving up.
    static let patience: Duration = .milliseconds(400)

    enum Direction { case open, close }

    struct Back: Equatable {
        let item: MediaItem
        /// Window coordinates, before turning.
        let rect: CGRect
        let rotation: Double
        /// -1 steps left, +1 right.
        let side: CGFloat
    }

    struct Shot: Identifiable, Equatable {
        let id = UUID()
        let tripID: String
        let direction: Direction
        let item: MediaItem
        /// Window coordinates.
        let from: CGRect
        let fromRotation: Double
        let fromBorder: CGFloat
        /// Where it goes: the cover opening; the card's print closing. Known
        /// once that end has been laid out.
        var to: CGRect?
        var toRotation: Double = 0
        var toBorder: CGFloat = 0
        var backs: [Back] = []
    }

    /// Where the prints of a card are, as last laid out.
    struct Prints {
        let frame: CGRect
        let covers: [MediaItem]
        let lifted: Bool
        let scale: CGFloat
        let at: Date
    }

    var shot: Shot?
    /// The card whose prints are drawn by the flight just now.
    var hiddenPrints: String?
    /// The chapter whose cover is drawn by the flight just now.
    var hiddenCover: String?

    /// Laid-out places, written as views move; nothing redraws for them.
    @ObservationIgnored private var prints: [String: Prints] = [:]
    @ObservationIgnored private var covers: [String: (frame: CGRect, item: MediaItem)] = [:]
    /// The page area, in window coordinates.
    @ObservationIgnored var bounds: CGRect = .zero
    /// Set while a chapter is opening from its card, read once by its cover
    /// to hold its title back.
    @ObservationIgnored private(set) var enteringTripID: String?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    #if DEBUG
    /// UI tests (`-MomentsUITestForceMotion`) play the flight even on a
    /// runner with Reduce Motion on, and read what happened from `trace`.
    static let forcesMotion = ProcessInfo.processInfo.arguments.contains("-MomentsUITestForceMotion")
    private(set) static var trace: [String] = []
    static func note(_ step: String) {
        if forcesMotion { trace.append(step) }
    }
    #else
    static let forcesMotion = false
    static func note(_ step: String) {}
    #endif

    // MARK: Where things are

    func record(prints frame: CGRect, of tripID: String, covers: [MediaItem], lifted: Bool, scale: CGFloat) {
        prints[tripID] = Prints(frame: frame, covers: covers, lifted: lifted, scale: scale, at: .now)
    }

    /// A new cover picked on the card reorders its prints in place.
    func updateCovers(_ covers: [MediaItem], of tripID: String) {
        guard let card = prints[tripID] else { return }
        prints[tripID] = Prints(frame: card.frame, covers: covers, lifted: card.lifted, scale: card.scale, at: .now)
    }

    /// The card scrolled out of the shelf's lazy list.
    func forgetPrints(of tripID: String) {
        prints[tripID] = nil
    }

    /// Hovering fans the prints out without moving their frame.
    func updateLifted(_ lifted: Bool, of tripID: String) {
        guard let card = prints[tripID] else { return }
        prints[tripID] = Prints(frame: card.frame, covers: card.covers, lifted: lifted, scale: card.scale, at: .now)
    }

    func record(cover frame: CGRect, of tripID: String, item: MediaItem) {
        covers[tripID] = (frame, item)
        // The cover the open flight is waiting for has been laid out.
        if var shot, shot.direction == .open, shot.tripID == tripID, shot.to == nil {
            shot.to = frame
            self.shot = shot
        }
    }

    func isEntering(_ tripID: String) -> Bool { enteringTripID == tripID }

    // MARK: Opening and closing

    /// Starts opening the chapter from its card. Returns false when there is
    /// nothing to fly (Reduce Motion, no prints laid out, a flight already
    /// going); the caller then opens it as before. Otherwise the caller
    /// opens it in the next run loop turn, after the card's prints are hidden.
    func beginOpen(_ tripID: String, reduceMotion: Bool) -> Bool {
        guard !reduceMotion, shot == nil, let card = prints[tripID],
              card.frame.width >= 1, card.frame.height >= 1,
              // A card out of sight (opened from a map stamp) has nothing to grow from.
              bounds.isEmpty || bounds.intersects(card.frame),
              let front = Self.placements(count: card.covers.count, lifted: card.lifted, scale: card.scale).last,
              front.index < card.covers.count
        else { return false }
        let places = Self.placements(count: card.covers.count, lifted: card.lifted, scale: card.scale)
        let origin = card.frame.origin
        let backs: [Back] = Self.backs(places, covers: card.covers, origin: origin)
        shot = Shot(
            tripID: tripID,
            direction: .open,
            item: card.covers[front.index],
            from: front.rect.offsetBy(dx: origin.x, dy: origin.y),
            fromRotation: front.rotation,
            fromBorder: TripPrints.border,
            backs: backs
        )
        hiddenPrints = tripID
        hiddenCover = tripID
        enteringTripID = tripID
        Self.note("open:start")
        expireLater()
        return true
    }

    /// Starts closing the open chapter onto its card. Returns false when
    /// there is nothing to fly (Reduce Motion, the cover scrolled away);
    /// the caller then closes it as before. Otherwise the caller closes it
    /// in the next run loop turn, after the cover is hidden.
    func beginClose(_ tripID: String, reduceMotion: Bool) -> Bool {
        guard !reduceMotion, shot == nil, let cover = covers[tripID],
              cover.frame.width >= 1,
              bounds.isEmpty || cover.frame.maxY > bounds.minY + 40
        else { return false }
        shot = Shot(
            tripID: tripID,
            direction: .close,
            item: cover.item,
            from: cover.frame,
            fromRotation: 0,
            fromBorder: 0
        )
        hiddenPrints = tripID
        hiddenCover = tripID
        enteringTripID = nil
        Self.note("close:start")
        expireLater()
        return true
    }

    /// The card's prints, once the returning shelf has laid them out and
    /// they have stopped moving (the shelf scrolls back to the card).
    func settledPrints(of tripID: String, since start: Date) -> Prints? {
        guard let card = prints[tripID], card.at > start else { return nil }
        return card
    }

    /// Fills in where the closing flight lands.
    @discardableResult
    func land(_ card: Prints, for shotID: UUID) -> Bool {
        guard var shot, shot.id == shotID, shot.direction == .close,
              let front = Self.placements(count: card.covers.count, lifted: card.lifted, scale: card.scale).last,
              front.index < card.covers.count
        else { return false }
        let origin = card.frame.origin
        let places = Self.placements(count: card.covers.count, lifted: card.lifted, scale: card.scale)
        shot.to = front.rect.offsetBy(dx: origin.x, dy: origin.y)
        shot.toRotation = front.rotation
        shot.toBorder = TripPrints.border
        shot.backs = Self.backs(places, covers: card.covers, origin: origin)
        self.shot = shot
        return true
    }

    /// The flight is over: both ends show again.
    func finished(_ shotID: UUID, how: String) {
        guard shot?.id == shotID else { return }
        Self.note("\(shot?.direction == .open ? "open" : "close"):\(how)")
        clear()
    }

    /// Somewhere else was chosen: nothing stays hidden.
    func cancel() {
        guard shot != nil || hiddenPrints != nil || hiddenCover != nil else { return }
        clear()
    }

    private func clear() {
        expiry?.cancel()
        expiry = nil
        shot = nil
        hiddenPrints = nil
        hiddenCover = nil
        enteringTripID = nil
    }

    /// A flight whose layer went away (the page changed under it) must not
    /// keep a card or cover hidden.
    private func expireLater() {
        expiry?.cancel()
        let id = shot?.id
        expiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, !Task.isCancelled, let id else { return }
            self.finished(id, how: "expired")
        }
    }

    static func placements(count: Int, lifted: Bool, scale: CGFloat) -> [TripPrints.Placement] {
        TripPrints.placements(count: count, lifted: lifted, scale: scale)
    }

    /// The prints under the front one, in window coordinates: the first
    /// steps left, the second right.
    private static func backs(_ places: [TripPrints.Placement], covers: [MediaItem], origin: CGPoint) -> [Back] {
        var backs: [Back] = []
        for place in places.dropLast() where place.index < covers.count {
            backs.append(Back(
                item: covers[place.index],
                rect: place.rect.offsetBy(dx: origin.x, dy: origin.y),
                rotation: place.rotation,
                side: backs.isEmpty ? -1 : 1
            ))
        }
        return backs
    }
}

/// Over the chapters page: the prints and cover in flight.
struct ChapterFlightLayer: View {
    @Environment(ChapterFlight.self) private var flight: ChapterFlight?
    @State private var frame: CGRect = .zero

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let shot = flight?.shot {
                ChapterFlightShot(shot: shot, origin: frame.origin)
                    .id(shot.id)
            }
            #if DEBUG
            if ChapterFlight.forcesMotion {
                ChapterFlightTraceProbe()
            }
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { frame in
            self.frame = frame
            flight?.bounds = frame
        }
        .allowsHitTesting(false)
        .accessibilityHidden(!ChapterFlight.forcesMotion)
    }
}

#if DEBUG
/// UI tests only: what the chapter flights did, e.g. "open:start;open:landed".
private struct ChapterFlightTraceProbe: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(ChapterFlight.trace.joined(separator: ";"))
                .accessibilityIdentifier("debug.chapterFlight")
        }
    }
}
#endif

private struct ChapterFlightShot: View {
    let shot: ChapterFlight.Shot
    /// Where the layer is in the window.
    let origin: CGPoint
    @Environment(ChapterFlight.self) private var flight: ChapterFlight?
    @State private var rect: CGRect
    @State private var rotation: Double
    @State private var border: CGFloat
    @State private var opacity: Double = 1
    /// The prints underneath: 0 where they lie on the card, 1 stepped aside.
    @State private var aside: CGFloat
    @State private var backOpacity: Double
    @State private var started = Date.now

    init(shot: ChapterFlight.Shot, origin: CGPoint) {
        self.shot = shot
        self.origin = origin
        _rect = State(initialValue: shot.from)
        _rotation = State(initialValue: shot.fromRotation)
        _border = State(initialValue: shot.fromBorder)
        _aside = State(initialValue: shot.direction == .open ? 0 : 1)
        _backOpacity = State(initialValue: shot.direction == .open ? 1 : 0)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(shot.backs.indices, id: \.self) { (index: Int) in
                let back: ChapterFlight.Back = shot.backs[index]
                TripPrints.printed(back.item)
                    .frame(width: back.rect.width, height: back.rect.height)
                    .rotationEffect(.degrees(back.rotation + Double(back.side) * ChapterFlight.extraTurn * Double(aside)))
                    .offset(x: back.rect.minX - origin.x + back.side * ChapterFlight.stepAside * aside,
                            y: back.rect.minY - origin.y)
                    .opacity(backOpacity)
            }
            ChapterFlightPhoto(item: shot.item, border: border)
                .frame(width: rect.width, height: rect.height)
                .rotationEffect(.degrees(rotation))
                .offset(x: rect.minX - origin.x, y: rect.minY - origin.y)
                .opacity(opacity)
        }
        .onAppear {
            started = .now
            if shot.direction == .open {
                withAnimation(Motion.open) { aside = 1 }
                withAnimation(Motion.quick) { backOpacity = 0 }
                if let to = shot.to { fly(to) }
            }
        }
        .onChange(of: shot.to) { (_: CGRect?, to: CGRect?) in
            if let to { fly(to) }
        }
        .task {
            switch shot.direction {
            case .open:
                // The cover reports where it is as soon as it is laid out.
                try? await Task.sleep(for: ChapterFlight.patience)
                guard !Task.isCancelled, let current = flight?.shot, current.id == shot.id, current.to == nil else { return }
                giveUp()
            case .close:
                await waitForCard()
            }
        }
    }

    private func fly(_ to: CGRect) {
        let isOpening = shot.direction == .open
        ChapterFlight.note("\(isOpening ? "open" : "close"):flew \(Self.describe(shot.from))>\(Self.describe(to))")
        withAnimation(isOpening ? Motion.open : Motion.close) {
            rect = to
            rotation = shot.toRotation
            border = shot.toBorder
        } completion: {
            if isOpening || shot.backs.isEmpty {
                flight?.finished(shot.id, how: "landed")
            }
        }
        if !isOpening, !shot.backs.isEmpty {
            withAnimation(Motion.quick.delay(ChapterFlight.backReturnDelay)) {
                backOpacity = 1
            }
            withAnimation(Motion.move.delay(ChapterFlight.backReturnDelay)) {
                aside = 0
            } completion: {
                flight?.finished(shot.id, how: "landed")
            }
        }
    }

    /// Closing: the shelf comes back and scrolls to the card; once its
    /// prints have held still for two frames, the cover flies onto them.
    private func waitForCard() async {
        var last: CGRect?
        let deadline = Date.now.addingTimeInterval(0.5)
        while Date.now < deadline {
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            if let card = flight?.settledPrints(of: shot.tripID, since: started) {
                if let last, Self.isClose(card.frame, last) {
                    if flight?.land(card, for: shot.id) != true { giveUp() }
                    return
                }
                last = card.frame
            }
        }
        giveUp()
    }

    /// The other end never showed (the card is out of sight): fade away.
    private func giveUp() {
        withAnimation(Motion.fadeOut) {
            opacity = 0
            backOpacity = 0
        } completion: {
            flight?.finished(shot.id, how: "faded")
        }
    }

    /// Still to within half a point.
    private static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    /// "x,y,w,h", whole points.
    private static func describe(_ rect: CGRect) -> String {
        [rect.minX, rect.minY, rect.width, rect.height].map { String(Int($0.rounded())) }.joined(separator: ",")
    }
}

/// The flying photo: a print with its white border while on the card, the
/// cover without it.
private struct ChapterFlightPhoto: View {
    let item: MediaItem
    let border: CGFloat

    var body: some View {
        ThumbnailView(item: item, width: TripPrints.thumbnailSize.width, height: TripPrints.thumbnailSize.height)
            .clipShape(Rectangle())
            .padding(border)
            .background(TripPrints.paper.opacity(Double(border / TripPrints.border)))
            .shadow(color: Paper.shadow.opacity(0.12 * Double(border / TripPrints.border)), radius: 6, y: 3)
    }
}

/// When the cover's name and dates come in, after the page starts opening.
enum ChapterCoverTiming {
    static let titleDelay: Double = MotionTiming.chapterTitleDelay
    static let titleRise = CGFloat(MotionTiming.chapterTitleRise)
    /// The page under the cover starts rising this much later.
    static let bodyDelay: Double = MotionTiming.chapterBodyDelay
}

/// The chapter's cover at the top of its page: its first photo, with the
/// chapter's name and dates on it.
struct ChapterCover<DateLine: View>: View {
    let tripID: String
    let item: MediaItem
    let name: String
    @ViewBuilder let dateLine: () -> DateLine
    @Environment(ChapterFlight.self) private var flight: ChapterFlight?
    @State private var titleShown: Bool
    @State private var sharp: NSImage?

    static var maximumHeight: CGFloat { 280 }
    static var minimumHeight: CGFloat { 160 }
    /// The sharp image fades in no earlier than this after the page opens.
    static var sharpNotBefore: Double { MotionTiming.chapterSharpNotBefore }

    init(tripID: String, item: MediaItem, name: String, entering: Bool, @ViewBuilder dateLine: @escaping () -> DateLine) {
        self.tripID = tripID
        self.item = item
        self.name = name
        self.dateLine = dateLine
        _titleShown = State(initialValue: !entering)
    }

    var body: some View {
        let hidden: Bool = flight?.hiddenCover == tripID
        ZStack(alignment: .bottomLeading) {
            ZStack {
                ThumbnailView(item: item, width: TripPrints.thumbnailSize.width, height: TripPrints.thumbnailSize.height)
                if let sharp {
                    Image(nsImage: sharp)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
            }
            .opacity(hidden ? 0 : 1)

            VStack(alignment: .leading, spacing: 6) {
                Text(name)
                    .font(PaperMetrics.screenTitleFont)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .shadow(color: Paper.shadow.opacity(0.45), radius: 3, y: 1)
                dateLine()
            }
            .padding(.horizontal, PaperMetrics.screenInset)
            .padding(.bottom, 20)
            .opacity(titleShown ? 1 : 0)
            .offset(y: titleShown ? 0 : ChapterCoverTiming.titleRise)
        }
        .frame(maxWidth: .infinity)
        // About a third of the page's height, as the design shows it.
        .containerRelativeFrame(.vertical) { (height: CGFloat, _: Axis) -> CGFloat in
            min(Self.maximumHeight, max(Self.minimumHeight, height * 0.34))
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { frame in
            flight?.record(cover: frame, of: tripID, item: item)
        }
        .onAppear {
            guard !titleShown else { return }
            withAnimation(Motion.move.delay(ChapterCoverTiming.titleDelay)) { titleShown = true }
        }
        .task(id: item.id) {
            let width = Int(Self.sharpSize.width), height = Int(Self.sharpSize.height)
            if let cached = ThumbnailCache.shared.cachedImage(for: item.id, width: width, height: height) {
                sharp = cached
                return
            }
            let start = Date.now
            let loaded = await ThumbnailCache.shared.image(for: item, width: width, height: height)
            guard !Task.isCancelled, let loaded else { return }
            let wait = Self.sharpNotBefore - Date.now.timeIntervalSince(start)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            withAnimation(Motion.fadeIn) { sharp = loaded }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trips.chapterCover")
    }

    /// Wide enough for a full-width cover on a large window.
    static var sharpSize: CGSize { CGSize(width: 1600, height: 600) }
}

/// Opening from the card, the cover stays where the photo lands and only
/// the page under it rises into place, just after it (motion design 5.4).
struct ChapterBodyRise: ViewModifier {
    @State private var risen: Bool

    init(entering: Bool) {
        _risen = State(initialValue: !entering)
    }

    func body(content: Content) -> some View {
        content
            .offset(y: risen ? 0 : ChapterMotion.rise)
            .opacity(risen ? 1 : 0)
            .onAppear {
                guard !risen else { return }
                withAnimation(Motion.move.delay(ChapterCoverTiming.bodyDelay)) { risen = true }
            }
    }
}
