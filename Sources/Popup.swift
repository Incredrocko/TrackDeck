import AppKit
import SwiftUI

/// A borderless window that floats over everything, full-screen apps included, without taking focus.
func overlayPanel(_ r: NSRect) -> NSPanel {
    let p = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.level = .screenSaver
    p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
    p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    return p
}

/// What just fired: a button, or a circle (`ring` is its direction) and what the circle did.
struct PopupEvent {
    var title: String
    var symbol = ""
    var appIcon: NSImage?
    var ring: Double?

    static func button(_ b: Media) -> PopupEvent { .init(title: b.title, symbol: b.symbol) }

    static func screenshot(_ s: Screenshot) -> PopupEvent {
        s == .screen ? .init(title: "Screenshot", symbol: "camera.viewfinder") : .init(title: "Select an Area", symbol: "rectangle.dashed")
    }

    static func app(_ path: String, ring: Double) -> PopupEvent {
        // Safari in /Applications is a link; without resolving it the icon gets a shortcut arrow.
        let u = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return .init(title: u.deletingPathExtension().lastPathComponent, appIcon: NSWorkspace.shared.icon(forFile: u.path), ring: ring)
    }
}

/// The rounded square that appears below the camera for a moment when something fires.
final class Popup {
    static let size: CGFloat = 160
    static let margin: CGFloat = 30   // room for the glass's shadow
    static let duration = 1.2
    private(set) lazy var panel: NSPanel = {
        let p = overlayPanel(NSRect(x: 0, y: 0, width: Self.size + 2 * Self.margin, height: Self.size + 2 * Self.margin))
        p.ignoresMouseEvents = true
        return p
    }()
    private var shown = 0

    func show(_ e: PopupEvent) {
        GlassSetting.refresh()
        shown += 1
        let current = shown
        // Built afresh each time, so its animation starts over even when the same button fires twice.
        panel.contentView = NSHostingView(rootView: PopupView(event: e))
        if let s = Self.screen { panel.setFrameOrigin(Self.origin(on: s)) }
        if !panel.isVisible { panel.alphaValue = 0; panel.orderFrontRegardless() }
        fade(to: 1, 0.12)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration) { [weak self] in
            guard let self, self.shown == current else { return }
            self.fade(to: 0, 0.25) { if self.shown == current { self.panel.orderOut(nil) } }
        }
    }

    /// Gone at once, so it is not in the picture.
    func hide() { shown += 1; panel.orderOut(nil) }

    private func fade(to alpha: CGFloat, _ time: Double, then: @escaping () -> Void = {}) {
        NSAnimationContext.runAnimationGroup({ $0.duration = time; panel.animator().alphaValue = alpha }, completionHandler: then)
    }

    /// The screen with the camera notch; otherwise the one the pointer is on.
    private static var screen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    private static func origin(on s: NSScreen) -> NSPoint {
        let top = max(s.safeAreaInsets.top, s.frame.maxY - s.visibleFrame.maxY)
        return NSPoint(x: s.frame.midX - size / 2 - margin, y: s.frame.maxY - top - 10 - size - margin)
    }
}

/// Stands in for @State, which needs a compiler plug-in that only full Xcode includes.
final class PopupProgress: ObservableObject {
    @Published var value: Double
    init(_ v: Double) { value = v }
}

struct PopupView: View {
    let event: PopupEvent
    @ObservedObject private var progress: PopupProgress

    /// `animated: false` draws the finished state, for snapshots.
    init(event: PopupEvent, animated: Bool = true) {
        self.event = event
        progress = PopupProgress(animated ? 0 : 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let ring = event.ring {
                    Circle().stroke(Palette.tile, lineWidth: 5)
                    Circle().trim(from: 0, to: progress.value)
                        .stroke(Palette.accent, style: .init(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .scaleEffect(x: ring < 0 ? -1 : 1)
                }
                if let i = event.appIcon {
                    Image(nsImage: i).resizable().frame(width: 52, height: 52)
                } else {
                    Image(systemName: event.symbol)
                        .font(.system(size: event.ring == nil ? 52 : 31, weight: .medium))
                        .symbolRenderingMode(event.symbol.contains("slash") ? .monochrome : .hierarchical)   // else the speaker fades behind its slash
                        .symbolEffect(.bounce, value: progress.value)
                }
            }
            .frame(width: 78, height: 78)
            .padding(.top, 22)
            Spacer(minLength: 0)
            Text(event.title).font(.system(size: 14, weight: .semibold))
                .lineLimit(1).truncationMode(.tail)
                .haze()
                .padding(.horizontal, 14).padding(.bottom, 30)   // above the edge, where the glass bends the background
        }
        .foregroundStyle(.primary)
        .frame(width: Popup.size, height: Popup.size)
        .glassCard(34)
        .padding(Popup.margin)
        .onAppear { withAnimation(.easeOut(duration: 0.45)) { progress.value = 1 } }
    }
}
