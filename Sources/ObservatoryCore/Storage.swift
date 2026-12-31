import Foundation

public enum StorageCategory: String, CaseIterable, Sendable, Codable, Identifiable {
    case simulators, scratch, agents, packages, projects, xcode
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .projects: "Projects"
        case .simulators: "Simulators"
        case .scratch: "Temporary files"
        case .agents: "AI tools"
        case .xcode: "Xcode"
        case .packages: "Packages"
        }
    }
}

public struct StorageRoot: Sendable, Hashable, Codable, Identifiable {
    public let category: StorageCategory
    public let path: String
    public let title: String
    public var id: String { path }
    public init(_ c: StorageCategory, _ p: String, _ t: String) { category = c; path = p; title = t }

    public static func standard(home h: String = NSHomeDirectory(), projectFolders: [String]? = nil) -> [StorageRoot] {
        let folders = projectFolders ?? ["Desktop", "Developer", "Projects", "code"].map { h + "/" + $0 }
        var r = folders.map { StorageRoot(.projects, $0, ($0 as NSString).lastPathComponent) }
        let dev = h + "/Library/Developer", caches = h + "/Library/Caches"
        r += [
            .init(.scratch, "/private/tmp", "Temporary folder"),
            .init(.agents, h + "/.claude", "Claude Code"), .init(.agents, h + "/.codex", "Codex"), .init(.agents, h + "/.gemini", "Gemini"),
            .init(.agents, h + "/Library/Application Support/Claude", "Claude app"),
            .init(.xcode, dev + "/Xcode/DerivedData", "DerivedData"), .init(.xcode, dev + "/Xcode/Archives", "Archives"),
            .init(.xcode, dev + "/Xcode/iOS DeviceSupport", "Device support"), .init(.xcode, caches + "/org.swift.swiftpm", "Swift packages"),
            .init(.packages, h + "/.npm", "npm"), .init(.packages, h + "/.cache", "Shared cache"), .init(.packages, caches + "/Homebrew", "Homebrew downloads"),
            .init(.packages, caches + "/CocoaPods", "CocoaPods"), .init(.packages, caches + "/pip", "pip"), .init(.packages, h + "/.gradle", "Gradle"), .init(.packages, h + "/.cargo", "Cargo"),
            // Slowest to walk, and Xcode already reports device sizes, so these come last.
            .init(.simulators, dev + "/XCTestDevices", "Test devices"),
            .init(.simulators, dev + "/CoreSimulator/Devices", "Simulator devices"),
        ]
        return r.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

public struct StorageBranch: Sendable, Codable, Equatable, Identifiable {
    public let root: StorageRoot
    public var node: StorageNode
    public var measuredAt: Date
    public var id: String { root.path }
}

public struct StorageSnapshot: Sendable, Codable, Equatable {
    public var branches: [StorageBranch] = []
    public init() {}
    public var measuredAt: Date? { branches.map(\.measuredAt).min() }
    public var allocated: Int64 { branches.reduce(0) { $0 + $1.node.measure.allocated } }

    public func nodes(where match: (StorageNode) -> Bool, in c: StorageCategory? = nil) -> [StorageNode] {
        var out: [StorageNode] = []
        func walk(_ n: StorageNode) { if match(n) { out.append(n) }; n.children.forEach(walk) }
        for b in branches where c == nil || b.root.category == c { walk(b.node) }
        return out
    }
    /// Topmost repositories, each with everything inside it.
    public var projects: [StorageNode] {
        var out: [StorageNode] = []
        func walk(_ n: StorageNode) { if n.isRepository { out.append(n) } else { n.children.forEach(walk) } }
        for b in branches where b.root.category == .projects { walk(b.node) }
        return out.sorted { $0.measure.allocated > $1.measure.allocated }
    }

    static var file: URL { AppFolder.url.appending(path: "storage.json") }
    public static func load() -> StorageSnapshot? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } }
    public func save() throws { try JSONEncoder().encode(self).write(to: Self.file, options: .atomic) }
}

public enum AppFolder {
    public static var url: URL {
        let u = URL.applicationSupportDirectory.appending(path: "Observatory", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return u
    }
}

public enum StorageSurvey {
    /// Two roots at a time with throttled disk access, so a survey yields to whatever you are doing.
    public static func run(_ roots: [StorageRoot], width: Int = 2, onProgress: @escaping @Sendable (Int) -> Void = { _ in }, onBranch: @escaping @Sendable (StorageBranch) async -> Void) async {
        await withTaskGroup(of: StorageBranch?.self) { group in
            var it = roots.makeIterator()
            func next() {
                guard let r = it.next() else { return }
                group.addTask(priority: .utility) {
                    setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_UTILITY)
                    defer { setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_DEFAULT) }
                    guard let node = try? DiskScanner(onProgress: onProgress).scan(r.path) else { return nil }
                    return StorageBranch(root: r, node: node, measuredAt: Date())
                }
            }
            for _ in 0..<width { next() }
            for await b in group { if let b { await onBranch(b) }; if !Task.isCancelled { next() } }
        }
    }
}
