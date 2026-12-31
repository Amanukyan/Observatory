import Foundation

/// An invented developer's Mac, for screenshots and for trying the app without showing your own.
/// Only the measurements are made up. Every sentence, class and link on screen comes from the code that reads a real Mac.
public struct Demo: Sendable {
    public struct Moment: Sendable { public let date: Date, cpu: Double, memory: Double, swap: UInt64 }

    public let system: SystemSnapshot
    public let table: ProcessTable
    public let sessions: [AgentSession]
    public let devices: [SimulatorDevice]
    public let runtimes: [SimulatorRuntime]
    public let storage: StorageSnapshot
    public let worktrees: [WorktreeReport]
    public let history: [Moment]

    public static func make(now: Date = Date()) -> Demo {
        var crowd = Crowd(now: now)
        var devices = simulators(&crowd, now)
        let sessions = agents(&crowd, &devices, now)
        everythingElse(&crowd)
        return Demo(system: system(now), table: ProcessTable(date: now, procs: crowd.procs), sessions: sessions, devices: devices, runtimes: runtimes(now),
                    storage: storage(now), worktrees: worktrees(now), history: history(now))
    }

    // MARK: processes

    private static let gb = 1_073_741_824.0
    private static let home = "/Users/sam", code = "/Users/sam/Developer"

    private struct Crowd {
        let now: Date
        var procs: [Proc] = []
        private var next: pid_t = 600
        init(now: Date) { self.now = now }

        /// `average`: share of one core used since it started.
        @discardableResult
        mutating func add(_ name: String, _ family: Family, _ size: Double, cpu: Double = 0, hours: Double = 30, average: Double = 0.01, parent: pid_t = 1, _ args: String = "", port: UInt16? = nil, marker: String? = nil, installed: Bool = false) -> Proc {
            next += 7
            let began = now.addingTimeInterval(-hours * 3600)
            var p = Proc(key: ProcKey(pid: next, start: UInt64(began.timeIntervalSince1970 * 1_000_000)), ppid: parent, uid: 501, name: name, path: "/usr/local/bin/" + name,
                         args: args.isEmpty ? [name] : args.split(separator: " ").map(String.init), marker: marker.map { SessionMarker(provider: "claude", sessionID: $0) }, family: family)
            p.memory = UInt64(size * gb); p.cpu = cpu; p.cpuSeconds = average * hours * 3600; p.watts = cpu * 0.045
            p.ports = port.map { [$0] } ?? []; p.isInstalledApp = installed
            procs.append(p)
            return p
        }
        mutating func add(_ n: Int, _ name: String, _ family: Family, total: Double, cpu: Double = 0) {
            for _ in 0..<n { add(name, family, total / Double(n), cpu: cpu / Double(n)) }
        }
    }

    private static func everythingElse(_ c: inout Crowd) {
        c.add("Safari", .browsers, 0.9, cpu: 4); c.add(31, "Safari Web Content", .browsers, total: 5.6, cpu: 12); c.add("Safari Networking", .browsers, 0.2)
        c.add("Xcode", .xcode, 2.4, cpu: 6); c.add("SourceKitService", .xcode, 1.1, cpu: 3); c.add(4, "XCBBuildService", .xcode, total: 0.3)
        c.add("Claude", .agents, 0.4, cpu: 2); c.add(6, "Claude Helper", .agents, total: 1.1, cpu: 3)
        c.add("Figma", .apps, 0.7, cpu: 1); c.add("Slack", .apps, 0.6); c.add("Music", .apps, 0.3, cpu: 2); c.add(22, "Other helpers", .apps, total: 0.8)
        c.add("WindowServer", .system, 1.3, cpu: 18); c.add("mds_stores", .system, 0.4, cpu: 5); c.add(240, "Background services", .system, total: 2.7, cpu: 9)
    }

    // MARK: simulators

    private static let ios = "com.apple.CoreSimulator.SimRuntime.iOS-27-2", oldIOS = "com.apple.CoreSimulator.SimRuntime.iOS-26-1"
    private static let watch = "com.apple.CoreSimulator.SimRuntime.watchOS-27-2", tv = "com.apple.CoreSimulator.SimRuntime.tvOS-27-2"
    private static func udid(_ n: Int) -> String { "5A3E8B1\(n)-6C42-4F0D-9B7A-1D2C3E4F5A6\(n)" }

