import AppKit
import ObservatoryCore
import SwiftUI

@main
struct ObservatoryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopover(model: model)
        } label: {
            Image(nsImage: Glyph.image(model.glyph))
                .accessibilityLabel("Observatory, \(model.glyph.level.word)")
        }
        .menuBarExtraStyle(.window)

        Window("Observatory", id: "main") { MainView(model: model) }
            .defaultSize(width: 1080, height: 740)
            .defaultLaunchBehavior(.suppressed)
            .commands { CommandGroup(replacing: .newItem) {} }

        Settings { SettingsView(model: model).disabled(AppModel.isDemo) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
            Snapshots.run(into: CommandLine.arguments[i + 1]); return
        }
        AppModel.shared.start()
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: nil)
        }
        if CommandLine.arguments.contains("--open") { AppWindows.openMain() }
        Pose.strike(.shared)
    }
    @objc private func windowChanged(_ note: Notification) {
        guard let w = note.object as? NSWindow, w.identifier?.rawValue.hasPrefix("main") == true else { return }
        let closing = note.name == NSWindow.willCloseNotification
        AppModel.shared.watch("window", !closing && w.occlusionState.contains(.visible))
        if closing { NSApp.setActivationPolicy(.accessory) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { AppWindows.openMain(); return false }
}

/// A Dock icon only while the window is open.
@MainActor enum AppWindows {
    static var open: OpenWindowAction?
    static func openMain() {
        NSApp.setActivationPolicy(.regular)
        (open ?? EnvironmentValues().openWindow)(id: "main")
        NSApp.activate()
    }
}

/// A ring that fills with memory use. The centre appears only when something needs attention.
@MainActor enum Glyph {
    private static var cache: [String: NSImage] = [:]
    static func image(_ g: GlyphState) -> NSImage {
        let step = g.step, level = g.level, key = "\(step)-\(level.rawValue)"
        if let i = cache[key] { return i }
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY), radius: CGFloat = 6.4
            let track = NSBezierPath(); track.appendArc(withCenter: c, radius: radius, startAngle: 0, endAngle: 360); track.lineWidth = 2
            NSColor.black.withAlphaComponent(0.28).setStroke(); track.stroke()
            let arc = NSBezierPath(); arc.appendArc(withCenter: c, radius: radius, startAngle: 90, endAngle: 90 - 360 * max(0.03, step), clockwise: true)
            arc.lineWidth = 2; arc.lineCapStyle = .round; NSColor.black.setStroke(); arc.stroke()
            if level >= .strained {
                let d: CGFloat = level == .critical ? 6 : 3.6
                NSColor.black.setFill(); NSBezierPath(ovalIn: NSRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)).fill()
            }
            return true
        }
        img.isTemplate = true
        cache[key] = img
        return img
    }
}
