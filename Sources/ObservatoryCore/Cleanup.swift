import Darwin
import Foundation

public enum Safety: Int, Sendable, Codable, CaseIterable, Comparable, Identifiable {
    case regenerable, review, valuable, protected
    public var id: Int { rawValue }
    public static func < (a: Safety, b: Safety) -> Bool { a.rawValue < b.rawValue }
    public var title: String { ["Safe to regenerate", "Needs a look", "Potentially valuable", "In use or protected"][rawValue] }
}

public enum CleanupKind: String, Sendable, Codable, CaseIterable {
    case buildOutput, dependencies, cache, simulatorDevice, simulatorRuntime, worktree, sessionScratch, deviceSupport, archive
    public var title: String {
        switch self {
        case .buildOutput: "Build output"
        case .dependencies: "Installed dependencies"
        case .cache: "Caches"
        case .simulatorDevice: "Simulator devices"
        case .simulatorRuntime: "Simulator runtimes"
        case .worktree: "Worktrees"
        case .sessionScratch: "Session scratch files"
        case .deviceSupport: "Device support"
        case .archive: "Release archives"
        }
    }
}

public struct CleanupItem: Identifiable, Sendable, Equatable {
    public enum Method: Sendable, Equatable {
        case trash(String), deleteDevice(udid: String), deleteRuntime(id: String, runtimeID: String), removeWorktree(Checkout)
        public var isReversible: Bool { if case .trash = self { true } else { false } }
    }
    public let id: String
    public var kind: CleanupKind
    public var title: String
    public var owner: String?
    public var location: String?
    public var allocated: Int64
    public var recoverable: Int64
    public var lastUsed: Date?
    /// Where the date comes from, because "last changed" is not "last used".
    public var lastUsedLabel = "Last changed"
    public var regenerable: Bool
    public var consequence: String
    public var safety: Safety
    /// Why it is classified that way.
    public var reasons: [String] = []
    public var method: Method
}

public enum CleanupPlanner {
    public struct Context: Sendable {
        public var storage: StorageSnapshot
        public var sessions: [AgentSession]
        public var devices: [SimulatorDevice]
        public var runtimes: [SimulatorRuntime]
        public var worktrees: [WorktreeReport]
        /// Unnamed scratch folder → the open session whose transcript mentions it.
        public var scratchOwners: [String: String]
        public var now = Date()
        public init(storage: StorageSnapshot, sessions: [AgentSession], devices: [SimulatorDevice], runtimes: [SimulatorRuntime], worktrees: [WorktreeReport], scratchOwners: [String: String] = [:]) {
            self.storage = storage; self.sessions = sessions; self.devices = devices; self.runtimes = runtimes; self.worktrees = worktrees; self.scratchOwners = scratchOwners
        }
    }

    public static func plan(_ c: Context) -> [CleanupItem] {
        let items = artifacts(c) + caches(c) + scratch(c) + simulators(c) + worktrees(c)
        return items.filter { $0.allocated > 5_000_000 || $0.kind == .worktree }.sorted { ($0.recoverable, $0.id) > ($1.recoverable, $1.id) }
    }

    /// A folder inside another chosen folder must not be counted, or removed, twice.
    public static func withoutNested(_ items: [CleanupItem]) -> [CleanupItem] {
        let paths = Set(items.compactMap(\.location))
        return items.filter { i in
            guard var p = i.location else { return true }
            while p.count > 1 { p = (p as NSString).deletingLastPathComponent; if paths.contains(p) { return false } }
            return true
        }
    }

    private static func fresh(_ d: Date?, _ now: Date, hours: Double) -> Bool { d.map { now.timeIntervalSince($0) < hours * 3600 } ?? false }

    /// "dd" says nothing on its own, so the folder it sits in comes along, unless that is the project already named beside it.
    static func title(_ path: String, _ owner: String?) -> String {
        let name = (path as NSString).lastPathComponent, parent = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return parent == owner || parent.isEmpty || parent == "/" ? name : parent + "/" + name
    }