    private static func simulators(_ c: inout Crowd, _ now: Date) -> [SimulatorDevice] {
        func device(_ n: Int, _ name: String, _ type: String, _ runtime: String, used days: Double, _ size: Double) -> SimulatorDevice {
            SimulatorDevice(udid: udid(n), name: name, runtimeID: runtime, typeID: "com.apple.CoreSimulator.SimDeviceType." + type, available: true, lastUsed: now.addingTimeInterval(-days * 86_400), dataSize: Int64(size * 1e9), booted: false)
        }
        func boot(_ d: SimulatorDevice, _ size: Double, hours: Double, busy: Double = 0) -> SimulatorDevice {
            var d = d; d.booted = true; d.bootedSince = now.addingTimeInterval(-hours * 3600)
            var mine = [c.add("SpringBoard", .simulators, size * 0.2, cpu: 1, hours: hours), c.add("mediaserverd", .simulators, size * 0.1, hours: hours), c.add("backboardd", .simulators, size * 0.12, cpu: 2, hours: hours)]
            if busy > 0 { d.apps = [c.add("Lighthouse", .simulators, size * 0.18, cpu: busy, hours: hours - 1, average: busy / 118, installed: true)]; mine += d.apps }
            let rest = size - mine.reduce(0) { $0 + Double($1.memory) / gb }
            c.add(60, "iOS services", .simulators, total: rest, cpu: 3)
            d.memory = UInt64(size * gb); d.cpu = mine.reduce(3) { $0 + $1.cpu }; d.processCount = mine.count + 60
            return d
        }
        return [
            boot(device(1, "Lighthouse QA", "iPhone-17", ios, used: 0, 6.1), 3.1, hours: 52, busy: 68),
            boot(device(2, "Lighthouse Small", "iPhone-SE-3rd-generation", ios, used: 0, 4.4), 2.8, hours: 50, busy: 57),
            boot(device(3, "Tidepool Tablet", "iPad-Pro-11-inch-M5", ios, used: 1, 5.2), 2.9, hours: 71),
            boot(device(4, "iPhone 17 Pro", "iPhone-17-Pro", ios, used: 1, 3.3), 2.5, hours: 26),
            device(5, "iPhone 17e", "iPhone-17e", ios, used: 6, 2.7), device(6, "iPhone Air", "iPhone-Air", ios, used: 24, 3.8),
            device(7, "iPhone 16", "iPhone-16", oldIOS, used: 64, 4.9), device(8, "Apple Watch Series 11", "Apple-Watch-Series-11-46mm", watch, used: 41, 1.6), device(9, "Apple TV 4K", "Apple-TV-4K", tv, used: 133, 1.2),
        ]
    }

    private static func runtimes(_ now: Date) -> [SimulatorRuntime] {
        [(ios, "27.2", "24C52", 8.3, 0.0), (oldIOS, "26.1", "23B80", 8.1, 64), (watch, "27.2", "24S51", 4.3, 41), (tv, "27.2", "24K51", 4.0, 133)].map {
            SimulatorRuntime(id: "runtime-" + $0.2, runtimeID: $0.0, version: $0.1, build: $0.2, size: Int64($0.3 * 1e9), deletable: true, lastUsed: now.addingTimeInterval(-$0.4 * 86_400))
        }
    }

    // MARK: sessions

    private static let offline = "0f6c2b1e-8a47-4d35-9e60-b1f2a7c3d401", editor = "1a7d3c2f-9b58-4e46-8f71-c203b8d4e512", copy = "2b8e4d30-ac69-4f57-9082-d314c9e5f623"
    private static let level = "3c9f5e41-bd7a-4068-a193-e425daf60734", charts = "4da06f52-ce8b-4179-b2a4-f536eb071845", past = "5eb17063-df9c-428a-83b5-0647fc182956"
    private static func checkout(_ project: String, _ branch: String, worktree: String? = nil) -> Checkout {
        Checkout(root: "\(code)/\(project)" + (worktree.map { "/.claude/worktrees/" + $0 } ?? ""), mainRoot: "\(code)/\(project)", branch: branch)
    }

