import Darwin
import Foundation

public enum Confidence: String, Sendable, Codable { case confirmed, inferred }

public struct SessionMember: Identifiable, Sendable, Equatable {
    public enum Evidence: String, Sendable { case agent, child, marker }
    public let proc: Proc
    public let evidence: Evidence
    public var id: ProcKey { proc.key }
    public var explanation: String {
        switch evidence {
        case .agent: "The agent itself"
        case .child: "Started by the agent"
        case .marker: "Carries this session's ID"
        }
    }
}

public struct AgentSession: Identifiable, Sendable, Equatable {
    public enum State: String, Sendable { case working, idle, ended }
    public let id: String
    public let provider: String
    public var title: String
    public var cwd: String?
    public var checkout: Checkout?
    public var state: State
    public var startedAt: Date?
    public var lastActivity: Date?
    public var root: ProcKey?
    public var hostID: String?
    public var configDir: String?
    public var members: [SessionMember] = []

    public var cpu: Double { members.reduce(0) { $0 + $1.proc.cpu } }
    public var memory: UInt64 { members.reduce(0) { $0 + $1.proc.memory } }
    public var watts: Double { members.reduce(0) { $0 + $1.proc.watts } }
    public var servers: [SessionMember] { members.filter { !$0.proc.ports.isEmpty && $0.evidence != .agent } }
    /// Detached helpers that outlived what started them. Apps are left out: people use those on purpose.
    public var leftovers: [SessionMember] { state != .ended ? [] : members.filter { $0.proc.isOrphan && !$0.proc.path.contains("/Applications/") || !$0.proc.ports.isEmpty && $0.proc.family == .servers } }
    /// The local conversation file, when the tool keeps one.
    public var transcript: String? {
        guard provider == "claude", let cwd, let configDir else { return nil }
        return "\(configDir)/projects/\(String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }))/\(id).jsonl"
    }
    public var projectName: String { checkout?.projectName ?? cwd.map { $0.contains("/scratch-workspaces/") ? "No folder" : ($0 as NSString).lastPathComponent } ?? "Unknown project" }
}

/// One adapter per tool. A new agent needs a marker (if it leaves one) and a way to list its sessions.
public protocol AgentProvider: Sendable {
    var id: String { get }
    var name: String { get }
    /// Environment variable that holds the session ID in child processes, if the tool sets one.
    var markerKey: String? { get }
    func liveSessions(in table: ProcessTable) -> [AgentSession]
    /// Best available facts about a session that is no longer running.
    func endedSession(id: String) -> AgentSession
}

public struct ClaudeProvider: AgentProvider {
    public let id = "claude", name = "Claude", markerKey: String? = "CLAUDE_CODE_SESSION_ID"
    let home: String
    public init(home: String = NSHomeDirectory()) { self.home = home }

    private struct Live: Decodable {
        let pid: Int32, sessionId: String, cwd: String?, startedAt: Double?, updatedAt: Double?, promptedAt: Double?, status: String?, name: String?, hostSessionId: String?
    }
    private struct Record: Decodable { let cliSessionId: String?, title: String?, cwd: String?, createdAt: Double?, lastActivityAt: Double? }

    var configDirs: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).filter { $0 == ".claude" || $0.hasPrefix(".claude-") }.map { home + "/" + $0 }
    }

    public func liveSessions(in table: ProcessTable) -> [AgentSession] {
        configDirs.flatMap { dir -> [AgentSession] in
            let folder = dir + "/sessions"
            return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".json") }.compactMap { file in
                guard let data = FileManager.default.contents(atPath: folder + "/" + file), let l = try? JSONDecoder().decode(Live.self, from: data),
                      // The file outlives a crash, so the pid must still be a Claude process that started before the file was written.
                      let p = table[l.pid], p.family == .agents || p.name.contains("claude"),
                      l.startedAt.map({ p.startedAt.timeIntervalSince1970 < $0 / 1000 + 120 }) ?? true else { return nil }
                return AgentSession(id: l.sessionId, provider: id, title: l.name ?? "Untitled session", cwd: l.cwd,
                                    state: l.status == "busy" ? .working : .idle, startedAt: l.startedAt.map { Date(timeIntervalSince1970: $0 / 1000) },
                                    lastActivity: [l.updatedAt, l.promptedAt].compactMap(\.self).max().map { Date(timeIntervalSince1970: $0 / 1000) },
                                    root: p.key, hostID: l.hostSessionId, configDir: dir)
            }
        }
    }

    public func endedSession(id sid: String) -> AgentSession {
        var s = AgentSession(id: sid, provider: id, title: "Ended session", state: .ended)
        let base = home + "/Library/Application Support/Claude/claude-code-sessions"
        let needle = Data(sid.utf8)
        if let e = FileManager.default.enumerator(atPath: base) {
            for case let f as String in e where f.hasSuffix(".json") {
                guard let data = FileManager.default.contents(atPath: base + "/" + f), data.range(of: needle) != nil,
                      let r = try? JSONDecoder().decode(Record.self, from: data), r.cliSessionId == sid else { continue }
                s.title = r.title ?? s.title
                s.cwd = r.cwd
                s.startedAt = r.createdAt.map { Date(timeIntervalSince1970: $0 / 1000) }
                s.lastActivity = r.lastActivityAt.map { Date(timeIntervalSince1970: $0 / 1000) }
                break
            }
        }
        return s
    }
}

