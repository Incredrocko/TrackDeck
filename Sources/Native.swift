import AppKit
import AudioToolbox
import CoreAudio

// macOS has no public API for system-wide raw touches, built-in display brightness or
// media commands, so those three come from private frameworks loaded at run time.
private func load<T>(_ framework: String, _ name: String, _ type: T.Type) -> T? {
    let path = "/System/Library/PrivateFrameworks/\(framework).framework/\(framework)"
    guard let h = dlopen(path, RTLD_NOW), let p = dlsym(h, name) else { return nil }
    return unsafeBitCast(p, to: type)
}

struct Touch: Equatable {
    var id: Int32
    /// 0...1 from the left edge, 0...1 from the TOP edge.
    var x: CGFloat, y: CGFloat
}

// MARK: Trackpad

final class Trackpad {
    static let shared = Trackpad()
    /// Called on the main thread, only while `delivering` is true.
    var onFrame: (([Touch]) -> Void)?

    private typealias Callback = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, Int32, Double, Int32) -> Int32
    private let createList = load("MultitouchSupport", "MTDeviceCreateList", (@convention(c) () -> Unmanaged<CFArray>).self)
    private let dimensions = load("MultitouchSupport", "MTDeviceGetSensorSurfaceDimensions", (@convention(c) (UnsafeRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32).self)
    private let register = load("MultitouchSupport", "MTRegisterContactFrameCallback", (@convention(c) (UnsafeRawPointer, Callback) -> Void).self)
    private let unregister = load("MultitouchSupport", "MTUnregisterContactFrameCallback", (@convention(c) (UnsafeRawPointer, Callback) -> Void).self)
    private let startDevice = load("MultitouchSupport", "MTDeviceStart", (@convention(c) (UnsafeRawPointer, Int32) -> Int32).self)
    private let stopDevice = load("MultitouchSupport", "MTDeviceStop", (@convention(c) (UnsafeRawPointer) -> Int32).self)

    private var list: CFArray?          // keeps the device references alive
    private var devices: [UnsafeRawPointer] = []
    private let lock = NSLock()
    private var latest: [UnsafeRawPointer: [Touch]] = [:]
    private var _delivering = false

    var deviceCount: Int { devices.count }
    var delivering: Bool {
        get { lock.withLock { _delivering } }
        set { lock.withLock { _delivering = newValue } }
    }
    var current: [Touch] { lock.withLock { latest.values.flatMap { $0 } } }

    private static let callback: Callback = { device, raw, count, _, _ in
        guard let device else { return 0 }
        var touches: [Touch] = []
        if let raw {
            for i in 0..<Int(count) {
                let t = raw + i * 96
                let state = t.load(fromByteOffset: 20, as: Int32.self)
                guard state == 3 || state == 4 else { continue }   // finger making / keeping contact
                touches.append(Touch(id: t.load(fromByteOffset: 16, as: Int32.self),
                                     x: CGFloat(t.load(fromByteOffset: 32, as: Float.self)),
                                     y: 1 - CGFloat(t.load(fromByteOffset: 36, as: Float.self))))
            }
        }
        Trackpad.shared.receive(device, touches)
        return 0
    }

    private func receive(_ device: UnsafeRawPointer, _ touches: [Touch]) {
        let send = lock.withLock { latest[device] = touches; return _delivering }
        if send { DispatchQueue.main.async { self.onFrame?(touches) } }
    }

    func start() {
        stop()
        guard let createList, let dimensions, let register, let startDevice else { return }
        let l = createList().takeRetainedValue()
        list = l
        for i in 0..<CFArrayGetCount(l) {
            guard let d = CFArrayGetValueAtIndex(l, i) else { continue }
            var w: Int32 = 0, h: Int32 = 0
            _ = dimensions(d, &w, &h)
            guard w > h else { continue }   // a Magic Mouse is taller than it is wide
            register(d, Self.callback)
            _ = startDevice(d, 0)
            devices.append(d)
        }
    }

    func stop() {
        for d in devices { unregister?(d, Self.callback); _ = stopDevice?(d) }
        devices = []
        lock.withLock { latest = [:] }
    }

    /// Picks up a trackpad that was connected or removed since the last start.
    func refreshIfChanged() {
        guard let createList, let list else { return start() }
        if CFArrayGetCount(createList().takeRetainedValue()) != CFArrayGetCount(list) { start() }
    }
}

