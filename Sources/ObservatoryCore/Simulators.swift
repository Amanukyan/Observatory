import Foundation

public struct SimulatorLink: Sendable, Equatable, Codable, Hashable {
    public let sessionID: String
    public let confidence: Confidence
    public let reason: String
    public init(sessionID: String, confidence: Confidence, reason: String) { self.sessionID = sessionID; self.confidence = confidence; self.reason = reason }
}

public struct SimulatorDevice: Identifiable, Sendable, Equatable {
    public let udid: String
    public let name: String
    public let runtimeID: String
    public let typeID: String
    public let available: Bool
    public let lastUsed: Date?
    public let dataSize: Int64
    public var booted: Bool
    public var bootedSince: Date?
    public var cpu: Double = 0
    public var memory: UInt64 = 0
    public var processCount = 0
    /// Apps you or an agent installed that are running now, not the ones that ship with iOS.
    public var apps: [Proc] = []
    public var links: [SimulatorLink] = []
    public var id: String { udid }
    public var typeName: String { (typeID.split(separator: ".").last.map(String.init) ?? typeID).replacingOccurrences(of: "-", with: " ") }
}

public struct SimulatorRuntime: Identifiable, Sendable, Equatable {
    public let id: String
    public let runtimeID: String
    public let version: String
    public let build: String
    public let size: Int64
    public let deletable: Bool
    public let lastUsed: Date?
    public var title: String { Self.title(runtimeID) }
    public static func title(_ id: String) -> String {
        let p = (id.split(separator: ".").last.map(String.init) ?? id).split(separator: "-").map(String.init)
        return p.count > 1 ? (p[0] == "xrOS" ? "visionOS" : p[0]) + " " + p.dropFirst().joined(separator: ".") : id
    }
}

public enum Simulators {
    static let xcrun = "/usr/bin/xcrun"
    static func simctl(_ args: [String], timeout: TimeInterval = 60) async throws -> ShellResult { try await Shell.run(xcrun, ["simctl"] + args, timeout: timeout) }

    private struct DeviceList: Decodable {
        struct Device: Decodable { let udid: String, name: String, state: String, isAvailable: Bool?, lastUsedAt: String?, lastBootedAt: String?, dataPathSize: Int64?, deviceTypeIdentifier: String? }
        let devices: [String: [Device]]
    }
    private struct Runtime: Decodable { let identifier: String, runtimeIdentifier: String?, version: String?, build: String?, sizeBytes: Int64?, deletable: Bool?, lastUsedAt: String? }

    public static func devices() async throws -> [SimulatorDevice] {
        let r = try await simctl(["list", "devices", "-j"])
        return try decodeDevices(Data(r.stdout.utf8))
    }
    static func decodeDevices(_ data: Data) throws -> [SimulatorDevice] {
        try JSONDecoder().decode(DeviceList.self, from: data).devices.flatMap { runtime, list in
            list.map { SimulatorDevice(udid: $0.udid, name: $0.name, runtimeID: runtime, typeID: $0.deviceTypeIdentifier ?? "", available: $0.isAvailable ?? true, lastUsed: date($0.lastUsedAt ?? $0.lastBootedAt), dataSize: $0.dataPathSize ?? 0, booted: $0.state == "Booted") }
        }.sorted { ($0.runtimeID, $0.name) > ($1.runtimeID, $1.name) }
    }
    public static func runtimes() async throws -> [SimulatorRuntime] {
        let r = try await simctl(["runtime", "list", "-j"])
        return try JSONDecoder().decode([String: Runtime].self, from: Data(r.stdout.utf8)).values.map {
            SimulatorRuntime(id: $0.identifier, runtimeID: $0.runtimeIdentifier ?? $0.identifier, version: $0.version ?? "", build: $0.build ?? "", size: $0.sizeBytes ?? 0, deletable: $0.deletable ?? false, lastUsed: date($0.lastUsedAt))
        }.sorted { a, b in
            let rank = { (t: String) in ["iOS", "watchOS", "tvOS", "visionOS"].firstIndex { t.hasPrefix($0) } ?? 9 }
            return rank(a.title) != rank(b.title) ? rank(a.title) < rank(b.title) : a.title.localizedStandardCompare(b.title) == .orderedDescending
        }
    }
    private static func date(_ s: String?) -> Date? { s.flatMap { try? Date($0, strategy: .iso8601) } }

    /// Booted state, load and running apps come from the process list, so watching simulators costs no simctl calls.
    public static func overlay(_ devices: [SimulatorDevice], on table: ProcessTable) -> [SimulatorDevice] {
        var trees: [String: Proc] = [:]
        for p in table.procs where p.name == "launchd_sim" {
            if let u = p.simulators.first { trees[u] = p }
        }
        return devices.map { d in
            var d = d
            d.cpu = 0; d.memory = 0; d.processCount = 0; d.apps = []; d.bootedSince = nil
            guard let root = trees[d.udid] else { d.booted = false; return d }
            let all = [root] + table.descendants(of: root.pid)
            d.booted = true
            d.bootedSince = root.startedAt
            d.cpu = all.reduce(0) { $0 + $1.cpu }
            d.memory = all.reduce(0) { $0 + $1.memory }
            d.processCount = all.count
            d.apps = all.filter(\.isInstalledApp)
            return d
        }
    }

    static func udid(in s: String) -> String? {
        guard s.utf8.count >= 36 else { return nil }
        return s.firstMatch(of: /[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}/).map { String($0.output) }
    }

    /// A command that names a simulator, seen running inside a session, is proof the session used it.
    public static func observedLinks(_ sessions: [AgentSession]) -> [String: SimulatorLink] {
        var out: [String: SimulatorLink] = [:]
        for s in sessions { for m in s.members where m.evidence != .agent {
            for u in m.proc.simulators {
                out[u] = SimulatorLink(sessionID: s.id, confidence: .confirmed, reason: "Ran \(m.proc.name) on it, seen \(Date().formatted(date: .abbreviated, time: .shortened))")
            }
        } }
        return out
    }
}