    static func artifacts(_ c: Context) -> [CleanupItem] {
        var out: [CleanupItem] = []
        let derived = c.storage.branches.first { $0.root.path.hasSuffix("/Xcode/DerivedData") }
        let projects = Dictionary(c.worktrees.map { ($0.checkout.root, $0.checkout.projectName) }) { a, _ in a }
        func add(_ n: StorageNode, kind: ArtifactKind, owner: String? = nil) {
            var item = CleanupItem(id: n.path, kind: .buildOutput, title: Self.title(n.path, owner), owner: owner, location: n.path, allocated: n.measure.allocated, recoverable: n.measure.recoverable,
                                   lastUsed: n.measure.newest, regenerable: true, consequence: "The next build takes longer while this is made again.", safety: .regenerable, method: .trash(n.path))
            switch kind {
            case .derivedData: item.reasons = ["Has the internal structure Xcode gives its build output"]
            case .swiftBuild, .cargoTarget: item.reasons = ["Build output next to its package file"]
            case .nodeModules, .pods, .pythonEnv:
                item.kind = .dependencies
                item.consequence = "You need to install packages again before this project runs. That needs a network connection."
                item.reasons = [kind == .pythonEnv ? "A Python environment. Packages installed by hand may not be listed anywhere" : "Installed from the lock file beside it"]
                if kind == .pythonEnv { item.safety = .review; item.regenerable = false }
            case .taggedCache: item.kind = .cache; item.reasons = ["Marked as a cache by the tool that made it"]
            }
            if n.measure.works > 0, kind != .nodeModules, kind != .pods { item.safety = .valuable; item.reasons.append("Also holds \(n.measure.works) media or document files") }
            if fresh(n.measure.newest, c.now, hours: 1) { item.safety = .protected; item.reasons.append("Changed within the last hour") }
            out.append(item)
        }
        func walk(_ n: StorageNode, _ owner: String?) {
            let owner = n.isRepository ? projects[n.path] ?? n.name : owner
            if let k = n.artifact { add(n, kind: k, owner: owner) } else { for child in n.children { walk(child, owner) } }
        }
        // Tools keep working parts in their own folders, so only projects and temporary files are searched.
        for b in c.storage.branches where [.projects, .scratch].contains(b.root.category) { walk(b.node, nil) }
        for i in out.indices {
            let parts = Set(out[i].id.split(separator: "/").map(String.init))
            guard let s = c.sessions.first(where: { s in s.state != .ended && parts.contains { $0 == s.id || c.scratchOwners[$0] == s.id } }) else { continue }
            out[i].safety = .protected; out[i].reasons.append("Belongs to “\(s.title)”, which is still open")
        }
        for n in derived?.node.children ?? [] {
            add(n, kind: .derivedData)
            let shared = n.name.hasSuffix(".noindex") || n.name.hasPrefix("SDK")
            out[out.count - 1].title = shared ? n.name : String(n.name.prefix { $0 != "-" }) + " build data"
            out[out.count - 1].owner = shared ? "All Xcode projects" : String(n.name.split(separator: "-").dropLast().joined(separator: "-"))
        }
        return distinct(out)
    }

    /// Two rows that read the same can't be told apart, so they show more of their paths until they can.
    static func distinct(_ items: [CleanupItem]) -> [CleanupItem] {
        var out = items
        for depth in 3...7 {
            let same = Dictionary(grouping: out.indices) { "\(out[$0].title)|\(out[$0].owner ?? "")" }.values.filter { $0.count > 1 }
            if same.isEmpty { break }
            for i in same.joined() { if let p = out[i].location { out[i].title = p.split(separator: "/").suffix(depth).joined(separator: "/") } }
        }
        return out
    }