// MARK: Volume

enum Volume {
    private static var device: AudioObjectID? {
        var a = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let r = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return r == noErr && id != 0 ? id : nil
    }
    private static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static let volume = kAudioHardwareServiceDeviceProperty_VirtualMainVolume

    /// nil when the current output has no software volume (many HDMI displays).
    static var level: Double? {
        get {
            guard let d = device else { return nil }
            var a = address(volume, kAudioObjectPropertyScopeOutput), v = Float32(0), size = UInt32(4)
            return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? Double(v) : nil
        }
        set {
            guard let d = device, let newValue else { return }
            var a = address(volume, kAudioObjectPropertyScopeOutput), v = Float32(min(max(newValue, 0), 1))
            AudioObjectSetPropertyData(d, &a, 0, nil, 4, &v)
            if v > 0, muted { muted = false }
        }
    }
    static var muted: Bool {
        get {
            guard let d = device else { return false }
            var a = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput), v = UInt32(0), size = UInt32(4)
            return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr && v != 0
        }
        set {
            guard let d = device else { return }
            var a = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput), v = UInt32(newValue ? 1 : 0)
            AudioObjectSetPropertyData(d, &a, 0, nil, 4, &v)
        }
    }
}

// MARK: Brightness (built-in display)

enum Brightness {
    private static let get = load("DisplayServices", "DisplayServicesGetBrightness", (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self)
    private static let set = load("DisplayServices", "DisplayServicesSetBrightness", (@convention(c) (UInt32, Float) -> Int32).self)
    private static var display: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }
    static var level: Double? {
        get {
            guard let d = display, let get else { return nil }
            var v: Float = 0
            return get(d, &v) == 0 ? Double(v) : nil
        }
        set {
            guard let d = display, let set, let newValue else { return }
            _ = set(d, Float(min(max(newValue, 0.03), 1)))   // never fully black
        }
    }
}

// MARK: Media keys

enum Media: Int, CaseIterable {
    case previous, playPause, next

    var title: String { ["Previous", "Play/Pause", "Next"][rawValue] }
    var symbol: String { ["backward.fill", "playpause.fill", "forward.fill"][rawValue] }

    private static let command = load("MediaRemote", "MRMediaRemoteSendCommand", (@convention(c) (Int32, CFDictionary?) -> Bool).self)

    func send() {
        if AXIsProcessTrusted() { SystemKey.post([18, 16, 17][rawValue]) } else { _ = Self.command?([5, 2, 4][rawValue], nil) }
    }
}

// MARK: The keyboard's special keys

/// The same events the F1...F12 media keys produce. macOS only accepts them from apps with Accessibility access.
enum SystemKey {
    static let soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3   // NX_KEYTYPE_*

    static func post(_ key: Int, fine: Bool = false) {
        for state in [0xA, 0xB] {   // down, up
            let e = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                       modifierFlags: .init(rawValue: UInt(state << 8)), timestamp: 0, windowNumber: 0,
                                       context: nil, subtype: 8, data1: (key << 16) | (state << 8), data2: -1)?.cgEvent
            // Set outright, so the ⌘ being held is not part of it (⌘ + brightness toggles display mirroring).
            e?.flags = CGEventFlags(rawValue: UInt64(state << 8)).union(fine ? [.maskAlternate, .maskShift] : [])
            e?.post(tap: .cghidEventTap)
        }
    }
}

/// Moves a level so that macOS shows its own slider: go to one fine step (1/64) short of the
/// target, then press the real key for the last step.
final class SystemSlider {
    private let up: Int, down: Int, minimum: Int, get: () -> Double?, set: (Double) -> Void
    private var last: Int?
    private var pending: Int?       // the key still to be pressed
    private var moves = 0

    init(up: Int, down: Int, minimum: Int, get: @escaping () -> Double?, set: @escaping (Double) -> Void) {
        self.up = up; self.down = down; self.minimum = minimum; self.get = get; self.set = set
    }

    static func plan(from last: Int, to target: Double, minimum: Int) -> (step: Int, before: Double, isUp: Bool)? {
        let step = min(max(Int((target * 64).rounded()), minimum), 64)
        guard step != last else { return nil }
        let isUp = step == 64 || (step > last && step > minimum)
        return (step, Double(isUp ? step - 1 : step + 1) / 64, isUp)
    }

