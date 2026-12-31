import AppKit
import ObservatoryCore
import SwiftUI

/// Poses the real app for a screenshot: `--demo --pose cleanup --dark`. Performs no actions.
@MainActor enum Pose {
    /// The pointer may be resting where the window opens, and would highlight something in the picture.
    static let isOn = CommandLine.arguments.contains("--pose")
    private static func value(_ flag: String) -> String? {
        CommandLine.arguments.firstIndex(of: flag).flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
    }
    static func strike(_ m: AppModel) {
        if CommandLine.arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if CommandLine.arguments.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
        guard let pose = value("--pose") else { return }
        // Tells the screenshot script which window to photograph, once it has settled.
        Task {
            try? await Task.sleep(for: .seconds(3))
            if let w = NSApp.windows.filter({ $0.isVisible && $0.frame.width > 300 && !($0.sheetParent != nil) }).max(by: { $0.frame.height < $1.frame.height }) { FileHandle.standardOutput.write(Data("\(w.windowNumber)\n".utf8)) }
        }
        if pose == "popover" { return float(MenuBarPopover(model: m)) }
        if let p = AppModel.Place(rawValue: pose == "review" ? "cleanup" : pose) { m.place = p }
        AppWindows.openMain()
        guard pose == "review" else { return }
        let picks: [CleanupKind] = [.buildOutput, .dependencies, .simulatorDevice, .worktree]
        let items = picks.compactMap { k in m.cleanup.first { $0.kind == k && $0.safety <= .review } }
        Task { try? await Task.sleep(for: .seconds(1)); m.reviewing = .init(items: items) }
    }
    /// The popover's content in a plain panel, because macOS opens the real one only for a click. Its glass has nothing to blur in a photo, so the back is solid.
    private static func float(_ v: some View) {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let host = NSHostingView(rootView: v.background(Color(nsColor: .windowBackgroundColor), in: shape).overlay { shape.strokeBorder(.primary.opacity(0.14)) })
        let w = NSPanel(contentRect: NSRect(x: 500, y: 300, width: 360, height: 520), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = true; w.level = .floating; w.isReleasedWhenClosed = false
        w.contentView = host
        Task {
            w.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(600))
            w.setContentSize(host.fittingSize); w.invalidateShadow()
        }
    }
}

/// Renders each screen to a PNG with live data, for checking the design without driving the pointer. Performs no actions.
@MainActor enum Snapshots {
    static func run(into dir: String) {
        let m = AppModel.shared
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        Task {
            m.watch("snapshot", true); m.start()
            if CommandLine.arguments.contains("--survey") { m.measureStorage(); while m.survey != nil { try? await Task.sleep(for: .milliseconds(300)) } }
            try? await Task.sleep(for: .seconds(14))
            for dark in [false, true] {
                let tag = dark ? "dark" : "light"
                for p in AppModel.Place.allCases where !dark || p == .overview || p == .storage {
                    m.place = p
                    if p == .sessions { m.selectedSession = m.sessions.max { $0.members.count < $1.members.count }?.id }
                    await shoot(PlaceView(model: m).frame(width: 900, height: p == .overview ? 1180 : 1000).background(.background), "\(dir)/\(p.rawValue)-\(tag).png", dark)
                }
                await shoot(PopoverView(model: m).fixedSize().background(.background), "\(dir)/popover-\(tag).png", dark)
            }
            if let safe = m.cleanup.first(where: { $0.safety == .regenerable }) {
                await shoot(ReviewSheet(model: m, items: [safe] + m.cleanup.filter { $0.kind == .simulatorDevice }.prefix(2)).fixedSize().background(.background), "\(dir)/review-light.png", false, wait: 9)
            }
            exit(0)
        }
    }
    private static func shoot(_ v: some View, _ path: String, _ dark: Bool, wait: Double = 0.8) async {
        let h = NSHostingView(rootView: v)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: h.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.contentView = h
        w.setFrameOrigin(NSPoint(x: -20000, y: -20000)); w.orderBack(nil)
        try? await Task.sleep(for: .seconds(wait))
        h.layoutSubtreeIfNeeded()
        if let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds) { h.cacheDisplay(in: h.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
        w.close()
    }
}