    static func caches(_ c: Context) -> [CleanupItem] {
        var out: [CleanupItem] = []
        func item(_ n: StorageNode, _ kind: CleanupKind, _ title: String, _ consequence: String, _ safety: Safety, _ why: String, owner: String? = nil) {
            var i = CleanupItem(id: n.path, kind: kind, title: title, owner: owner, location: n.path, allocated: n.measure.allocated, recoverable: n.measure.recoverable, lastUsed: n.measure.newest,
                                regenerable: safety == .regenerable, consequence: consequence, safety: safety, reasons: [why], method: .trash(n.path))
            if fresh(n.measure.newest, c.now, hours: 1) { i.safety = .protected; i.reasons.append("Changed within the last hour") }
            out.append(i)
        }
        for b in c.storage.branches {
            switch b.root.title {
            case "npm": if let n = b.node.children.first(where: { $0.name == "_cacache" }) { item(n, .cache, "npm download cache", "Packages download again when a project needs them.", .regenerable, "npm rebuilds it by itself") }
            case "Homebrew downloads", "CocoaPods", "pip", "Swift packages":
                for n in b.node.children where n.artifact == nil { item(n, .cache, "\(b.root.title): \(n.name)", "Downloads again when needed.", .regenerable, "A download cache in the system's cache folder") }
            case "Shared cache":
                for n in b.node.children where n.artifact == nil { item(n, .cache, n.name, "Some tools keep large downloads such as AI models here. They would download again.", .review, "Different tools store different things in ~/.cache") }
            case "Device support":
                for n in b.node.children { item(n, .deviceSupport, n.name, "Xcode copies it again the next time you connect a device on this version. Crash logs from it can't be read until then.", .review, "Symbols copied from a connected device") }
            case "Archives":
                for n in b.node.children { item(n, .archive, "Archives from \(n.name)", "You lose the exact build and the symbols needed to read its crash reports.", .valuable, "May be the only copy of a build you shipped") }
            default: break
            }
        }
        return out
    }

    /// Scratch folders carry their session's ID in the path, which ties them to it for certain.
    static func scratch(_ c: Context) -> [CleanupItem] {
        guard let tmp = c.storage.branches.first(where: { $0.root.path == "/private/tmp" || $0.root.title == "Temporary folder" }) else { return [] }
        let live = Dictionary(c.sessions.filter { $0.state != .ended }.map { ($0.id, $0.title) }) { a, _ in a }
        let openSince = c.sessions.filter { $0.state != .ended }.compactMap(\.startedAt).min()
        var out: [CleanupItem] = []
        for agent in tmp.node.children where agent.name.hasPrefix("claude-") {
            for group in agent.children { for n in group.children where n.artifact == nil {
                let isSession = UUID(uuidString: n.name) != nil
                let project = group.name == "s" ? nil : group.name.split(separator: "-").last.map(String.init)
                var i = CleanupItem(id: n.path, kind: .sessionScratch, title: live[n.name] ?? "Scratch \(n.name.prefix(8))", owner: project, location: n.path, allocated: n.measure.allocated, recoverable: n.measure.recoverable,
                                    lastUsed: n.measure.newest, regenerable: false, consequence: "Drafts, renders and test output from this session are gone, even if its conversation refers to them.",
                                    safety: .review, reasons: [isSession ? "The folder is named after its session" : "A session scratch folder that doesn't say which session made it"], method: .trash(n.path))
                if n.measure.works > 0 { i.safety = .valuable; i.reasons.append("Holds \(n.measure.works) images, films, sounds or documents") }
                if live[n.name] != nil { i.safety = .protected; i.reasons.append("Its session is still open") }
                else if let s = c.scratchOwners[n.name], let title = live[s] { i.safety = .protected; i.reasons.append("“\(title)” works in it") }
                else if !isSession, let openSince, let made = created(n.path), made > openSince.addingTimeInterval(-60) { i.safety = .protected; i.reasons.append("May belong to a session that's still open") }
                else if fresh(n.measure.newest, c.now, hours: 48) { i.safety = .protected; i.reasons.append("Changed in the last two days") }
                out.append(i)
            } }
        }
        return out
    }

    private static func created(_ path: String) -> Date? {
        var s = stat()
        return lstat(path, &s) == 0 ? Date(timeIntervalSince1970: Double(s.st_birthtimespec.tv_sec)) : nil
    }

