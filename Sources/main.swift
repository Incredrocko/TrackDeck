import AppKit
import ServiceManagement
import SwiftUI

enum HoldKey: String, CaseIterable {
    case command = "⌘ Command", option = "⌥ Option", control = "⌃ Control", function = "fn Globe"
    var flag: CGEventFlags {
        switch self {
        case .command: .maskCommand
        case .option: .maskAlternate
        case .control: .maskControl
        case .function: .maskSecondaryFn
        }
    }
    static let all: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn]
}

enum CircleAction: String, CaseIterable {
    case mute = "Mute / Unmute", missionControl = "Mission Control", openApp = "Open App…", nothing = "Nothing"
}

enum Prefs {
    private static let d = UserDefaults.standard
    static var key: HoldKey {
        get { d.string(forKey: "holdKey").flatMap(HoldKey.init) ?? .command }
        set { d.set(newValue.rawValue, forKey: "holdKey") }
    }
    static var circle: CircleAction {
        get { d.string(forKey: "circle").flatMap(CircleAction.init) ?? .mute }
        set { d.set(newValue.rawValue, forKey: "circle") }
    }
    static var app: String? {
        get { d.string(forKey: "circleApp") }
        set { d.set(newValue, forKey: "circleApp") }
    }
    static var paused: Bool { get { d.bool(forKey: "paused") } set { d.set(newValue, forKey: "paused") } }
    /// Off by default: the overlay then only appears for a moment when the app is opened.
    static var showHUD: Bool { get { d.bool(forKey: "showWhileHolding") } set { d.set(newValue, forKey: "showWhileHolding") } }
}

/// Swallows trackpad clicks under the pointer while a finger is on a button or slider.
final class ShieldView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let surface = Surface()
    private let popup = Popup()
    private var item: NSStatusItem!
    private var hud: NSPanel!, shield: NSPanel!
    private var heldSince: Double?, blocked = false, active = false
    private var frozenAt: CGPoint?
    private var previewUntil = 0.0

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.and.hand.point.up.left.filled", accessibilityDescription: "TrackDeck")
        let menu = NSMenu(); menu.delegate = self; item.menu = menu

        GlassSetting.refresh()   // remember the setting the glass starts with
        hud = overlayPanel(NSRect(x: 0, y: 0, width: HUD.size.width + 2 * HUD.margin, height: HUD.size.height + 2 * HUD.margin))
        hud.contentView = NSHostingView(rootView: HUD(s: surface))
        hud.ignoresMouseEvents = true
        shield = overlayPanel(NSRect(x: 0, y: 0, width: 160, height: 160))
        shield.contentView = ShieldView()
        shield.backgroundColor = NSColor(white: 0, alpha: 0.01)   // fully clear windows let clicks through

        surface.onButton = { [weak self] b in b.send(); Self.tick(); self?.popup.show(.button(b)) }
        surface.onVolume = { SystemSlider.volume.move(to: $0) }
        surface.onBrightness = { SystemSlider.brightness.move(to: $0) }
        surface.onCircle = { [weak self] in Self.tick(); self?.runCircle() }
        surface.onSwiping = { ScrollBlocker.shared.swiping = $0 }
        surface.onSwipe = { [weak self] in self?.screenshot($0 == 3 ? .screen : .area) }
        surface.onCapture = { [weak self] in self?.capture($0) }

        Trackpad.shared.onFrame = { [weak self] touches in
            guard let self, self.active else { return }
            self.surface.process(touches, at: ProcessInfo.processInfo.systemUptime)
            if let p = self.frozenAt { CGWarpMouseCursorPosition(p) }
        }
        Trackpad.shared.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Trackpad.shared.start() }
        }

        // Reading the modifier state needs no permission, unlike a global key monitor.
        let t = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.poll() }
        t.tolerance = 0.01
        RunLoop.main.add(t, forMode: .common)

        // Opened by a person, not started by macOS at login.
        let e = NSAppleEventManager.shared().currentAppleEvent
        if e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue != keyAELaunchedAsLogInItem {
            preview()
            if !AXIsProcessTrusted() { askAccess() }
        }