    private static func agents(_ c: inout Crowd, _ devices: inout [SimulatorDevice], _ now: Date) -> [AgentSession] {
        func session(_ id: String, _ title: String, _ place: Checkout, _ state: AgentSession.State, hours: Double, _ size: Double, cpu: Double = 0) -> AgentSession {
            let root = c.add("claude", .agents, size, cpu: cpu, hours: hours, "claude --resume")
            return AgentSession(id: id, provider: "claude", title: title, cwd: place.root, checkout: place, state: state, startedAt: now.addingTimeInterval(-hours * 3600), lastActivity: now, root: root.key, members: [SessionMember(proc: root, evidence: .agent)])
        }
        var a = session(offline, "Add offline reading to Lighthouse", checkout("Lighthouse", "offline-reading", worktree: "offline-reading"), .working, hours: 3.4, 0.41, cpu: 14)
        let shell = a.root!.pid
        let build = c.add("xcodebuild", .builds, 0.52, cpu: 31, hours: 0.05, parent: shell, "xcodebuild test -scheme Lighthouse -destination name=Lighthouse\u{a0}QA")
        a.members += [build, c.add("swift-frontend", .builds, 0.74, cpu: 97, hours: 0.02, parent: build.pid, "swift-frontend -c Reader/OfflineStore.swift"), c.add("swift-frontend", .builds, 0.69, cpu: 95, hours: 0.02, parent: build.pid, "swift-frontend -c Reader/Library.swift"),
                      c.add("zsh", .agents, 0.004, hours: 0.05, parent: shell)].map { SessionMember(proc: $0, evidence: .child) }
        var b = session(editor, "Rework the Tidepool editor", checkout("Tidepool", "editor-rework"), .working, hours: 6.2, 0.37, cpu: 9)
        b.members += [c.add("node", .servers, 0.61, cpu: 7, hours: 5.9, parent: b.root!.pid, "node vite --port 5173", port: 5173), c.add("tsserver", .agents, 0.83, cpu: 4, hours: 5.9, parent: b.root!.pid, "node tsserver.js"), c.add("esbuild", .builds, 0.05, hours: 5.9, parent: b.root!.pid)].map { SessionMember(proc: $0, evidence: .child) }
        let idle = [session(copy, "Review onboarding copy", checkout("Lighthouse", "main"), .idle, hours: 20, 0.13), session(level, "Plan the Marble level format", checkout("Marble", "main"), .idle, hours: 27, 0.12)]
        let codex = c.add("codex", .agents, 0.09, hours: 8)
        let other = AgentSession(id: "codex-1", provider: "codex", title: "Codex in Terminal", cwd: code + "/orbit-api", checkout: checkout("orbit-api", "main"), state: .idle, startedAt: codex.startedAt, root: codex.key, members: [SessionMember(proc: codex, evidence: .agent)])
        let server = c.add("Python", .servers, 0.05, hours: 21 * 24 + 5, "python3 -m http.server 8000", port: 8000, marker: charts)
        let ended = AgentSession(id: charts, provider: "claude", title: "Prototype tide charts", cwd: code + "/Tidepool", checkout: checkout("Tidepool", "editor-rework"), state: .ended, startedAt: server.startedAt, lastActivity: now.addingTimeInterval(-20 * 86_400), members: [SessionMember(proc: server, evidence: .marker)])
        devices[0].links = [SimulatorLink(sessionID: offline, confidence: .confirmed, reason: "Seen running xcodebuild on it")]
        devices[1].links = [SimulatorLink(sessionID: offline, confidence: .inferred, reason: "4 commands in its transcript were aimed at this simulator")]
        devices[2].links = [SimulatorLink(sessionID: copy, confidence: .inferred, reason: "2 commands in its transcript were aimed at this simulator")]
        return [a, b] + idle + [other, ended]
    }

    // MARK: system

