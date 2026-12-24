import Foundation

enum Zone: Equatable {
    case button(Media), brightness, volume, center

    static func at(_ x: CGFloat, _ y: CGFloat) -> Zone {
        if y < Layout.topRowEnd { return .button(x < 1/3 ? .previous : x < 2/3 ? .playPause : .next) }
        if x < Layout.sideWidth { return .brightness }
        if x > 1 - Layout.sideWidth { return .volume }
        return .center
    }
}

/// Proportions of the surface, shared by the drawing and the touch zones.
enum Layout {
    static let aspect: CGFloat = 306 / 192
    static let topRowEnd: CGFloat = 0.222
    static let sideWidth: CGFloat = 0.11
    static let sliderTop: CGFloat = 0.229, sliderBottom: CGFloat = 0.974
}

/// Turns touches into button presses, slider moves, circles and swipes.
final class Surface: ObservableObject {
    @Published private(set) var finger: CGPoint?
    @Published private(set) var zone: Zone?
    @Published private(set) var sliding = false
    @Published private(set) var circle: Double = 0        // -1...1, sign is the direction
    @Published private(set) var circleDone = false
    @Published var brightness: Double?
    @Published var volume: Double?
    @Published var muted = false

    var onButton: (Media) -> Void = { _ in }
    var onBrightness: (Double) -> Void = { _ in }
    var onVolume: (Double) -> Void = { _ in }
    var onCircle: () -> Void = {}
    /// Two or three fingers swiped from the top of the trackpad to the bottom.
    var onSwipe: (Int) -> Void = { _ in }
    /// Several fingers are, or are no longer, on their way to a swipe.
    var onSwiping: (Bool) -> Void = { _ in }
    /// The finger now belongs to the surface (or was let go).
    var onCapture: (Zone?) -> Void = { _ in }

    private var active = false
    private var ignored: Set<Int32> = []
    private var touchID: Int32?
    private var start = CGPoint.zero, startTime = 0.0
    private var lastPoint = CGPoint.zero, lastHeading: Double?
    private var turned = 0.0, travelled = 0.0

    private struct Swipe {
        var starts: [Int32: CGPoint] = [:]
        var began: Double
        var fingers = 0
        var live = true         // false once it has fired or turned out to be something else
    }
    private var swipe: Swipe?

    /// Fingers already on the trackpad keep moving the pointer; only new ones control the surface.
    func activate(existing: [Touch]) {
        active = true
        ignored = Set(existing.map(\.id))
        circle = 0; circleDone = false
    }

    func deactivate() {
        active = false
        stopSwipe(); swipe = nil
        release()
    }

    func process(_ touches: [Touch], at time: Double) {
        guard active else { return }
        ignored.formIntersection(touches.map(\.id))
        let fresh = touches.filter { !ignored.contains($0.id) }

        if fresh.count > 1 || swipe != nil { return track(fresh, time) }
        if let id = touchID {
            if let t = fresh.first, t.id == id { move(t, time) } else { lift() }
        } else if let t = fresh.first { begin(t, time) }
    }

    /// Fires on two or three fingers going from the top well down the trackpad in one go. Anything else
    /// (a scroll, a pinch, a sideways swipe) is left to macOS until every finger is lifted.
    private func track(_ touches: [Touch], _ time: Double) {
        if touches.isEmpty { stopSwipe(); swipe = nil; return }
        if swipe == nil {
            if !circleDone { circle = 0 }
            release()
            swipe = Swipe(began: time)
            onSwiping(true)
        }
        for t in touches where swipe!.starts[t.id] == nil { swipe!.starts[t.id] = CGPoint(x: t.x, y: t.y) }
        swipe!.fingers = max(swipe!.fingers, touches.count)
        guard let s = swipe, s.live else { return }

        let n = CGFloat(touches.count)
        let top = touches.reduce(0) { $0 + s.starts[$1.id]!.y } / n
        let down = touches.map { $0.y - s.starts[$0.id]!.y }
        let sideways = touches.map { abs($0.x - s.starts[$0.id]!.x) }.max()!
        if s.fingers > 3 || top > 0.4 || sideways > 0.3 || down.min()! < -0.06 || time - s.began > 1.2 { return stopSwipe() }
        if down.reduce(0, +) / n >= 0.4, down.min()! > 0.25 {
            stopSwipe()
            onSwipe(s.fingers)
        }
    }

    private func stopSwipe() {
        guard swipe?.live == true else { return }
        swipe!.live = false
        onSwiping(false)
    }

    private func begin(_ t: Touch, _ time: Double) {
        touchID = t.id
        start = CGPoint(x: t.x, y: t.y); startTime = time
        finger = start
        zone = .at(t.x, t.y)
        lastPoint = CGPoint(x: t.x * Layout.aspect, y: t.y)
        lastHeading = nil; turned = 0; travelled = 0
        circle = 0; circleDone = false
        onCapture(zone)
    }

    private func move(_ t: Touch, _ time: Double) {
        finger = CGPoint(x: t.x, y: t.y)
        switch zone {
        case .brightness, .volume:
            // A brush against the edge must not make the level jump.
            if !sliding { sliding = abs(t.y - start.y) > 0.015 || time - startTime > 0.15 }
            guard sliding else { return }
            let v = Double(min(max((Layout.sliderBottom - t.y) / (Layout.sliderBottom - Layout.sliderTop), 0), 1))
            if zone == .volume {
                guard volume != nil else { return }
                volume = v; muted = false; onVolume(v)
            } else {
                guard brightness != nil else { return }
                brightness = v; onBrightness(v)
            }
        case .center: trackCircle(t)
        default: break
        }
    }

    /// Adds up how far the direction of travel has turned, so a circle of any size, anywhere, counts.
    private func trackCircle(_ t: Touch) {
        guard !circleDone else { return }
        let p = CGPoint(x: t.x * Layout.aspect, y: t.y)
        let dx = Double(p.x - lastPoint.x), dy = Double(p.y - lastPoint.y)
        let step = hypot(dx, dy)
        guard step > 0.025 else { return }
        lastPoint = p; travelled += step
        let heading = atan2(dy, dx)
        defer { lastHeading = heading }
        guard let last = lastHeading else { return }
        let turn = remainder(heading - last, 2 * .pi)
        if abs(turn) > 2 { turned = 0; travelled = 0 } else { turned += turn }   // doubled back
        circle = min(max(turned / (1.8 * .pi), -1), 1)
        if abs(circle) >= 1, travelled > 0.5 {
            circleDone = true
            onCircle()
        }
    }

    private func lift() {
        let pressed: Media?
        if case .button(let b)? = zone, let f = finger, Zone.at(f.x, f.y) == zone { pressed = b } else { pressed = nil }
        if !circleDone { circle = 0 }
        release()
        if let pressed { onButton(pressed) }
    }

    private func release() {
        guard touchID != nil else { return }
        touchID = nil; finger = nil; zone = nil; sliding = false
        onCapture(nil)
    }
}
