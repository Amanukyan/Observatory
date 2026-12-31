import AppKit
import ObservatoryCore
import Observation
import SwiftUI

/// Processes with the same name, folded together so forty browser helpers read as one line.
struct ProcGroup: Identifiable, Equatable, Sendable {
    let name: String
    var count = 0, cpu = 0.0, memory: UInt64 = 0, watts = 0.0, partial = false
    var id: String { name }

    static func fold(_ table: ProcessTable) -> [Family: [ProcGroup]] {
        var groups: [Family: [String: ProcGroup]] = [:]
        for p in table.procs {
            var g = groups[p.family]?[p.name] ?? ProcGroup(name: p.name)
            g.count += 1; g.cpu += p.cpu; g.memory += p.memory; g.watts += p.watts; g.partial = g.partial || !p.memoryIsFootprint
            groups[p.family, default: [:]][p.name] = g
        }
        return groups.mapValues { Array($0.values) }
    }
}

struct GlyphState: Equatable { var step = 0.0, level = Verdict().level }
struct HistoryPoint: Equatable, Sendable, Identifiable { let date: Date; let cpu: Double; let memory: Double; let swap: UInt64; var id: Date { date } }

/// Owns everything that samples, off the main actor.
actor Engine {
    struct Tick: Sendable { let system: SystemSnapshot; let table: ProcessTable; let usage: [FamilyUsage]; let groups: [Family: [ProcGroup]]; let sessions: [AgentSession]; let booted: Set<String> }
    private let providers: [any AgentProvider] = [ClaudeProvider(), CodexProvider()]
    private lazy var sampler = ProcessSampler(markers: AgentObserver.markers(for: providers))
    private lazy var observer = AgentObserver(providers: providers)
    private let system = SystemSampler()

    func glance() -> SystemSnapshot { system.sample() }
    func tick(watching: Bool) -> Tick {
        let table = sampler.sample(privilegedEvery: watching ? 20 : 300)
        let booted = Set(table.procs.filter { $0.name == "launchd_sim" }.flatMap { p in p.args.filter { $0.contains("/Devices/") } })
        return Tick(system: system.sample(), table: table, usage: FamilyUsage.summarize(table), groups: ProcGroup.fold(table), sessions: observer.observe(table), booted: booted)
    }
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()
    /// Shows an invented Mac. Nothing real is read, and no action does anything.
    static let isDemo = CommandLine.arguments.contains("--demo")

    private(set) var system = SystemSnapshot()
    /// What the menu bar ring shows. It changes rarely, so the ring is redrawn rarely.
    private(set) var glyph = GlyphState()
    private(set) var verdict = Verdict()
    private(set) var usage: [FamilyUsage] = []
    private(set) var groups: [Family: [ProcGroup]] = [:]
    private(set) var sessions: [AgentSession] = []
    private(set) var insights: [Insight] = []
    private(set) var history: [HistoryPoint] = []
    private(set) var devices: [SimulatorDevice] = []
    private(set) var runtimes: [SimulatorRuntime] = []
    private(set) var links: [String: [SimulatorLink]] = [:]
    private(set) var storage: StorageSnapshot?
    private(set) var worktrees: [WorktreeReport] = []
    private(set) var cleanup: [CleanupItem] = []
    private(set) var reclaimable: Int64 = 0
    private(set) var journal: [JournalEntry] = []
    private(set) var survey: SurveyState?
    private(set) var stopping: Set<String> = []
    /// Until this is on, nothing under Desktop, Documents or Downloads is opened, so macOS has nothing to ask about.
    private(set) var mayLookInside = UserDefaults.standard.bool(forKey: "mayLookInside")
    var place = Place.overview
    var selectedSession: String?
    var reviewing: Review?
    var notice: String?

    struct SurveyState: Equatable { var files = 0, done = 0, total = 0 }
    struct Review: Identifiable { let id = UUID(); let items: [CleanupItem] }
    enum Place: String, CaseIterable, Identifiable { case overview, sessions, simulators, storage, cleanup; var id: String { rawValue } }

    @ObservationIgnored private let engine = Engine()
    @ObservationIgnored private var table: ProcessTable?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var surveyTask: Task<Void, Never>?
    @ObservationIgnored private var bootedSeen: Set<String>?
    @ObservationIgnored private var transcriptsAt = Date.distantPast
    @ObservationIgnored private var scratchOwners: [String: String] = [:]
    @ObservationIgnored private let transcripts = TranscriptReader()
    @ObservationIgnored private var watchers: Set<String> = []
    @ObservationIgnored private var planning: Task<Void, Never>?
    private let journalFile = Journal()

    var projectFolders: [String]? {
        get { UserDefaults.standard.stringArray(forKey: "projectFolders") }
        set { UserDefaults.standard.set(newValue, forKey: "projectFolders") }
    }
    var roots: [StorageRoot] { StorageRoot.standard(projectFolders: projectFolders) }
    var cleaner: CleanupEngine { CleanupEngine(pathGuard: PathGuard(roots: roots.filter { $0.category != .simulators }.map(\.path)), journal: journalFile) }
    var running: [SimulatorDevice] { devices.filter(\.booted) }

    // MARK: watching

    /// Fast while someone is looking, slow otherwise. That is most of what keeps the app light.
    func watch(_ who: String, _ on: Bool) {
        let was = watchers.isEmpty
        guard !Self.isDemo else { return }
        if on { watchers.insert(who) } else { watchers.remove(who) }
        if was != watchers.isEmpty { restart() }
    }

    func start() {
        if Self.isDemo { return show(Demo.make()) }
        Checkouts.shared.allowGuarded(mayLookInside)
        storage = StorageSnapshot.load()
        journal = journalFile.entries()
        restart()
        Task { await refreshSimulators(); await refreshWorktrees() }
    }

    private func show(_ d: Demo) {
        mayLookInside = true; journal = []
        table = d.table; system = d.system; usage = FamilyUsage.summarize(d.table); groups = ProcGroup.fold(d.table)
        sessions = d.sessions; devices = d.devices; runtimes = d.runtimes; storage = d.storage; worktrees = d.worktrees
        history = d.history.map { HistoryPoint(date: $0.date, cpu: $0.cpu, memory: $0.memory, swap: $0.swap) }
        cleanup = CleanupPlanner.plan(.init(storage: d.storage, sessions: d.sessions, devices: d.devices, runtimes: d.runtimes, worktrees: d.worktrees))
        reclaimable = Self.reclaimable(in: cleanup)
        verdict = Analyst.verdict(system, usage, bootedSimulators: running.count)
        insights = Analyst.insights(system: system, table: d.table, sessions: sessions, simulators: devices, reclaimable: reclaimable)
        refreshGlyph()
    }
    /// Every action passes here first.
    private func onlyADemo() -> Bool {
        if Self.isDemo { notice = "This is sample data, so nothing was done." }
        return Self.isDemo
    }
    private static func reclaimable(in items: [CleanupItem]) -> Int64 { CleanupPlanner.withoutNested(items.filter { $0.safety == .regenerable }).reduce(0) { $0 + $1.recoverable } }

    private func restart() {
        loop?.cancel()
        loop = Task { [weak self] in
            var beat = 0
            while !Task.isCancelled, let self {
                let looking = !watchers.isEmpty
                if looking || beat % 6 == 0 { await tick(looking) } else { record(await engine.glance()) }
                beat += 1
                try? await Task.sleep(for: looking ? .seconds(history.count < 2 ? 1 : 3) : .seconds(10), tolerance: looking ? .milliseconds(300) : .seconds(4))
            }
        }
    }

    func tick(_ looking: Bool = true) async {
        let t = await engine.tick(watching: looking)
        guard !Task.isCancelled else { return }
        table = t.table
        record(t.system)
        usage = t.usage
        groups = t.groups
        sessions = t.sessions
        if bootedSeen != t.booted { bootedSeen = t.booted; Task { await refreshSimulators() } }
        let overlaid = Simulators.overlay(devices, on: t.table)
        for (u, l) in Simulators.observedLinks(t.sessions) where links[u]?.contains(where: { $0.sessionID == l.sessionID && $0.confidence == .confirmed }) != true {
            links[u] = (links[u] ?? []).filter { $0.sessionID != l.sessionID } + [l]
        }
        devices = overlaid.map { var d = $0; d.links = links[d.udid] ?? []; return d }
        verdict = Analyst.verdict(system, usage, bootedSimulators: running.count)
        refreshGlyph()
        insights = Analyst.insights(system: system, table: t.table, sessions: sessions, simulators: devices, reclaimable: storage == nil ? nil : reclaimable)
        if looking, Date().timeIntervalSince(transcriptsAt) > 120 { transcriptsAt = Date(); readTranscripts() }
    }

    private func refreshGlyph() {
        let g = GlyphState(step: (system.memoryFraction * 20).rounded() / 20, level: verdict.level)
        if g != glyph { glyph = g }
    }

    private func record(_ s: SystemSnapshot) {
        system = s
        refreshGlyph()
        guard s.hasCPU else { return }
        history.append(HistoryPoint(date: s.date, cpu: s.cpu, memory: s.memoryFraction, swap: s.swapUsed))
        history.removeAll { s.date.timeIntervalSince($0.date) > 3600 }
    }

    private func readTranscripts() {
        let live = sessions.filter { $0.state != .ended }
        Task(priority: .utility) {
            let found = await transcripts.read(live)
            var owners: [String: String] = [:], strongest: [String: Int] = [:]
            for (id, f) in found {
                for (udid, n) in f.simulators where links[udid]?.contains(where: { $0.sessionID == id && $0.confidence == .confirmed }) != true {
                    let l = SimulatorLink(sessionID: id, confidence: .inferred, reason: "\(n) command\(n == 1 ? "" : "s") in its transcript \(n == 1 ? "was" : "were") aimed at this simulator")
                    links[udid] = (links[udid] ?? []).filter { $0.sessionID != id } + [l]
                }
                for (s, n) in f.scratch where n >= 3 && n > strongest[s, default: 0] { owners[s] = id; strongest[s] = n }
            }
            if owners != scratchOwners { scratchOwners = owners; replan() }
        }
    }

    // MARK: simulators, storage, worktrees

    func refreshSimulators() async {
        guard let d = try? await Simulators.devices() else { return }
        devices = table.map { Simulators.overlay(d, on: $0) } ?? d
        runtimes = (try? await Simulators.runtimes()) ?? runtimes
        replan()
    }

    /// Called from a button that says so, right before macOS asks.
    func lookInside() {
        guard !mayLookInside else { return }
        mayLookInside = true
        UserDefaults.standard.set(true, forKey: "mayLookInside")
        Checkouts.shared.allowGuarded(true)
        Task { await refreshWorktrees() }
    }

    func measureStorage() {
        guard survey == nil, !onlyADemo() else { return }
        lookInside()
        let roots = roots
        survey = SurveyState(total: roots.count)
        surveyTask = Task { [weak self] in
            await StorageSurvey.run(roots) { [weak self] n in Task { @MainActor [weak self] in self?.survey?.files += n } } onBranch: { [weak self] b in await self?.accept(b) }
            guard let self else { return }
            survey = nil
            try? storage?.save()
            await refreshWorktrees()
        }
    }
    func cancelSurvey() { surveyTask?.cancel(); survey = nil }

    private func accept(_ b: StorageBranch) {
        var s = storage ?? StorageSnapshot()
        s.branches.removeAll { $0.id == b.id }
        s.branches.append(b)
        storage = s
        survey?.done += 1
        replan()
    }

    func refreshWorktrees() async {
        let inside = mayLookInside
        let repos = Set((storage?.projects.map(\.path) ?? []) + sessions.compactMap { $0.checkout?.mainRoot }).filter { inside || !Checkouts.shared.isGuarded($0) }
        let found = await Task.detached(priority: .utility) {
            var out: [WorktreeReport] = []
            for r in repos.sorted() {
                let trees = await Git.worktrees(of: r).filter(\.isWorktree)
                await withTaskGroup(of: WorktreeReport.self) { g in
                    var it = trees.makeIterator()
                    for _ in 0..<3 { if let t = it.next() { g.addTask { await Git.inspect(t) } } }
                    for await w in g { out.append(w); if let t = it.next() { g.addTask { await Git.inspect(t) } } }
                }
            }
            return Dictionary(out.map { ($0.checkout.root, $0) }) { a, _ in a }.values.sorted { $0.checkout.root < $1.checkout.root }
        }.value
        worktrees = found
        replan()
    }

    private func replan() {
        let facts = CleanupPlanner.Context(storage: storage ?? StorageSnapshot(), sessions: sessions, devices: devices, runtimes: runtimes, worktrees: worktrees, scratchOwners: scratchOwners)
        planning?.cancel()
        planning = Task {
            let items = await Task.detached(priority: .utility) { CleanupPlanner.plan(facts) }.value
            guard !Task.isCancelled else { return }
            cleanup = items
            reclaimable = Self.reclaimable(in: items)
        }
    }

    // MARK: actions

    func consequence(of i: Insight) -> String {
        switch i.action {
        case .shutDownSimulators(let u): "Shuts down \(devices.filter { u.contains($0.udid) }.map(\.name).sorted().formatted()). Apps and data stay. " + (inUse(u) ?? "A session that uses \(u.count == 1 ? "it" : "one") would have to start it again.")
        case .stopProcesses: "Asks the process to quit. You can start it again from its project."
        case .show: ""
        }
    }

    func act(_ i: Insight) {
        switch i.action {
        case .shutDownSimulators(let ids): shutDown(ids)
        case .stopProcesses(let keys): stop(keys)
        case .show(let p): place = Place(rawValue: p.rawValue) ?? .overview; AppWindows.openMain()
        }
    }

    func shutDown(_ ids: [String]) {
        guard !onlyADemo() else { return }
        let targets = devices.filter { ids.contains($0.udid) && $0.booted }
        stopping.formUnion(ids)
        Task {
            for d in targets { report(await cleaner.shutDown(d)) }
            stopping.subtract(ids)
            await refreshSimulators()
            await tick()
        }
    }

    func stop(_ keys: [ProcKey]) {
        guard !onlyADemo(), let table else { return }
        let targets = table.procs.filter { keys.contains($0.key) }, ids = targets.map { "\($0.pid)" }
        stopping.formUnion(ids)
        Task {
            for p in targets { report(await cleaner.stop(p)) }
            stopping.subtract(ids)
            await tick()
        }
    }

    private func report(_ e: JournalEntry) {
        journal = journalFile.entries()
        if e.outcome == .failed || e.outcome == .skipped { notice = "\(e.title): \(e.note ?? "it didn't work")" }
    }

    /// The last look before the review shows an item as ready.
    func check(_ i: CleanupItem) async -> CleanupEngine.Check {
        if Self.isDemo { return i.safety == .protected ? .blocked(i.reasons.last ?? "It's protected") : .ready }
        return await cleaner.check(i)
    }

    func perform(_ items: [CleanupItem], each: (CleanupItem, JournalEntry) -> Void) async {
        guard !Self.isDemo else { return }
        planning?.cancel()
        for i in items {
            let e = await cleaner.perform(i)
            if e.outcome == .trashed || e.outcome == .removed {
                cleanup.removeAll { $0.id == i.id }
                worktrees.removeAll { $0.checkout.root == i.id }
            }
            each(i, e)
        }
        journal = journalFile.entries()
        reclaimable = Self.reclaimable(in: cleanup)
        await refreshSimulators()
    }

    func putBack(_ e: JournalEntry) {
        guard !onlyADemo() else { return }
        do { try cleaner.restore(e) } catch { notice = "It couldn't be put back. \(error.localizedDescription)" }
        journal = journalFile.entries()
    }

    /// Running, with no app of yours open, nothing going on, and no sign that a session at work uses it.
    var idleSimulators: [SimulatorDevice] { running.filter { $0.apps.isEmpty && $0.cpu < 15 && inUse([$0.udid]) == nil } }

    /// Names the sessions at work that would notice, and says how sure that is.
    func inUse(_ ids: [String]) -> String? {
        let links = devices.filter { ids.contains($0.udid) }.flatMap(\.links)
        let busy = sessions.filter { s in s.state == .working && links.contains { $0.sessionID == s.id } }
        guard !busy.isEmpty else { return nil }
        let sure = busy.allSatisfy { s in links.contains { $0.sessionID == s.id && $0.confidence == .confirmed } }, one = busy.count == 1
        return "\(busy.map { "“\($0.title)”" }.formatted()) \(one ? "is" : "are") working and \(sure ? (one ? "has used" : "have used") : "may have used") \(ids.count == 1 ? "it" : "one of them")."
    }

    func session(_ id: String) -> AgentSession? { sessions.first { $0.id == id } }

    /// What the session keeps on disk: its conversation, and folders named after it. Both carry its ID, so the link is certain.
    func storage(of s: AgentSession) -> [(title: String, bytes: Int64)] {
        var talk: Int64 = 0, scratch: Int64 = 0
        if let t = s.transcript { var st = stat(); if lstat(t, &st) == 0 { talk += Int64(st.st_blocks) * 512 } }
        for n in storage?.nodes(where: { $0.name == s.id }) ?? [] { if n.path.hasPrefix("/private/tmp") { scratch += n.measure.allocated } else { talk += n.measure.allocated } }
        return [("Conversation", talk), ("Scratch files", scratch)].filter { $0.1 > 0 }
    }
}