    private static func system(_ now: Date) -> SystemSnapshot {
        var s = SystemSnapshot()
        s.date = now; s.cpu = 0.46; s.hasCPU = true; s.cores = 12; s.load = 8.4
        s.memoryTotal = UInt64(32 * gb); s.memoryUsed = UInt64(26.8 * gb); s.compressed = UInt64(6.1 * gb); s.pressure = .warning; s.swapUsed = UInt64(6.2 * gb); s.swapTotal = UInt64(9 * gb)
        s.diskTotal = 994_662_584_320; s.diskFree = 187_300_000_000; s.uptime = 9 * 86_400
        return s
    }

    private static func history(_ now: Date) -> [Moment] {
        (0..<150).map { i in
            let t = Double(i), build = exp(-pow((t - 62) / 9, 2)) * 0.38 + exp(-pow((t - 128) / 13, 2)) * 0.27, ripple = sin(t * 1.7) * 0.03 + sin(t * 0.61 + 1) * 0.035
            return Moment(date: now.addingTimeInterval((t - 149) * 20), cpu: min(0.97, 0.21 + build + ripple), memory: 0.68 + t / 149 * 0.14 + build * 0.12 + sin(t * 0.23) * 0.008, swap: UInt64((3 + t / 149 * 3.2) * gb))
        }
    }

    // MARK: disk

    /// Sizes in GB. A folder's own size comes on top of its children's.
    private struct Folder {
        var name: String, own: Double, days = 20.0, works = 0, shared = 0.0, kind: ArtifactKind?, repo = false, inside: [Folder] = []
        static func f(_ name: String, _ own: Double, days: Double = 20, works: Int = 0, shared: Double = 0, _ kind: ArtifactKind) -> Folder { Folder(name: name, own: own, days: days, works: works, shared: shared, kind: kind) }
        static func f(_ name: String, _ own: Double, days: Double = 20, works: Int = 0, shared: Double = 0, repo: Bool = false, _ inside: [Folder] = []) -> Folder { Folder(name: name, own: own, days: days, works: works, shared: shared, kind: nil, repo: repo, inside: inside) }
    }
    private static func node(_ f: Folder, in parent: String, _ now: Date) -> StorageNode {
        let path = parent.isEmpty ? f.name : parent + "/" + f.name
        var n = StorageNode(path: path, name: (f.name as NSString).lastPathComponent)
        n.artifact = f.kind; n.isRepository = f.repo
        n.children = f.inside.map { node($0, in: path, now) }.sorted { $0.measure.allocated > $1.measure.allocated }
        n.measure.allocated = Int64(f.own * 1e9); n.measure.recoverable = Int64((f.own - f.shared) * 1e9); n.measure.files = Int(f.own * 9000) + 1; n.measure.works = f.works
        n.measure.newest = now.addingTimeInterval(-f.days * 86_400)
        for c in n.children { n.measure.add(c.measure) }
        return n
    }

