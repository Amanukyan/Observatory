import Darwin
import Foundation
import Testing
@testable import ObservatoryCore

/// A disposable folder. realpath, because /var is a link on macOS and the guard rejects links.
final class Sandbox {
    let path: String
    init() throws {
        let p = FileManager.default.temporaryDirectory.appending(path: "observatory-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        let r = realpath(p, nil)!; defer { free(r) }
        path = String(cString: r)
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }
    @discardableResult func file(_ rel: String, bytes: Int = 200_000, age: TimeInterval = 7200) throws -> String {
        let p = path + "/" + rel
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var d = Data(count: bytes)
        d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) }
        try d.write(to: URL(fileURLWithPath: p))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: p)
        return p
    }
    func git(_ dir: String, _ args: String...) throws {
        let r = try Shell.runSync("/usr/bin/git", ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + args)
        #expect(r.status == 0, "\(args): \(r.stderr)")
    }
    var engine: CleanupEngine {
        let bin = path + "/trash"
        try? FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        return CleanupEngine(pathGuard: PathGuard(roots: [path + "/root"], home: path + "/home"), journal: Journal(file: URL(fileURLWithPath: path + "/journal.jsonl"))) { u in
            let to = URL(fileURLWithPath: bin).appending(path: u.lastPathComponent)
            try FileManager.default.moveItem(at: u, to: to); return to
        }
    }
    func item(_ rel: String, safety: Safety = .regenerable) -> CleanupItem {
        CleanupItem(id: rel, kind: .buildOutput, title: rel, allocated: 1, recoverable: 1, regenerable: true, consequence: "", safety: safety, method: .trash(path + "/" + rel))
    }
    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: path + "/" + rel) }
}

@Suite struct DiskMeasurement {
    @Test func clonesAreOnlyRecoverableTogether() throws {
        let s = try Sandbox()
        let a = try s.file("root/one/a", bytes: 4_000_000)
        try FileManager.default.createDirectory(atPath: s.path + "/root/two", withIntermediateDirectories: true)
        #expect(clonefile(a, s.path + "/root/two/b", 0) == 0)
        let one = try DiskScanner().scan(s.path + "/root/one").measure, both = try DiskScanner().scan(s.path + "/root").measure
        #expect(one.allocated >= 4_000_000)
        #expect(one.recoverable < 100_000, "a clone elsewhere keeps the blocks alive")
        #expect(both.recoverable >= 4_000_000, "removing every clone frees them")
        #expect(both.recoverable < 4_200_000, "and frees them once")
    }
    @Test func hardLinksCountOnce() throws {
        let s = try Sandbox()
        let a = try s.file("root/one/a", bytes: 4_000_000)
        try FileManager.default.createDirectory(atPath: s.path + "/root/two", withIntermediateDirectories: true)
        #expect(link(a, s.path + "/root/two/b") == 0)
        let one = try DiskScanner().scan(s.path + "/root/one").measure, both = try DiskScanner().scan(s.path + "/root").measure
        #expect(one.recoverable == 0)
        #expect(both.allocated < 4_200_000)
        #expect(both.recoverable >= 4_000_000 && both.recoverable < 4_200_000)
    }
    @Test func linksAreNotFollowed() throws {
        let s = try Sandbox()
        try s.file("outside/big", bytes: 3_000_000)
        try s.file("root/small", bytes: 1000)
        #expect(symlink(s.path + "/outside", s.path + "/root/link") == 0)
        #expect(try DiskScanner().scan(s.path + "/root").measure.allocated < 100_000)
    }
    @Test func aFolderCalledBuildIsNotEnough() throws {
        let s = try Sandbox()
        try s.file("root/build/film.mp4", bytes: 2_000_000)
        try s.file("root/dd/Build/Products/x.o", bytes: 2_000_000)
        try s.file("root/dd/ModuleCache.noindex/m", bytes: 2_000_000)
        try s.file("root/mixed/Build/x.o", bytes: 2_000_000)
        try s.file("root/mixed/ModuleCache.noindex/m", bytes: 2_000_000)
        try s.file("root/mixed/My notes/n.txt", bytes: 2_000_000)
        let n = try DiskScanner().scan(s.path + "/root")
        let kinds = Dictionary(uniqueKeysWithValues: n.children.map { ($0.name, $0.artifact) })
        #expect(kinds["dd"] == .derivedData)
        #expect(kinds["build"] == nil)
        #expect(kinds["mixed"] == nil, "an unexpected folder inside means it isn't only build output")
        #expect(n.measure.works == 1)
    }
}