#if DEVTOOLS
        if let i = CommandLine.arguments.firstIndex(of: "--slidertest"), i + 1 < CommandLine.arguments.count {
            DevTools.sliderTest(CommandLine.arguments[i + 1])
        }
        if CommandLine.arguments.contains("--shottest-screen") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.screenshot(.screen) } }
        if CommandLine.arguments.contains("--shottest-area") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            self.screenshot(.area)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {   // cancel the picker with Escape
                for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap) }
            }
        } }
#endif
    }

    /// Opening the app again while it is already running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        preview()
        return false
    }

    private func preview() {
        previewUntil = ProcessInfo.processInfo.systemUptime + 5
        readLevels()
        updateHUD()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.05) { [weak self] in self?.updateHUD() }
    }

    private func readLevels() {
        surface.brightness = Brightness.level
        surface.volume = Volume.level
        surface.muted = Volume.muted
    }

    func applicationWillTerminate(_ n: Notification) { deactivate(); Trackpad.shared.stop() }

    // MARK: Hold key

    private func poll() {
        let now = ProcessInfo.processInfo.systemUptime
        let flags = CGEventSource.flagsState(.combinedSessionState).intersection(HoldKey.all)
        guard !Prefs.paused, flags.contains(Prefs.key.flag) else {
            heldSince = nil; blocked = false
            return deactivate()
        }
        if heldSince == nil { heldSince = now }
        let held = now - heldSince!
        // Another modifier or any key press means a shortcut such as ⌘C or ⌘Tab: stay out of the way.
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        if (!active && flags != Prefs.key.flag) || sinceKey < held { blocked = true }
        if blocked { return deactivate() }
        if !active, held > 0.2 { activate() }
    }

    private func activate() {
        active = true
        Trackpad.shared.refreshIfChanged()
        readLevels()
        surface.activate(existing: Trackpad.shared.current)
        Trackpad.shared.delivering = true
        ScrollBlocker.shared.listen(true)
        updateHUD()
    }

    private var wantsHUD: Bool {
        ProcessInfo.processInfo.systemUptime < previewUntil || (active && Prefs.showHUD)
    }

    private func updateHUD() {
        guard wantsHUD else { return fade(to: 0) }
        GlassSetting.refresh()
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let f = screen?.visibleFrame { hud.setFrameOrigin(NSPoint(x: f.midX - hud.frame.width / 2, y: f.minY + 60 - HUD.margin)) }
        fade(to: 1)
    }

    private func deactivate() {
        guard active else { return }
        active = false
        Trackpad.shared.delivering = false
        ScrollBlocker.shared.listen(false)
        surface.deactivate()
        updateHUD()
    }

    private func fade(to alpha: CGFloat) {
        if alpha > 0, !hud.isVisible { hud.alphaValue = 0; hud.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; hud.animator().alphaValue = alpha }) { [weak self] in
            if let self, !self.wantsHUD { self.hud.orderOut(nil) }
        }
    }

    // MARK: Pointer

    private func capture(_ zone: Zone?) {
        guard let zone else {
            frozenAt = nil
            CGAssociateMouseAndMouseCursorPosition(1)
            shield.orderOut(nil)
            return
        }
        SystemSlider.volume.begin(at: Volume.level)
        SystemSlider.brightness.begin(at: Brightness.level)
        frozenAt = CGEvent(source: nil)?.location
        CGAssociateMouseAndMouseCursorPosition(0)
        if zone != .center {   // the middle stays clickable, so ⌘-click keeps working there
            let m = NSEvent.mouseLocation
            shield.setFrameOrigin(NSPoint(x: m.x - 80, y: m.y - 80))
            shield.orderFrontRegardless()
        }
    }

    private static func tick() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    func screenshot(_ shot: Screenshot) {
        Self.tick()
        ScrollBlocker.shared.finish()
        blocked = true              // the trackpad is needed for picking the area, even with the key still held
        previewUntil = 0
        deactivate(); updateHUD(); popup.hide()
        guard AXIsProcessTrusted() else { return askAccess() }
        guard shot.shortcut != nil else {
            return popup.show(.init(title: "Shortcut Is Off", symbol: "exclamationmark.triangle.fill"))
        }
        // First let the overlay fade, then keep the pop-up out of the full-screen picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { shot.take() }
        DispatchQueue.main.asyncAfter(deadline: .now() + (shot == .screen ? 0.85 : 0.3)) { [weak self] in self?.popup.show(.screenshot(shot)) }
    }

    private func runCircle() {
        var e = PopupEvent(title: "", ring: surface.circle)
        switch Prefs.circle {
        case .mute:
            Volume.muted.toggle()
            surface.muted = Volume.muted
            e.title = surface.muted ? "Muted" : "Unmuted"
            e.symbol = surface.muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        case .missionControl:
            open("/System/Applications/Mission Control.app")
            e = .app("/System/Applications/Mission Control.app", ring: surface.circle)
        case .openApp:
            guard let a = Prefs.app else { return }
            open(a)
            e = .app(a, ring: surface.circle)
        case .nothing: return
        }
        popup.show(e)
    }

    private func open(_ path: String) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, on: Bool = false, to m: NSMenu, value: Any? = nil) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self; i.state = on ? .on : .off; i.representedObject = value
            m.addItem(i)
        }
        func submenu(_ title: String) -> NSMenu {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""), m = NSMenu()
            i.submenu = m; menu.addItem(i)
            return m
        }
        add(Trackpad.shared.deviceCount == 0 ? "No trackpad found" : "Hold \(Prefs.key.rawValue) and touch the trackpad", nil, to: menu)
        menu.addItem(.separator())
        add("Enabled", #selector(togglePaused), on: !Prefs.paused, to: menu)
        add("Show Overlay While Holding", #selector(toggleHUD), on: Prefs.showHUD, to: menu)
        let keys = submenu("Hold Key")
        for k in HoldKey.allCases { add(k.rawValue, #selector(pickKey), on: k == Prefs.key, to: keys, value: k.rawValue) }
        let circles = submenu("Drawing a Circle")
        for c in CircleAction.allCases {
            var title = c.rawValue
            if c == .openApp, c == Prefs.circle, let a = Prefs.app { title = "Open \(FileManager.default.displayName(atPath: a))…" }
            add(title, #selector(pickCircle), on: c == Prefs.circle, to: circles, value: c.rawValue)
        }
        menu.addItem(.separator())
        add("Open at Login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled, to: menu)
        if !AXIsProcessTrusted() { add("Show Mac Volume & Brightness Sliders…", #selector(askAccess), to: menu) }
        menu.addItem(.separator())
        add("Quit TrackDeck", #selector(quit), to: menu)
    }

    @objc private func togglePaused() { Prefs.paused.toggle() }
    @objc private func toggleHUD() { Prefs.showHUD.toggle() }
    @objc private func pickKey(_ i: NSMenuItem) { if let k = (i.representedObject as? String).flatMap(HoldKey.init) { Prefs.key = k } }
    @objc private func pickCircle(_ i: NSMenuItem) {
        guard let c = (i.representedObject as? String).flatMap(CircleAction.init) else { return }
        if c == .openApp {
            let p = NSOpenPanel()
            p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.application]
            NSApp.activate()
            guard p.runModal() == .OK, let u = p.url else { return }
            Prefs.app = u.path
        }
        Prefs.circle = c
    }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { NSApp.activate(); NSAlert(error: error).runModal() }
    }
    @objc private func askAccess() {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
#if DEVTOOLS
if MainActor.assumeIsolated({ DevTools.run(CommandLine.arguments) }) { exit(DevTools.failures == 0 ? 0 : 1) }
#endif
let delegate = AppDelegate()
app.delegate = delegate
app.run()
