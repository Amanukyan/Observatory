import CoreGraphics
import Foundation
import Testing
@testable import ObservatoryCore

private func node(_ path: String, _ bytes: Int64 = 1_000_000_000, artifact: ArtifactKind? = nil, works: Int = 0, age: TimeInterval = 30 * 86_400, _ children: [StorageNode] = []) -> StorageNode {
    var n = StorageNode(path: path, name: (path as NSString).lastPathComponent)
    n.measure.allocated = bytes; n.measure.recoverable = bytes; n.measure.works = works; n.measure.newest = Date(timeIntervalSinceNow: -age); n.artifact = artifact; n.children = children
    return n
}
private func node(_ path: String, _ children: [StorageNode]) -> StorageNode { node(path, 1_000_000_000, children) }
private func snapshot(_ c: StorageCategory, _ title: String, _ n: StorageNode) -> StorageSnapshot {
    var s = StorageSnapshot(); s.branches = [StorageBranch(root: StorageRoot(c, n.path, title), node: n, measuredAt: Date())]; return s
}
private func device(_ name: String, booted: Bool, runtime: String = "R.iOS-27-2", used: TimeInterval = 90 * 86_400) -> SimulatorDevice {
    SimulatorDevice(udid: name, name: name, runtimeID: runtime, typeID: "iPhone-17", available: true, lastUsed: Date(timeIntervalSinceNow: -used), dataSize: 2_000_000_000, booted: booted)
}
private func plan(_ s: StorageSnapshot = StorageSnapshot(), sessions: [AgentSession] = [], devices: [SimulatorDevice] = [], runtimes: [SimulatorRuntime] = [], worktrees: [WorktreeReport] = []) -> [String: CleanupItem] {
    Dictionary(uniqueKeysWithValues: CleanupPlanner.plan(.init(storage: s, sessions: sessions, devices: devices, runtimes: runtimes, worktrees: worktrees)).map { ($0.id, $0) })
}

