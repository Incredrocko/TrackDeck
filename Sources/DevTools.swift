#if DEVTOOLS   // left out of the normal app, so other programs cannot use it to drive TrackDeck
import SwiftUI

/// `TrackDeck --selftest`, `--hardwaretest`, `--snapshot <folder>` `--showcase`, `--popuptest <folder>` and `--icon <png>`; used by build.sh and for checking changes.
enum DevTools {
    static var failures = 0

    @MainActor static func run(_ args: [String]) -> Bool {
        if args.contains("--selftest") { selftest(); return true }
        if args.contains("--hardwaretest") { hardwareTest(); return true }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count { snapshots(args[i + 1]); return true }
        if let i = args.firstIndex(of: "--icon"), i + 1 < args.count { png(Icon(), args[i + 1], scale: 1); return true }
        if let i = args.firstIndex(of: "--popuptest"), i + 1 < args.count { popupTest(args[i + 1]); return true }
        if args.contains("--showcase") { showcase(); return true }
        return false
    }

    /// Every pop-up and the trackpad overlay on real glass, light above dark, in a normal window for 60 s,
    /// plus the floating pop-up itself in the opposite of the current theme for the first 30 s.
    @MainActor private static func showcase() {
        let s = Surface()
        s.volume = 0.6; s.brightness = 0.8
        s.activate(existing: [])
        s.process([Touch(id: 1, x: 0.5, y: 0.11)], at: 0)
        func row(_ scheme: NSAppearance.Name) -> NSView {
            let v = NSHostingView(rootView: HStack(spacing: -40) {
                ForEach(samples.indices, id: \.self) { PopupView(event: samples[$0], animated: false) }
                HUD(s: s).scaleEffect(0.55).frame(width: 300, height: 200)
            }
            .frame(width: 1600, height: 230).scaleEffect(0.9).frame(width: 1460, height: 230)
            .background(LinearGradient(colors: scheme == .aqua ? [.white, .cyan, .orange, .white, .mint] : [.black, .indigo, .purple, .black, .blue],
                                       startPoint: .leading, endPoint: .trailing)))
            v.appearance = NSAppearance(named: scheme)
            return v
        }
        let stack = NSStackView(views: [row(.aqua), row(.darkAqua)])
        stack.orientation = .vertical; stack.spacing = 0
        let w = NSWindow(contentRect: NSRect(x: 0, y: 200, width: 1460, height: 460), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "TrackDeck showcase"; w.contentView = stack; w.isReleasedWhenClosed = false
        NSApp.setActivationPolicy(.regular)
        w.orderFrontRegardless()
        let popup = Popup()
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        popup.panel.appearance = NSAppearance(named: isDark ? .aqua : .darkAqua)
        for _ in 0..<30 { popup.show(.button(.playPause)); RunLoop.main.run(until: Date() + 1) }
        RunLoop.main.run(until: Date() + 30)
    }

    private static let samples: [PopupEvent] = Media.allCases.map(PopupEvent.button) + [
        .init(title: "Muted", symbol: "speaker.slash.fill", ring: 1),
        .init(title: "Unmuted", symbol: "speaker.wave.3.fill", ring: 1),
        .app("/System/Applications/Mission Control.app", ring: -1),
        .app("/Applications/Safari.app", ring: 1),
        .screenshot(.screen), .screenshot(.area),
    ]

    /// Shows every pop-up on screen in turn without triggering anything, and saves what each window drew.
    @MainActor private static func popupTest(_ dir: String) {
        let popup = Popup()
        func save(_ name: String) {
            // An app may capture its own windows without permission; unlike cacheDisplay this includes the glass.
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let f = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage"),
                  let img = unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(popup.panel.windowNumber), 1)?.takeRetainedValue() else {
                return print("skip   could not capture \(name)")
            }
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/live-\(name).png"))
        }
        for (i, e) in samples.enumerated() {
            popup.show(e)
            RunLoop.main.run(until: Date() + 0.2); save("\(i)a")
            RunLoop.main.run(until: Date() + 0.5); save("\(i)b")
            check("\(e.title) visible at \(popup.panel.frame)", popup.panel.isVisible && popup.panel.alphaValue == 1)
        }
        RunLoop.main.run(until: Date() + Popup.duration)
        check("hidden afterwards", !popup.panel.isVisible)

        // The same change macOS makes when the theme is switched, but only inside this process.
        let system = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? NSAppearance.Name.darkAqua : .aqua
        func theme() -> NSAppearance.Name? { popup.panel.contentView?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) }
        popup.show(samples[1])
        check("starts in the Mac's theme (\(system.rawValue))", theme() == system)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: name)
            RunLoop.main.run(until: Date() + 0.1)
            check("switches to \(name.rawValue) while showing", theme() == name)
            RunLoop.main.run(until: Date() + 0.3); save(name.rawValue)
        }
        for s in NSScreen.screens { print("screen", s.frame, "camera inset", s.safeAreaInsets.top, "notch from x", s.auxiliaryTopLeftArea?.maxX ?? -1, "to", s.auxiliaryTopRightArea?.minX ?? -1) }
    }

    private static func check(_ name: String, _ ok: Bool) {
        print(ok ? "ok    " : "FAIL  ", name)
        if !ok { failures += 1 }
    }

    private static func circlePoints(_ r: Double, _ turns: Double, cx: Double = 0.5, cy: Double = 0.6) -> [(Double, Double)] {
        (0...60).map { i in
            let a = Double(i) / 60 * turns * 2 * .pi - .pi / 2
            return (cx + r * cos(a) / Layout.aspect, cy + r * sin(a))
        }
    }

    private static func selftest() {
        var log: [String] = []
        let s = Surface()
        s.volume = 0.5; s.brightness = 0.5
        s.onButton = { log.append("button \($0)") }
        s.onVolume = { log.append(String(format: "vol %.2f", $0)) }
        s.onBrightness = { log.append(String(format: "bri %.2f", $0)) }
        s.onCircle = { log.append("circle") }
        var captured = false
        s.onCapture = { captured = $0 != nil }
        var time = 0.0
        func stroke(_ pts: [(Double, Double)], id: Int32 = 1) -> [String] {
            log = []
            for p in pts { time += 0.01; s.process([Touch(id: id, x: p.0, y: p.1)], at: time) }
            time += 0.01; s.process([], at: time)
            return log
        }
        check("ignored while key is up", stroke([(0.5, 0.1), (0.5, 0.1)]).isEmpty && !captured)
        s.activate(existing: [])
        check("previous", stroke([(0.1, 0.1), (0.1, 0.1)]) == ["button previous"])
        check("play/pause", stroke([(0.5, 0.1), (0.5, 0.1)]) == ["button playPause"])
        check("next", stroke([(0.9, 0.1), (0.9, 0.1)]) == ["button next"])
        check("sliding off a button cancels it", stroke([(0.5, 0.1), (0.5, 0.5)]).isEmpty)
        let v = stroke([(0.95, 0.4), (0.95, 0.6), (0.95, 0.99)])
        check("volume follows finger to 0", v.last == "vol 0.00" && v.allSatisfy { $0.hasPrefix("vol") })
        check("volume top is 1", stroke([(0.95, 0.5), (0.95, 0.1)]).last == "vol 1.00")
        check("brightness follows finger", stroke([(0.05, 0.9), (0.05, 0.6015)]) == ["bri 0.50"])
        check("quick edge tap changes nothing", stroke([(0.95, 0.9), (0.95, 0.9)]).isEmpty)
        check("circle clockwise", stroke(circlePoints(0.25, 1)) == ["circle"])
        check("circle counter-clockwise", stroke(circlePoints(0.25, -1)) == ["circle"])
        check("small off-centre circle", stroke(circlePoints(0.12, 1.05, cx: 0.3, cy: 0.5)) == ["circle"])
        check("half circle does nothing", stroke(circlePoints(0.25, 0.5)).isEmpty)
        check("straight swipe does nothing", stroke((0...30).map { (0.2 + Double($0) * 0.02, 0.6) }).isEmpty)
        check("scribble does nothing", stroke((0...90).map { (0.5 + 0.2 * sin(Double($0) / 5), 0.6) }).isEmpty)
        check("finger released", !captured)
        log = []
        s.process([Touch(id: 1, x: 0.5, y: 0.1), Touch(id: 2, x: 0.6, y: 0.1)], at: time)
        s.process([], at: time)
        check("two fingers ignored", log.isEmpty && !captured)

        var swiping = false
        s.onSwipe = { log.append("swipe \($0)") }
        s.onSwiping = { swiping = $0 }
        /// Fingers land one after another, move together, and lift one after another.
        func swipe(_ n: Int, from: (Double, Double), by: (Double, Double), over steps: Int = 25) -> [String] {
            log = []
            func at(_ f: Int, _ k: Int) -> Touch {
                let p = Double(k) / Double(steps)
                return Touch(id: Int32(20 + f), x: from.0 + 0.12 * Double(f) + by.0 * p, y: from.1 + by.1 * p)
            }
            for f in 1...n { time += 0.01; s.process((0..<f).map { at($0, 0) }, at: time) }
            for k in 1...steps { time += 0.01; s.process((0..<n).map { at($0, k) }, at: time) }
            for f in (0..<n).reversed() { time += 0.01; s.process((0..<f).map { at($0, steps) }, at: time) }
            return log
        }
        check("three fingers down", swipe(3, from: (0.35, 0.12), by: (0, 0.7)) == ["swipe 3"] && !swiping)
        check("two fingers down", swipe(2, from: (0.4, 0.12), by: (0.03, 0.7)) == ["swipe 2"] && !swiping)
        check("starting over a button or slider", swipe(3, from: (0.7, 0.05), by: (0, 0.8)) == ["swipe 3"])
        check("four fingers do nothing", swipe(4, from: (0.3, 0.12), by: (0, 0.7)).isEmpty)
        check("two fingers up do nothing", swipe(2, from: (0.4, 0.9), by: (0, -0.7)).isEmpty)
        check("sideways does nothing", swipe(3, from: (0.1, 0.2), by: (0.6, 0.05)).isEmpty)
        check("short scroll does nothing", swipe(2, from: (0.4, 0.2), by: (0, 0.25)).isEmpty)
        check("scroll from the middle does nothing", swipe(2, from: (0.4, 0.5), by: (0, 0.45)).isEmpty)
        check("slow scroll does nothing", swipe(2, from: (0.4, 0.12), by: (0, 0.7), over: 250).isEmpty && !swiping)
        check("one finger works again afterwards", stroke([(0.5, 0.1), (0.5, 0.1)]) == ["button playPause"])
        for shot in [Screenshot.screen, .area] {
            check("screenshot shortcut \(shot): \(shot.shortcut.map { "key \($0.key) flags \(String($0.flags.rawValue, radix: 16))" } ?? "off")", shot.shortcut != nil)
        }
        s.activate(existing: [Touch(id: 7, x: 0.5, y: 0.1)])
        check("finger already down is ignored", stroke([(0.5, 0.1), (0.95, 0.5)], id: 7).isEmpty)
        s.process([Touch(id: 3, x: 0.95, y: 0.5)], at: time)
        s.deactivate()
        check("releasing the key lets go", !captured)

        typealias S = SystemSlider
        for (from, to, low, want) in [(32, 0.75, 0, (48, 47.0, true)), (32, 0.25, 0, (16, 17.0, false)), (32, 0, 0, (0, 1.0, false)),
                                      (32, 1, 0, (64, 63.0, true)), (32, 0, 2, (2, 3.0, false)), (-1, 0, 0, (0, 1.0, false))] {
            let p = S.plan(from: from, to: to, minimum: low)
            check("slider \(from) to \(to)", p?.step == want.0 && p?.before == want.1 / 64 && p?.isUp == want.2)
        }
        check("slider stays quiet when unchanged", S.plan(from: 32, to: 0.501, minimum: 0) == nil)
        print(failures == 0 ? "all passed" : "\(failures) failed")
    }

    /// Needs Accessibility, so run it through the app: `open TrackDeck.app --args --slidertest <log>`.
    static func sliderTest(_ path: String) {
        var out = "trusted \(AXIsProcessTrusted())\n"
        func run(_ name: String, _ s: SystemSlider, _ get: @escaping () -> Double?, then: @escaping () -> Void) {
            guard let old = get() else { out += "\(name) unavailable\n"; return then() }
            // Sudden jumps and finger-like slides (every second one), ending where it started.
            let far = old > 0.5 ? old - 0.125 : old + 0.125
            s.begin(at: old)
            func step(_ n: Int) {
                let target = n % 2 == 0 ? far : old, from = n % 2 == 0 ? old : far, slide = n % 4 > 1
                if slide { for k in 1...25 { DispatchQueue.main.asyncAfter(deadline: .now() + Double(k) * 0.01) { s.move(to: from + (target - from) * Double(k) / 25) } } }
                else { s.move(to: target) }
                DispatchQueue.main.asyncAfter(deadline: .now() + (slide ? 1.1 : 0.5)) {
                    let got = get() ?? -1
                    out += String(format: "%@ %@ %@ wanted %.3f got %.3f\n", abs(got - target) < 0.012 ? "ok  " : "FAIL", name, slide ? "slide" : "jump", target, got)
                    if n < 7 { step(n + 1) } else { then() }
                }
            }
            step(0)
        }
        run("volume", .volume, { Volume.level }) {
            run("brightness", .brightness, { Brightness.level }) { try? out.write(toFile: path, atomically: true, encoding: .utf8) }
        }
    }

    /// Changes the real volume, mute and brightness, putting each back straight away.
    private static func hardwareTest() {
        Trackpad.shared.start()
        check("trackpad found", Trackpad.shared.deviceCount > 0)
        Trackpad.shared.stop()
        if let old = Volume.level {
            let wasMuted = Volume.muted, target = old > 0.5 ? old - 0.1 : old + 0.1
            Volume.level = target; usleep(150_000)
            check("set volume", abs((Volume.level ?? -1) - target) < 0.04)
            Volume.level = old
            Volume.muted = !wasMuted; usleep(150_000)
            check("toggle mute", Volume.muted == !wasMuted)
            Volume.muted = wasMuted
        } else { print("skip   volume: this output has no software volume") }
        if let old = Brightness.level {
            let target = old > 0.5 ? old - 0.15 : old + 0.15
            Brightness.level = target; usleep(400_000)
            check("set brightness", abs((Brightness.level ?? -1) - target) < 0.05)
            Brightness.level = old
        } else { print("skip   brightness: no built-in display") }
        print(failures == 0 ? "all passed" : "\(failures) failed")
    }

    @MainActor private static func snapshots(_ dir: String) {
        func shot(_ name: String, _ pts: [(Double, Double)], lift: Bool = false) {
            let s = Surface()
            s.volume = 0.78; s.brightness = 1
            s.activate(existing: [])
            for (i, p) in pts.enumerated() { s.process([Touch(id: 1, x: p.0, y: p.1)], at: Double(i) * 0.01) }
            if lift { s.process([], at: 9) }
            png(HUD(s: s).padding(20).background(.black), "\(dir)/\(name).png", scale: 2)
        }
        shot("idle", [])
        shot("play", [(0.5, 0.11)])
        shot("circle", circlePoints(0.21, 0.8))
        shot("volume", [(0.94, 0.4), (0.94, 0.72)])
        for (i, e) in samples.enumerated() {
            png(PopupView(event: e, animated: false).padding(20).background(Color(white: 0.45)), "\(dir)/popup-\(i).png", scale: 2)
        }
    }

    @MainActor private static func png(_ v: some View, _ path: String, scale: CGFloat) {
        let r = ImageRenderer(content: v); r.scale = scale
        guard let img = r.cgImage, let d = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]),
              (try? d.write(to: URL(fileURLWithPath: path))) != nil else { failures += 1; return print("could not write", path) }
    }
}

private struct Icon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185).fill(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.08)], startPoint: .top, endPoint: .bottom))
            Circle().trim(from: 0, to: 0.8).stroke(Color(red: 0.23, green: 0.49, blue: 0.97), style: .init(lineWidth: 60, lineCap: .round))
                .rotationEffect(.degrees(-90)).frame(width: 440, height: 440)
            Circle().fill(.white).frame(width: 130, height: 130).offset(x: -209, y: -68)
        }.frame(width: 824, height: 824).padding(100)
    }
}
#endif