/// Codex does not publish which conversations are live, so its engine is shown as one entry per process and nothing more is claimed.
public struct CodexProvider: AgentProvider {
    public let id = "codex", name = "Codex", markerKey: String? = nil
    public init() {}
    public func liveSessions(in table: ProcessTable) -> [AgentSession] {
        table.procs.filter { $0.name == "codex" && !$0.path.contains("ChatGPT.app") && table[$0.ppid]?.name != "codex" && !$0.args.contains("app-server") }.map { p in
            let cwd = ProcessSampler.cwd(p.pid)
            return AgentSession(id: "codex-\(p.pid)-\(p.key.start)", provider: id, title: "Codex in Terminal", cwd: cwd,
                                state: .idle, startedAt: p.startedAt, lastActivity: nil, root: p.key)
        }
    }
    public func endedSession(id: String) -> AgentSession { AgentSession(id: id, provider: self.id, title: "Ended session", state: .ended) }
}

public final class AgentObserver {
    public let providers: [any AgentProvider]
    private let checkouts: Checkouts
    private var ended: [String: AgentSession] = [:]
    public init(providers: [any AgentProvider] = [ClaudeProvider(), CodexProvider()], checkouts: Checkouts = .shared) { self.providers = providers; self.checkouts = checkouts }

    public static func markers(for providers: [any AgentProvider]) -> [String: String] {
        Dictionary(providers.compactMap { p in p.markerKey.map { ($0, p.id) } }) { a, _ in a }
    }

    /// Nearest living agent wins. A marker counts only outside any living agent's tree, because children inherit old markers.
    public func observe(_ table: ProcessTable) -> [AgentSession] {
        var sessions = providers.flatMap { $0.liveSessions(in: table) }
        let roots = Set(sessions.compactMap { $0.root?.pid })
        var claimed: Set<ProcKey> = []
        for i in sessions.indices {
            guard let root = sessions[i].root, let p = table[root.pid] else { continue }
            var members = [SessionMember(proc: p, evidence: .agent)]
            members += table.descendants(of: root.pid) { roots.contains($0) }.map { SessionMember(proc: $0, evidence: .child) }
            claimed.formUnion(members.map(\.id))
            sessions[i].members = members
        }
        var byID = Dictionary(sessions.enumerated().map { ($1.id, $0) }) { a, _ in a }
        for p in table.procs where !claimed.contains(p.key) {
            guard let m = p.marker else { continue }
            if byID[m.sessionID] == nil, let provider = providers.first(where: { $0.id == m.provider }) {
                let s = ended[m.sessionID] ?? provider.endedSession(id: m.sessionID)
                ended[m.sessionID] = s
                byID[m.sessionID] = sessions.count
                sessions.append(s)
            }
            if let i = byID[m.sessionID] { sessions[i].members.append(SessionMember(proc: p, evidence: .marker)) }
        }
        for i in sessions.indices { sessions[i].checkout = sessions[i].cwd.flatMap { checkouts.lookup($0) } }
        for i in sessions.indices { sessions[i].members.sort { ($0.evidence == .agent ? 1 : 0, $0.proc.memory) > ($1.evidence == .agent ? 1 : 0, $1.proc.memory) } }
        return sessions.sorted { a, b in
            let rank: [AgentSession.State: Int] = [.working: 0, .idle: 1, .ended: 2]
            return (rank[a.state]!, -(a.lastActivity ?? .distantPast).timeIntervalSince1970, a.id) < (rank[b.state]!, -(b.lastActivity ?? .distantPast).timeIntervalSince1970, b.id)
        }
    }
}