@Suite struct Classification {
    @Test func buildFoldersThatAreNotBuildOutputAreNeverOffered() {
        let p = plan(snapshot(.projects, "Desktop", node("/p", [node("/p/build", 67_000_000_000, works: 845), node("/p/dd", artifact: .derivedData), node("/p/films", artifact: .derivedData, works: 3), node("/p/hot", artifact: .swiftBuild, age: 60)])))
        #expect(p["/p/build"] == nil)
        #expect(p["/p/dd"]?.safety == .regenerable)
        #expect(p["/p/films"]?.safety == .valuable)
        #expect(p["/p/hot"]?.safety == .protected)
    }
    @Test func artifactsAreNamedAfterTheProjectTheySitIn() {
        var repo = node("/p/App", [node("/p/App/dd", artifact: .derivedData), node("/p/App/sub/dd", artifact: .derivedData)]), tree = node("/p/w/feature", [node("/p/w/feature/dd", artifact: .derivedData)])
        repo.isRepository = true; tree.isRepository = true
        let w = WorktreeReport(checkout: Checkout(root: "/p/w/feature", mainRoot: "/p/App", branch: "feature")), p = plan(snapshot(.projects, "Desktop", node("/p", [repo, tree])), worktrees: [w])
        #expect(p["/p/App/dd"]?.owner == "App" && p["/p/App/dd"]?.title == "dd")
        #expect(p["/p/App/sub/dd"]?.title == "sub/dd")
        #expect(p["/p/w/feature/dd"]?.owner == "App", "a worktree belongs to its main project")
    }
    @Test func rowsThatReadTheSameShowMoreOfTheirPaths() {
        var repo = node("/p/App", [node("/p/App/a/Kit/.build", artifact: .swiftBuild), node("/p/App/b/Kit/.build", artifact: .swiftBuild), node("/p/App/Solo/.build", artifact: .swiftBuild)]); repo.isRepository = true
        #expect(Set(plan(snapshot(.projects, "Desktop", node("/p", [repo]))).values.map(\.title)) == ["a/Kit/.build", "b/Kit/.build", "Solo/.build"])
    }
    @Test func toolFoldersAreNotSearchedForArtifacts() {
        #expect(plan(snapshot(.agents, "Claude Code", node("/c", [node("/c/plugins/x/node_modules", artifact: .nodeModules)]))).isEmpty)
    }
    @Test func scratchOfAnOpenSessionIsProtected() {
        let live = UUID().uuidString.lowercased(), old = UUID().uuidString.lowercased(), films = UUID().uuidString.lowercased(), g = "/private/tmp/claude-501/-Users-a-App/"
        let s = snapshot(.scratch, "Temporary folder", node("/private/tmp", [node("/private/tmp/claude-501", [node(String(g.dropLast()), [
            node(g + live, [node(g + live + "/dd", artifact: .derivedData)]), node(g + old), node(g + films, works: 4)])])]))
        let p = plan(s, sessions: [AgentSession(id: live, provider: "claude", title: "Now", state: .idle)])
        #expect(p[g + live]?.safety == .protected)
        #expect(p[g + live + "/dd"]?.safety == .protected)
        #expect(p[g + old]?.safety == .review)
        #expect(p[g + films]?.safety == .valuable)
    }
    @Test func scratchThatMayBelongToAnOpenSessionIsProtected() throws {
        let box = try Sandbox(); try box.file("claude-501/s/170000000001/f")
        let mine = box.path + "/claude-501/s/170000000001", other = "/private/tmp/claude-501/s/170000000002", none = "/private/tmp/claude-501/s/170000000003"
        let s = snapshot(.scratch, "Temporary folder", node("/private/tmp", [node("/private/tmp/claude-501", [node("/private/tmp/claude-501/s", [node(mine), node(other), node(none)])])]))
        let open = AgentSession(id: "a", provider: "claude", title: "Now", state: .idle, startedAt: Date(timeIntervalSinceNow: -3600))
        let p = Dictionary(uniqueKeysWithValues: CleanupPlanner.plan(.init(storage: s, sessions: [open], devices: [], runtimes: [], worktrees: [], scratchOwners: ["170000000002": "a"])).map { ($0.id, $0) })
        #expect(p[mine]?.safety == .protected, "made while the session was open")
        #expect(p[other]?.safety == .protected, "mentioned by the session")
        #expect(p[none]?.safety == .review)
    }
    @Test func runningSimulatorsProtectThemselvesAndTheirRuntime() {
        func rt(_ v: String) -> SimulatorRuntime { SimulatorRuntime(id: v, runtimeID: "R." + v, version: "", build: "", size: 8_000_000_000, deletable: true, lastUsed: nil) }
        let p = plan(devices: [device("on", booted: true), device("off", booted: false), device("recent", booted: false, used: 3600)], runtimes: [rt("iOS-27-2"), rt("iOS-18-1")])
        #expect(p["on"]?.safety == .protected && p["recent"]?.safety == .protected && p["off"]?.safety == .review)
        #expect(p["iOS-27-2"]?.safety == .protected)
        #expect(p["iOS-18-1"]?.safety == .review)
    }
    @Test func worktreesAreNeverCalledSafe() {
        var clean = WorktreeReport(checkout: Checkout(root: "/w/a", mainRoot: "/w/app", branch: "a")), dirty = WorktreeReport(checkout: Checkout(root: "/w/b", mainRoot: "/w/app", branch: "b")), open = clean
        dirty.untracked = 1; clean.localOnlyCommits = 2; open.checkout = Checkout(root: "/w/c", mainRoot: "/w/app", branch: "c")
        let p = plan(sessions: [AgentSession(id: "s", provider: "claude", title: "T", checkout: open.checkout, state: .idle)], worktrees: [clean, dirty, open])
        #expect(p["/w/a"]?.safety == .review && p["/w/b"]?.safety == .protected && p["/w/c"]?.safety == .protected)
    }
    @Test func nestedChoicesCountOnce() {
        let p = plan(snapshot(.projects, "Desktop", node("/p", [node("/p/a", artifact: .derivedData)]))).values.first!
        var inner = p; inner.location = "/p/a/b/c"
        #expect(CleanupPlanner.withoutNested([p, inner]).count == 1)
    }
}