    static func simulators(_ c: Context) -> [CleanupItem] {
        let sizes = Dictionary(c.storage.nodes(where: { UUID(uuidString: $0.name) != nil }, in: .simulators).map { ($0.name, $0.measure) }) { a, _ in a }
        var out = c.devices.map { d in
            let m = sizes[d.udid]
            var i = CleanupItem(id: d.udid, kind: .simulatorDevice, title: d.name, owner: SimulatorRuntime.title(d.runtimeID), allocated: m?.allocated ?? d.dataSize, recoverable: m?.recoverable ?? d.dataSize,
                                lastUsed: d.lastUsed, regenerable: false, consequence: "Its apps, their data, sign-ins and photos are deleted for good. You can create a new, empty simulator of the same kind.",
                                safety: .review, method: .deleteDevice(udid: d.udid))
            i.lastUsedLabel = "Last used"
            if !d.available { i.reasons.append("Its runtime is no longer installed, so it can't start") }
            if let l = d.lastUsed { i.reasons.append("Last used \(l.formatted(.relative(presentation: .named)))") }
            if d.booted { i.safety = .protected; i.reasons = ["Running now"] } else if fresh(d.lastUsed, c.now, hours: 72) { i.safety = .protected; i.reasons.append("Used in the last three days") }
            return i
        }
        out += c.runtimes.map { r in
            let users = c.devices.filter { $0.runtimeID == r.runtimeID }
            var i = CleanupItem(id: r.id, kind: .simulatorRuntime, title: r.title, owner: "Build \(r.build)", allocated: r.size, recoverable: r.size, lastUsed: r.lastUsed, regenerable: true,
                                consequence: users.isEmpty ? "You would download it again from Xcode to test on this version." : "\(users.count) simulator\(users.count == 1 ? "" : "s") can't start until you download it again: \(users.prefix(4).map(\.name).formatted()).",
                                safety: .review, reasons: [users.isEmpty ? "No simulator uses it" : "\(users.count) simulator\(users.count == 1 ? " uses" : "s use") it"], method: .deleteRuntime(id: r.id, runtimeID: r.runtimeID))
            i.lastUsedLabel = "Last used"
            if users.contains(where: \.booted) { i.safety = .protected; i.reasons.append("A running simulator needs it") }
            if !r.deletable { i.safety = .protected; i.reasons.append("Part of Xcode") }
            return i
        }
        return out
    }

    static func worktrees(_ c: Context) -> [CleanupItem] {
        let sizes = Dictionary(c.storage.nodes(where: \.isRepository, in: .projects).map { ($0.path, $0.measure) }) { a, _ in a }
        return c.worktrees.filter(\.checkout.isWorktree).map { w in
            let root = w.checkout.root, m = sizes[root]
            var i = CleanupItem(id: root, kind: .worktree, title: w.checkout.branch ?? (root as NSString).lastPathComponent, owner: w.checkout.projectName, location: root, allocated: m?.allocated ?? 0, recoverable: m?.recoverable ?? 0,
                                lastUsed: w.lastCommit, regenerable: false, consequence: w.checkout.branch.map { "The folder goes. The branch “\($0)” and its commits stay in \(w.checkout.projectName)." } ?? "The folder goes. Its commits are also on another branch.",
                                safety: .review, method: .removeWorktree(w.checkout))
            i.lastUsedLabel = "Last commit"
            if w.failed { i.reasons.append("Git couldn't describe it") }
            if w.modified > 0 { i.reasons.append("\(w.modified) uncommitted change\(w.modified == 1 ? "" : "s")") }
            if w.untracked > 0 { i.reasons.append("\(w.untracked) file\(w.untracked == 1 ? "" : "s") Git doesn't know") }
            if w.strandedCommits > 0 { i.reasons.append("\(w.strandedCommits) commit\(w.strandedCommits == 1 ? "" : "s") on no branch") }
            if !w.privateFiles.isEmpty { i.reasons.append("Private files such as \(w.privateFiles[0])") }
            if w.hasUnsavedWork { i.safety = .protected }
            if w.locked { i.safety = .protected; i.reasons.append("Locked in Git") }
            if let s = c.sessions.first(where: { $0.state != .ended && $0.checkout?.root == root }) { i.safety = .protected; i.reasons.append("Open in “\(s.title)”") }
            if w.ignoredWorks > 0 { i.reasons.append("\(w.ignoredWorks) media or document files in folders Git ignores") }
            if i.safety == .review {
                i.reasons.append("Nothing uncommitted or untracked")
                if !w.ignored.isEmpty { i.reasons.append("Files Git ignores go too: \(w.ignored.prefix(4).joined(separator: ", "))\(w.ignored.count > 4 ? " and \(w.ignored.count - 4) more" : "")") }
                if w.localOnlyCommits > 0 { i.reasons.append("\(w.localOnlyCommits) commit\(w.localOnlyCommits == 1 ? "" : "s") only on this Mac") }
            }
            return i
        }
    }
}