    func begin(at level: Double?) { last = level.map { Int(($0 * 64).rounded()) } }

    func move(to target: Double) {
        guard AXIsProcessTrusted() else { return set(target) }
        guard let p = Self.plan(from: last ?? -1, to: target, minimum: minimum) else { return }
        last = p.step
        set(p.before)

        // macOS needs a moment to notice the new level; a key pressed too soon steps from the old one.
        let isFirst = pending == nil
        pending = p.isUp ? up : down
        if isFirst {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [self] in
                if let key = pending { SystemKey.post(key, fine: true) }
                pending = nil
            }
        }
        // Once the finger rests, make sure the level stays where the finger left it: macOS animates
        // brightness keys, and one that finishes late can pull the level back.
        moves += 1
        let current = moves
        for delay in [0.2, 0.4, 0.65] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
                guard moves == current, let level = get(), abs(level - Double(p.step) / 64) > 0.006 else { return }
                set(Double(p.step) / 64)
            }
        }
    }

    static let volume = SystemSlider(up: SystemKey.soundUp, down: SystemKey.soundDown, minimum: 0,
                                     get: { Volume.level }, set: { Volume.level = $0 })
    static let brightness = SystemSlider(up: SystemKey.brightnessUp, down: SystemKey.brightnessDown, minimum: 2,
                                         get: { Brightness.level }, set: { Brightness.level = $0 })
}

// MARK: Screenshots

/// Presses the Mac's own screenshot shortcut, whatever it is set to in System Settings, so saving,
/// thumbnail and sound are the usual ones and no Screen Recording permission is needed.
enum Screenshot: Int32 {
    case screen = 28, area = 30   // "Save picture of screen / selected area as a file"

    private static let value = load("SkyLight", "CGSGetSymbolicHotKeyValue", (@convention(c) (Int32, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt32>) -> Int32).self)
    private static let enabled = load("SkyLight", "CGSIsSymbolicHotKeyEnabled", (@convention(c) (Int32) -> Bool).self)

    var shortcut: (key: UInt16, flags: CGEventFlags)? {
        guard let value = Self.value, let enabled = Self.enabled, enabled(rawValue) else { return nil }
        var char: UInt16 = 0, key: UInt16 = 0, flags: UInt32 = 0
        return value(rawValue, &char, &key, &flags) == 0 ? (key, CGEventFlags(rawValue: UInt64(flags))) : nil
    }

    func take() {
        guard let s = shortcut else { return }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: s.key, keyDown: down)
            e?.flags = s.flags
            e?.post(tap: .cghidEventTap)
        }
    }
}

/// Keeps the page underneath still while two fingers draw a screenshot swipe.
final class ScrollBlocker {
    static let shared = ScrollBlocker()
    private var tap: CFMachPort?
    private var listening = false
    private var coastingUntil = 0.0
    var swiping = false

    /// Listens only while the hold key is down (and briefly after), so normal scrolling is never touched.
    func listen(_ on: Bool) {
        listening = on
        if on {
            if tap == nil { create() }
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        } else {
            swiping = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                if !listening, let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            }
        }
    }

    /// The swipe worked: also drop the scrolling that coasts on after the fingers lift.
    func finish() { coastingUntil = ProcessInfo.processInfo.systemUptime + 1.5 }

    private func create() {
        guard AXIsProcessTrusted() else { return }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: 1 << CGEventType.scrollWheel.rawValue, callback: { _, type, event, _ in
            ScrollBlocker.shared.handle(type, event) ? Unmanaged.passUnretained(event) : nil
        }, userInfo: nil)
        if let tap { CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes) }
    }

    /// Whether the event may go on to the app under the pointer.
    private func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        guard type == .scrollWheel else {   // macOS switched the listener off because it was slow
            if listening, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        let phase = e.getIntegerValueField(.scrollWheelEventScrollPhase)
        if phase == 1 || phase == 128 { coastingUntil = 0 }     // fingers down again: a new scroll
        if phase == 4 || phase == 8 { return true }             // apps need to see a scroll they know about end
        return !(swiping || ProcessInfo.processInfo.systemUptime < coastingUntil)
    }
}