@Suite struct Reading {
    @Test func onlyCommandsAimedAtASimulatorCount() {
        let a = "AAAAAAAA-0000-4000-8000-000000000001", b = "BBBBBBBB-0000-4000-8000-000000000002", c = "CCCCCCCC-0000-4000-8000-000000000003", d = "DDDDDDDD-0000-4000-8000-000000000004"
        let ran = "{\"message\":{\"content\":[{\"type\":\"tool_use\",\"input\":", back = "{\"message\":{\"content\":[{\"type\":\"tool_result\",\"content\":"
        let text = """
        \(ran){"command":"xcrun simctl boot \(b) && xcrun simctl launch \\\"\(b)\\\" com.x -destination 'id=\(b)' SIM=\\\"\(c)\\\"; ls /private/tmp/claude-501/s/170000000000/x /s/12/; simctl shutdown \(a); echo \(a)"}
        \(ran){"action":"tap","udid":"\(d)"}
        \(back)"Some Phone (\(a)) (Booted) id=\(a) simctl boot \(a) /private/tmp/claude-501/s/999999999999"

        """
        var f = TranscriptReader.Findings()
        TranscriptReader.scan(Data(text.utf8), into: &f)
        #expect(f.simulators == [b: 3, c: 1, d: 1])
        #expect(f.scratch == ["170000000000": 1])
    }
    @Test func guardedFoldersStayClosedUntilAllowed() async throws {
        let box = try Sandbox(); try box.file("Desktop/App/.git/HEAD", bytes: 0); try box.file("code/Lib/.git/HEAD", bytes: 0)
        let c = Checkouts(home: box.path), shut = box.path + "/Desktop/App", open = box.path + "/code/Lib"
        #expect(c.lookup(open) == nil, "the first answer never waits")
        _ = c.lookup(shut)
        try await Task.sleep(for: .milliseconds(300))
        #expect(c.lookup(open)?.projectName == "Lib")
        #expect(c.lookup(shut) == nil)
        c.allowGuarded(true); _ = c.lookup(shut)
        try await Task.sleep(for: .milliseconds(300))
        #expect(c.lookup(shut)?.projectName == "App")
    }
    @Test(arguments: [16, 100, 1_000_000]) func transcriptsAreReadOnceAndThenOnlyWhatIsNew(piece: Int) async throws {
        let box = try Sandbox(), u = "AAAAAAAA-0000-4000-8000-000000000001", line = "\"type\":\"tool_use\" simctl boot \(u)\n"
        let s = AgentSession(id: "s", provider: "claude", title: "", cwd: "/a/b", state: .idle, configDir: box.path), t = try #require(s.transcript)
        #expect(t == box.path + "/projects/-a-b/s.jsonl")
        try box.file("projects/-a-b/s.jsonl", bytes: 0)
        let r = TranscriptReader(piece: piece)
        try Data((line + "simctl boot AAAAAAAA-0000").utf8).write(to: URL(fileURLWithPath: t))
        #expect(await r.read([s])["s"]?.simulators == [u: 1])
        try Data((line + line + line).utf8).write(to: URL(fileURLWithPath: t))
        #expect(await r.read([s])["s"]?.simulators == [u: 3])
        #expect(await r.read([s])["s"]?.simulators == [u: 3])
    }
    @Test func aBusyAppIsReportedOnlyWhenItWasBusyAllAlong() {
        func sim(_ seconds: Double) -> SimulatorDevice {
            var p = Proc(key: ProcKey(pid: 9, start: UInt64(Date(timeIntervalSinceNow: -36_000).timeIntervalSince1970 * 1_000_000)), ppid: 1, uid: 501, name: "Game", path: "", args: [], marker: nil, family: .simulators)
            p.cpu = 60; p.cpuSeconds = seconds
            var d = device("on", booted: true); d.apps = [p]; d.cpu = 60; return d
        }
        func ids(_ s: Double) -> [String] { Analyst.insights(system: SystemSnapshot(), table: ProcessTable(date: Date(), procs: []), sessions: [], simulators: [sim(s)], reclaimable: nil).map(\.id) }
        #expect(ids(20_000) == ["spinning"])
        #expect(ids(60).isEmpty)
    }
    @Test func sizesStayShort() {
        #expect(Bytes.disk(184_190_000_000).filter(\.isNumber) == "184")
        #expect(Bytes.disk(6_510_000_000).filter(\.isNumber) == "65")
        #expect(Bytes.memory(1_057_000_000).filter(\.isNumber) == "1", "just under a gigabyte reads as one, not as 1008 MB")
    }
    @Test func verdictNamesTheLargestUserWithoutBlame() {
        var s = SystemSnapshot(); s.pressure = .warning; s.diskTotal = 1000_000_000_000; s.diskFree = 300_000_000_000
        let v = Analyst.verdict(s, [FamilyUsage(family: .browsers, memory: 9_000_000_000), FamilyUsage(family: .simulators, memory: 20_000_000_000)], bootedSimulators: 9)
        #expect(v.level == .strained && v.headline == "Memory is tight.")
        #expect(v.detail.hasPrefix("Nine running simulators are the largest user of memory"))
        s.pressure = .normal
        #expect(Analyst.verdict(s, [], bootedSimulators: 0).level == .calm)
    }
    @Test func treemapFillsItsSpaceExactly() {
        let r = CGRect(x: 0, y: 0, width: 600, height: 300), values = [60.0, 25, 9, 4, 1, 1], out = Squarify.layout(values, in: r)
        for (v, o) in zip(values, out) { #expect(abs(Double(o.width * o.height) - v * 1800) < 0.01); #expect(r.insetBy(dx: -0.01, dy: -0.01).contains(o)) }
    }
    @Test func familiesComeFromWhereAProcessLives() {
        #expect(ProcessSampler.family(name: "Lighthouse", path: "/Users/a/Library/Developer/CoreSimulator/Devices/X/data/Lighthouse") == .simulators)
        #expect(ProcessSampler.family(name: "swift-frontend", path: "/Applications/Xcode.app/Contents/x/swift-frontend") == .builds)
        #expect(ProcessSampler.family(name: "Google Chrome Helper", path: "/Applications/Google Chrome.app/x") == .browsers)
        #expect(ProcessSampler.family(name: "fseventsd", path: "/System/Library/x/fseventsd") == .system)
    }
}