@Suite struct Guarding {
    @Test func refusesEverythingOutsideItsRoots() throws {
        let s = try Sandbox()
        try s.file("root/ok/f"); try s.file("other/f"); try s.file("home/.claude/projects/c.jsonl"); try s.file("root/repo/.git/HEAD")
        #expect(symlink(s.path + "/other", s.path + "/root/link") == 0)
        let g = PathGuard(roots: [s.path + "/root", s.path + "/home"], home: s.path + "/home")
        #expect(g.refusal(s.path + "/root/ok") == nil)
        #expect(g.refusal(s.path + "/other") != nil)
        #expect(g.refusal(s.path + "/root") != nil, "a root itself is never removable")
        #expect(g.refusal(s.path + "/root/link") != nil)
        #expect(g.refusal(s.path + "/root/link/f") != nil)
        #expect(g.refusal(s.path + "/root/ok/../../other") != nil)
        #expect(g.refusal(s.path + "/root/repo") != nil)
        #expect(g.refusal(s.path + "/home/.claude/projects") != nil)
        #expect(g.refusal(s.path + "/home/.claude") != nil, "a parent of protected data is protected")
    }
    @Test func trashesRecordsAndRestores() async throws {
        let s = try Sandbox()
        try s.file("root/dd/Build/x")
        let e = await s.engine.perform(s.item("root/dd"))
        #expect(e.outcome == .trashed)
        #expect(!s.exists("root/dd") && s.exists("trash/dd/Build/x"))
        try s.engine.restore(e)
        #expect(s.exists("root/dd/Build/x"))
        #expect(Journal(file: URL(fileURLWithPath: s.path + "/journal.jsonl")).entries().map(\.outcome) == [.restored, .trashed])
    }
    @Test func leavesAloneWhatIsProtectedRecentOrTracked() async throws {
        let s = try Sandbox()
        try s.file("root/a/f"); try s.file("root/new/f", age: 5); try s.file("root/film/f.mp4"); try s.file("root/repo/lib/f"); try s.file("root/nest/src/repo/f")
        try s.git(s.path + "/root/repo", "init", "-q"); try s.git(s.path + "/root/repo", "add", "."); try s.git(s.path + "/root/repo", "commit", "-qm", "x")
        try s.git(s.path + "/root/nest/src/repo", "init", "-q")
        for (rel, safety) in [("root/a", Safety.protected), ("root/new", .regenerable), ("root/film", .regenerable), ("root/repo/lib", .regenerable), ("root/nest", .review)] {
            let e = await s.engine.perform(s.item(rel, safety: safety))
            #expect(e.outcome == .skipped, "\(rel): \(e.note ?? "")")
            #expect(s.exists(rel))
        }
    }
    @Test func leavesAloneWhatAProcessIsUsing() async throws {
        let s = try Sandbox()
        try s.file("root/dd/f")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["30"]; p.currentDirectoryURL = URL(fileURLWithPath: s.path + "/root/dd")
        try p.run(); defer { p.terminate() }
        #expect(await s.engine.check(s.item("root/dd")) == .blocked("sleep is using it"))
    }
}