/// The last line of defence. Whatever the planner says, nothing outside these rules can be touched.
public struct PathGuard: Sendable {
    let roots: [String]
    let never: [String]
    public init(roots: [String], home: String = NSHomeDirectory()) {
        self.roots = roots
        never = ["/.claude/projects", "/.claude/file-history", "/.claude/skills", "/.codex/sessions", "/.codex/archived_sessions", "/.ssh", "/Library/Keychains", "/Library/Application Support/Claude/claude-code-sessions", "/Library/Application Support/Claude/local-agent-mode-sessions"].map { home + $0 }
    }
    public func refusal(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.contains("/../"), !path.hasSuffix("/..") else { return "The path isn't absolute" }
        guard let real = realpath(path, nil) else { return "It's no longer there" }
        defer { free(real) }
        guard String(cString: real) == path else { return "It's a link to somewhere else" }
        guard roots.contains(where: { path.hasPrefix($0 + "/") }) else { return "It's outside the folders Observatory may clean" }
        guard !never.contains(where: { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }) else { return "It holds conversation history or credentials" }
        guard access(path + "/.git", F_OK) != 0 else { return "It's a Git repository" }
        return nil
    }
}

public struct JournalEntry: Codable, Sendable, Identifiable, Equatable {
    public enum Outcome: String, Codable, Sendable { case removed, trashed, skipped, failed, restored, stopped, shutDown }
    public var id = UUID()
    public var date = Date()
    public let title: String
    public let kind: String
    public let location: String?
    public let bytes: Int64
    public var outcome: Outcome
    public var trashedTo: String?
    public var note: String?
}

public struct Journal: Sendable {
    let file: URL
    public init(file: URL = AppFolder.url.appending(path: "journal.jsonl")) { self.file = file }
    public func append(_ e: JournalEntry) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let line = try enc.encode(e) + Data("\n".utf8)
        if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
        let h = try FileHandle(forWritingTo: file)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: line)
        try h.synchronize()
    }
    public func entries() -> [JournalEntry] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return ((try? Data(contentsOf: file)) ?? Data()).split(separator: 10).compactMap { try? dec.decode(JournalEntry.self, from: $0) }.reversed()
    }
}

public struct CleanupEngine: Sendable {
    public enum Check: Sendable, Equatable { case ready, blocked(String) }
    let pathGuard: PathGuard
    let journal: Journal
    let trash: @Sendable (URL) throws -> URL?

    public init(pathGuard: PathGuard, journal: Journal = Journal(), trash: @escaping @Sendable (URL) throws -> URL? = Self.systemTrash) {
        self.pathGuard = pathGuard; self.journal = journal; self.trash = trash
    }
    public static let systemTrash: @Sendable (URL) throws -> URL? = { url in
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        return out as URL?
    }

    /// Looks at the item as it is now. Used for the preview, and again just before anything is removed.
    public func check(_ item: CleanupItem) async -> Check {
        guard item.safety != .protected else { return .blocked(item.reasons.last ?? "It's protected") }
        switch item.method {
        case .trash(let path):
            if let r = pathGuard.refusal(path) { return .blocked(r) }
            if let u = ProcessSampler.users(ofPath: path).first { return .blocked("\(u.name) is using it") }
            if await Git.tracksFiles(in: path) { return .blocked("Git tracks files inside it") }
            guard let now = try? DiskScanner().scan(path) else { return .blocked("It couldn't be read") }
            if now.measure.unreadable > 0 { return .blocked("Part of it couldn't be read, so it can't be checked") }
            if let n = now.measure.newest, n.timeIntervalSinceNow > -600 { return .blocked("It changed a few minutes ago") }
            if item.safety == .regenerable, now.measure.works > 0, item.kind == .buildOutput { return .blocked("It now holds media or documents") }
            if Self.containsRepository(now) { return .blocked("There's a Git repository inside it") }
            return .ready
        case .deleteDevice(let udid):
            guard let all = try? await Simulators.devices() else { return .blocked("Xcode didn't answer") }
            guard let d = all.first(where: { $0.udid == udid }) else { return .blocked("It's no longer there") }
            return d.booted ? .blocked("It's running") : .ready
        case .deleteRuntime(let id, let runtimeID):
            guard let all = try? await Simulators.devices(), let runtimes = try? await Simulators.runtimes() else { return .blocked("Xcode didn't answer") }
            guard runtimes.contains(where: { $0.id == id && $0.deletable }) else { return .blocked("It's no longer there") }
            return all.contains { $0.runtimeID == runtimeID && $0.booted } ? .blocked("A running simulator needs it") : .ready
        case .removeWorktree(let c):
            guard Git.checkout(containing: c.root) == c, c.isWorktree else { return .blocked("It's no longer the same worktree") }
            if let u = ProcessSampler.users(ofPath: c.root).first { return .blocked("\(u.name) is using it") }
            let w = await Git.inspect(c, deep: true)
            if w.ignoredWorks > 0 { return .blocked("Folders Git ignores hold \(w.ignoredWorks) media or document files") }
            if w.hasUnsavedWork { return .blocked("It has work that isn't saved in Git") }
            return w.locked ? .blocked("It's locked in Git") : .ready
        }
    }