    private static func storage(_ now: Date) -> StorageSnapshot {
        func worktree(_ name: String, _ size: Double, days: Double) -> Folder { .f(name, 0.4, days: days, repo: true, [.f(".build", size - 0.4, days: days, .swiftBuild)]) }
        let projects: [Folder] = [
            .f("Lighthouse", 0.6, days: 0.02, repo: true, [
                .f("build", 0, days: 3, [.f("DerivedData", 9.4, days: 3, .derivedData), .f("films", 7.2, days: 11, works: 64)]),
                .f(".claude/worktrees", 0, days: 0.02, [worktree("offline-reading", 3.1, days: 0.02), worktree("reader-fonts", 2.7, days: 12), worktree("share-sheet", 2.2, days: 5)]),
                .f("design", 6.3, days: 8, works: 1240, shared: 1.9), .f("Packages/ReaderKit/.build", 1.8, days: 9, .swiftBuild), .f(".git", 1.2, days: 0.1)]),
            .f("Marble", 0.3, days: 26, repo: true, [.f("target", 7.6, days: 26, .cargoTarget), .f("assets", 8.9, days: 33, works: 3120), .f(".git", 0.6, days: 26)]),
            .f("Tidepool", 0.4, days: 0.05, repo: true, [.f("node_modules", 1.9, days: 2, .nodeModules), .f(".next/cache", 1.1, days: 2, .taggedCache), .f("public/media", 2.3, days: 15, works: 410), .f(".git", 0.4, days: 0.1)]),
            .f("orbit-api", 0.2, days: 40, repo: true, [.f(".venv", 1.3, days: 48, .pythonEnv), .f("data", 2.2, days: 52)]),
            .f("field-notes", 1.4, days: 70, works: 530, repo: true), .f("tidy-cli", 0.1, days: 110, repo: true, [.f(".build", 0.7, days: 110, .swiftBuild)]), .f("dotfiles", 0.05, days: 95, repo: true),
        ]
        let tmp = "/private/tmp", dev = home + "/Library/Developer", caches = home + "/Library/Caches"
        let all: [(StorageRoot, [Folder], Double)] = [
            (.init(.projects, code, "Developer"), projects, 0),
            (.init(.scratch, tmp, "Temporary folder"), [.f("claude-501", 0, [
                .f("-Users-sam-Developer-Lighthouse", 0, [.f(offline, 1.7, days: 0.01), .f(past, 0.9, days: 9, [.f("dd", 4.6, days: 9, .derivedData)])]),
                .f("-Users-sam-Developer-Tidepool", 0, [.f(charts, 1.2, days: 21, works: 37)])])], 0.8),
            (.init(.agents, home + "/.claude", "Claude Code"), [.f("projects", 2.6, days: 0.01), .f("file-history", 0.5, days: 0.1)], 0.3),
            (.init(.agents, home + "/Library/Application Support/Claude", "Claude app"), [.f("local-agent-mode-sessions", 8.4, days: 4, shared: 5.1)], 1.6), (.init(.agents, home + "/.codex", "Codex"), [], 0.7),
            (.init(.xcode, dev + "/Xcode/DerivedData", "DerivedData"), [.f("Lighthouse-dkqwzvhnbtre", 8.7, days: 2, .derivedData), .f("Marble-epxmrcaoyulf", 3.1, days: 40, .derivedData), .f("ModuleCache.noindex", 2.2, days: 1, .derivedData)], 0),
            (.init(.xcode, dev + "/Xcode/Archives", "Archives"), [.f("2026-11-04", 2.6, days: 57, works: 3)], 0), (.init(.xcode, dev + "/Xcode/iOS DeviceSupport", "Device support"), [.f("iPhone18,1 27.1 (24B84)", 5.8, days: 46)], 0),
            (.init(.packages, home + "/.npm", "npm"), [.f("_cacache", 2.1, days: 2)], 0.1), (.init(.packages, home + "/.cache", "Shared cache"), [.f("huggingface", 4.7, days: 61)], 0),
            (.init(.packages, caches + "/Homebrew", "Homebrew downloads"), [.f("downloads", 0.8, days: 30)], 0),
            (.init(.simulators, dev + "/CoreSimulator/Devices", "Simulator devices"), [(1, 6.1, 0.1), (2, 4.4, 0.1), (3, 5.2, 1), (4, 3.3, 1), (5, 2.7, 6), (6, 3.8, 24), (7, 4.9, 64), (8, 1.6, 41), (9, 1.2, 133)].map { .f(udid($0.0), $0.1, days: $0.2) }, 0),
        ]
        var s = StorageSnapshot()
        s.branches = all.map { root, inside, own in StorageBranch(root: root, node: node(.f(root.path, own, inside), in: "", now), measuredAt: now.addingTimeInterval(-1500)) }
        return s
    }

    private static func worktrees(_ now: Date) -> [WorktreeReport] {
        func report(_ name: String, days: Double, _ change: (inout WorktreeReport) -> Void) -> WorktreeReport {
            var w = WorktreeReport(checkout: checkout("Lighthouse", name, worktree: name)); w.lastCommit = now.addingTimeInterval(-days * 86_400); w.ignored = [".build"]; change(&w); return w
        }
        return [report("offline-reading", days: 0.05) { $0.modified = 6; $0.untracked = 2 }, report("reader-fonts", days: 12) { $0.localOnlyCommits = 2 }, report("share-sheet", days: 5) { $0.modified = 3; $0.privateFiles = [".env"] }]
    }
}