@Suite struct Worktrees {
    private func repo() throws -> Sandbox {
        let s = try Sandbox(), r = s.path + "/root/app"
        try s.file("root/app/a.txt"); try s.git(r, "init", "-q", "-b", "main"); try s.git(r, "add", "."); try s.git(r, "commit", "-qm", "one")
        try s.git(r, "worktree", "add", "-q", "-b", "feat", s.path + "/root/wt")
        return s
    }
    private func item(_ s: Sandbox) -> CleanupItem {
        var i = s.item("root/wt", safety: .review); i.method = .removeWorktree(Git.checkout(containing: s.path + "/root/wt")!); return i
    }
    @Test func removesACleanOneAndKeepsItsBranch() async throws {
        let s = try repo(), c = try #require(Git.checkout(containing: s.path + "/root/wt"))
        #expect(c.isWorktree && c.branch == "feat" && c.projectName == "app")
        #expect(await s.engine.perform(item(s)).outcome == .removed)
        #expect(!s.exists("root/wt"))
        try s.git(s.path + "/root/app", "rev-parse", "--verify", "feat")
    }
    @Test(arguments: ["untracked", "modified", "env", "stranded", "locked"]) func keepsOneWithWork(_ kind: String) async throws {
        let s = try repo(), wt = s.path + "/root/wt"
        switch kind {
        case "untracked": try s.file("root/wt/idea.md")
        case "modified": try s.file("root/wt/a.txt", bytes: 10)
        case "env": try s.file("root/wt/.gitignore", bytes: 0); try Data(".env\n".utf8).write(to: URL(fileURLWithPath: wt + "/.gitignore")); try s.git(wt, "add", "."); try s.git(wt, "commit", "-qm", "i"); try s.file("root/wt/.env", bytes: 20)
        case "stranded": try s.git(wt, "checkout", "-q", "--detach"); try s.file("root/wt/b"); try s.git(wt, "add", "."); try s.git(wt, "commit", "-qm", "lost")
        default: try s.git(s.path + "/root/app", "worktree", "lock", wt)
        }
        let w = await Git.inspect(try #require(Git.checkout(containing: wt)))
        #expect(w.hasUnsavedWork || w.locked)
        #expect(await s.engine.perform(item(s)).outcome == .skipped)
        #expect(s.exists("root/wt"))
    }
}

@Suite struct IgnoredFolders {
    /// Git removes ignored files with a worktree and reports nothing, so films in an ignored folder have to stop it.
    @Test(arguments: [("out/film.mp4", true), ("out/cache.bin", false), ("node_modules/x/logo.png", false)]) func worktreeRemovalLooksInside(_ file: String, _ keeps: Bool) async throws {
        let s = try Sandbox(), r = s.path + "/root/app"
        try s.file("root/app/.gitignore", bytes: 0); try Data("out/\nnode_modules/\n".utf8).write(to: URL(fileURLWithPath: r + "/.gitignore"))
        try s.git(r, "init", "-q", "-b", "main"); try s.git(r, "add", "."); try s.git(r, "commit", "-qm", "one"); try s.git(r, "worktree", "add", "-q", "-b", "feat", s.path + "/root/wt")
        try s.file("root/wt/" + file)
        let c = try #require(Git.checkout(containing: s.path + "/root/wt")), shallow = await Git.inspect(c)
        #expect(!shallow.hasUnsavedWork && shallow.ignored == [file.split(separator: "/")[0] + "/"], "it is named even before the deep look")
        var i = s.item("root/wt", safety: .review); i.method = .removeWorktree(c)
        let e = await s.engine.perform(i)
        #expect(e.outcome == (keeps ? .skipped : .removed), "\(e.note ?? "")")
        #expect(s.exists("root/wt/" + file) == keeps)
    }
}

@Suite struct Stopping {
    private func start(_ script: String) throws -> Process {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", script]; p.standardOutput = FileHandle.nullDevice; try p.run(); return p
    }
    private func seen(_ p: Process) throws -> Proc { try #require(ProcessSampler(markers: [:]).sample()[p.processIdentifier]) }
    @Test func asksPolitelyAndRecordsIt() async throws {
        let s = try Sandbox(), p = try start("sleep 30 & wait"); defer { p.terminate() }
        let e = await s.engine.stop(try seen(p))
        #expect(e.outcome == .stopped)
        #expect(!p.isRunning)
        #expect(Journal(file: URL(fileURLWithPath: s.path + "/journal.jsonl")).entries().map(\.outcome) == [.stopped])
    }
    @Test func neverForcesOneThatRefuses() async throws {
        let s = try Sandbox(), p = try start("trap '' TERM; while :; do sleep 0.2; done"); defer { kill(p.processIdentifier, SIGKILL) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await s.engine.stop(try seen(p)).outcome == .failed)
        #expect(p.isRunning)
    }
    @Test func leavesAReusedPidAlone() async throws {
        let s = try Sandbox(), p = try start("sleep 30 & wait"); defer { p.terminate() }
        let now = try seen(p), earlier = Proc(key: ProcKey(pid: now.pid, start: now.key.start - 1), ppid: 1, uid: now.uid, name: "old", path: "", args: [], marker: nil, family: .apps)
        #expect(await s.engine.stop(earlier).outcome == .skipped)
        #expect(p.isRunning)
    }
}

@Suite struct Attribution {
    @Test func orphanKeepsItsSessionAndSecretsStayBehind() async throws {
        // macOS hides the environment of its own tools, so run a copy signed like any developer's.
        let s = try Sandbox(), tool = s.path + "/sleeper", id = UUID().uuidString.lowercased(), p = Process()
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: tool)
        #expect(try Shell.runSync("/usr/bin/codesign", ["-f", "-s", "-", tool]).status == 0)
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = ["20"]
        p.environment = ["CLAUDE_CODE_SESSION_ID": id, "CLAUDE_CODE_MESSAGING_TOKEN": "do-not-read"]
        try p.run(); defer { p.terminate() }
        let t = ProcessSampler(markers: AgentObserver.markers(for: [ClaudeProvider()])).sample()
        let proc = try #require(t[p.processIdentifier])
        #expect(!"\(proc)".contains("do-not-read"))
        #expect(proc.marker == SessionMarker(provider: "claude", sessionID: id))
    }
    @Test func nearestLivingAgentWinsOverAnInheritedMarker() {
        func proc(_ pid: pid_t, _ ppid: pid_t, _ name: String, marker: String? = nil) -> Proc {
            Proc(key: ProcKey(pid: pid, start: 1), ppid: ppid, uid: 501, name: name, path: "/x/" + name, args: [name], marker: marker.map { SessionMarker(provider: "fake", sessionID: $0) }, family: .agents)
        }
        struct Fake: AgentProvider {
            let id = "fake", name = "Fake", markerKey: String? = "FAKE"
            func liveSessions(in t: ProcessTable) -> [AgentSession] { [AgentSession(id: "live", provider: id, title: "Live", state: .working, root: t[10]!.key)] }
            func endedSession(id: String) -> AgentSession { AgentSession(id: id, provider: self.id, title: "Old", state: .ended) }
        }
        let t = ProcessTable(date: Date(), procs: [proc(10, 1, "agent"), proc(11, 10, "node", marker: "old"), proc(12, 1, "python", marker: "old"), proc(13, 1, "python", marker: "live")])
        let s = AgentObserver(providers: [Fake()]).observe(t)
        #expect(s.first { $0.id == "live" }?.members.map(\.proc.pid).sorted() == [10, 11, 13])
        #expect(s.first { $0.id == "old" }?.leftovers.map(\.proc.pid) == [12])
    }
    @Test func credentialsAreMaskedInCommands() {
        #expect(!Redactor.mask("serve --token=abc123 --port 80").contains("abc123"))
        #expect(Redactor.mask("serve --token=abc123 --port 80").contains("--port 80"))
    }
}

@Suite struct RunningTools {
    @Test func bothOutputsAreReadInFull() throws {
        let r = try Shell.runSync("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' a; head -c 300000 /dev/zero | tr '\\0' b >&2; exit 3"])
        #expect(r.status == 3 && r.stdout.count == 300_000 && r.stderr.count == 300_000)
    }
    @Test func aHelperLeftBehindDoesNotHoldItUp() throws {
        let from = Date(), r = try Shell.runSync("/bin/sh", ["-c", "sleep 20 & echo done"])
        #expect(r.stdout == "done\n" && -from.timeIntervalSinceNow < 15)
    }
    @Test func aToolThatHangsIsGivenUp() {
        #expect(throws: ShellError.self) { try Shell.runSync("/bin/sleep", ["20"], timeout: 0.5) }
    }
    /// More callers than the machine has cores, all waiting at once. They write and exit just as the reader's quarter-second wait ends, leaving a helper with the pipe.
    @Test func manyAtOnceLoseNothing() async throws {
        try await withThrowingTaskGroup(of: String.self) { g in
            for i in 0..<60 { g.addTask { try Shell.runSync("/bin/sh", ["-c", "sleep 0.\(230 + i % 30); sleep 3 & echo \(i)"]).stdout } }
            var seen: Set<String> = []
            for try await s in g { seen.insert(s) }
            #expect(seen == Set((0..<60).map { "\($0)\n" }))
        }
    }
}