    private static func containsRepository(_ n: StorageNode) -> Bool {
        // Package managers keep their own clones inside build output. Those download again.
        n.isRepository || n.children.contains { !["SourcePackages", "checkouts", "repositories", "node_modules", "Pods"].contains($0.name) && containsRepository($0) }
    }

    public func perform(_ item: CleanupItem) async -> JournalEntry {
        let place: String = switch item.method {
        case .trash(let p): p
        case .removeWorktree(let c): c.root
        case .deleteDevice, .deleteRuntime: item.id
        }
        var e = JournalEntry(title: item.title, kind: item.kind.title, location: place, bytes: item.recoverable, outcome: .removed)
        if case .blocked(let why) = await check(item) {
            e.outcome = .skipped; e.note = why
        } else {
            do {
                switch item.method {
                case .trash(let p): e.trashedTo = try trash(URL(fileURLWithPath: p))?.path; e.outcome = .trashed
                case .deleteDevice(let u): try Self.expect(try await Simulators.simctl(["delete", u], timeout: 180))
                case .deleteRuntime(let id, _): try Self.expect(try await Simulators.simctl(["runtime", "delete", id], timeout: 180))
                // No --force: Git itself refuses if anything appeared since the check.
                case .removeWorktree(let c): try Self.expect(try await Git.run(c.mainRoot, ["worktree", "remove", c.root], timeout: 180))
                }
            } catch { e.outcome = .failed; e.note = (error as? ToolFailure)?.message ?? error.localizedDescription }
        }
        try? journal.append(e)
        return e
    }

    struct ToolFailure: Error { let message: String }
    static func expect(_ r: ShellResult) throws { if r.status != 0 { throw ToolFailure(message: r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) } }

    /// Puts a trashed item back where it was, if nothing has taken its place.
    public func restore(_ entry: JournalEntry) throws {
        guard entry.outcome == .trashed, let from = entry.trashedTo, let to = entry.location else { throw ToolFailure(message: "This can't be put back") }
        try FileManager.default.moveItem(atPath: from, toPath: to)
        try? journal.append(JournalEntry(title: entry.title, kind: entry.kind, location: to, bytes: entry.bytes, outcome: .restored))
    }

    /// Asks a process to quit. Never forces it, and never signals a pid that has been reused.
    public func stop(_ p: Proc) async -> JournalEntry {
        var e = JournalEntry(title: p.displayCommand, kind: "Process", location: p.cwd, bytes: 0, outcome: .stopped)
        var b = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let same = proc_pidinfo(p.pid, PROC_PIDTBSDINFO, 0, &b, size) == size && b.pbi_start_tvsec * 1_000_000 + b.pbi_start_tvusec == p.key.start && b.pbi_uid == getuid()
        if !same { e.outcome = .skipped; e.note = "It had already ended" }
        else if kill(p.pid, SIGTERM) != 0 { e.outcome = .failed; e.note = String(cString: strerror(errno)) }
        else {
            for _ in 0..<30 where kill(p.pid, 0) == 0 { try? await Task.sleep(for: .milliseconds(100)) }
            if kill(p.pid, 0) == 0 { e.outcome = .failed; e.note = "It was asked to quit but is still running" }
        }
        try? journal.append(e)
        return e
    }

    public func shutDown(_ d: SimulatorDevice) async -> JournalEntry {
        var e = JournalEntry(title: d.name, kind: "Simulator", location: d.udid, bytes: 0, outcome: .shutDown)
        do { try Self.expect(try await Simulators.simctl(["shutdown", d.udid], timeout: 120)) } catch { e.outcome = .failed; e.note = (error as? ToolFailure)?.message ?? "\(error)" }
        try? journal.append(e)
        return e
    }
}
