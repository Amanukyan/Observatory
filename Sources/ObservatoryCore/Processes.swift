import Darwin
import Foundation

/// A pid alone is reused by macOS. A pid plus its start time is not.
public struct ProcKey: Hashable, Sendable, Codable {
    public let pid: pid_t
    public let start: UInt64
    public init(pid: pid_t, start: UInt64) { self.pid = pid; self.start = start }
}

/// Every process belongs to exactly one family, so family totals never double count.
public enum Family: String, CaseIterable, Sendable, Codable, Identifiable {
    case simulators, builds, agents, servers, browsers, xcode, apps, system
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .simulators: "Simulators"
        case .builds: "Builds"
        case .agents: "AI apps"
        case .servers: "Dev servers"
        case .browsers: "Browsers"
        case .xcode: "Xcode"
        case .apps: "Other apps"
        case .system: "macOS"
        }
    }
}

/// Session identity that an agent leaves in the environment of what it starts.
public struct SessionMarker: Hashable, Sendable {
    public let provider: String
    public let sessionID: String
}

public struct Proc: Identifiable, Sendable, Equatable {
    public let key: ProcKey
    public var ppid: pid_t
    public let uid: uid_t
    public let name: String
    public let path: String
    public let args: [String]
    public let marker: SessionMarker?
    /// Simulators named in its command line.
    public var simulators: [String] = []
    /// An app installed on a simulator, as opposed to one that ships with iOS.
    public var isInstalledApp = false
    public var family: Family
    public var cwd: String?
    public var ports: [UInt16] = []
    /// Percent of one core.
    public var cpu: Double = 0
    /// Processor time since it started.
    public var cpuSeconds: Double = 0
    public var memory: UInt64 = 0
    /// False when macOS only let us see resident size (processes owned by another user).
    public var memoryIsFootprint = true
    public var watts: Double = 0

    public var id: ProcKey { key }
    public var pid: pid_t { key.pid }
    public var startedAt: Date { Date(timeIntervalSince1970: Double(key.start) / 1_000_000) }
    public var isOrphan: Bool { ppid == 1 }

    /// Command line for display, with anything that looks like a credential masked.
    public var displayCommand: String {
        guard !args.isEmpty else { return name }
        let head = (args[0] as NSString).lastPathComponent
        return Redactor.mask(([head] + args.dropFirst()).joined(separator: " "))
    }
}

enum Redactor {
    static func mask(_ s: String) -> String {
        let r = try! Regex(#"(?i)((?:token|secret|password|passwd|api[-_]?key|auth|bearer)[=: ]+)\S+"#)
        return s.replacing(r) { m in (m.output[1].substring.map(String.init) ?? "") + "•••" }
    }
}

public struct ProcessTable: Sendable {
    public let date: Date
    public private(set) var procs: [Proc]
    private let index: [pid_t: Int]
    private let kids: [pid_t: [pid_t]]

    public init(date: Date, procs: [Proc]) {
        self.date = date
        self.procs = procs
        var index: [pid_t: Int] = [:], kids: [pid_t: [pid_t]] = [:]
        index.reserveCapacity(procs.count)
        for (i, p) in procs.enumerated() { index[p.pid] = i; kids[p.ppid, default: []].append(p.pid) }
        self.index = index
        self.kids = kids
    }

    public subscript(pid: pid_t) -> Proc? { index[pid].map { procs[$0] } }

    /// `stop` prunes a subtree, so a nested agent keeps its own children.
    public func descendants(of pid: pid_t, stop: (pid_t) -> Bool = { _ in false }) -> [Proc] {
        var out: [Proc] = [], queue = kids[pid] ?? [], seen: Set<pid_t> = [pid]
        while let p = queue.popLast() {
            guard seen.insert(p).inserted, !stop(p), let proc = self[p] else { continue }
            out.append(proc)
            queue += kids[p] ?? []
        }
        return out
    }
}

public final class ProcessSampler {
    private struct Known { var proc: Proc; var ticks: UInt64; var energy: UInt64; var at: UInt64; var details: Date = .distantPast }
    private var known: [ProcKey: Known] = [:]
    private var fallback: [pid_t: (rss: UInt64, cpu: Double)] = [:]
    private var fallbackAt = Date.distantPast
    private let nsPerTick: Double
    private let me = getuid()
    /// Environment key → provider id. Only these keys are ever read out of a process environment.
    private let markers: [String: String]

    public init(markers: [String: String]) {
        self.markers = markers
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        nsPerTick = Double(tb.numer) / Double(tb.denom)
    }

    /// `privilegedEvery`: how often to ask `ps` (setuid, ships with macOS) about processes we may not read.
    public func sample(privilegedEvery: TimeInterval = 60) -> ProcessTable {
        let now = Date()
        if now.timeIntervalSince(fallbackAt) > privilegedEvery { refreshFallback(); fallbackAt = now }
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 256)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var next: [ProcKey: Known] = [:]
        next.reserveCapacity(Int(max(0, n)))
        var fresh: [ProcKey] = []

        for pid in pids.prefix(Int(max(0, n))) where pid > 0 {
            var b = proc_bsdshortinfo()
            var full = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            let readable = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &full, size) == size
            let ppid: pid_t, uid: uid_t, start: UInt64
            if readable {
                ppid = pid_t(full.pbi_ppid); uid = full.pbi_uid
                start = full.pbi_start_tvsec * 1_000_000 + full.pbi_start_tvusec
            } else {
                let s = Int32(MemoryLayout<proc_bsdshortinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &b, s) == s else { continue }
                ppid = pid_t(b.pbsi_ppid); uid = b.pbsi_uid; start = 0
            }
            let key = ProcKey(pid: pid, start: start)
            var k = known[key] ?? {
                fresh.append(key)
                return Known(proc: describe(key, ppid: ppid, uid: uid), ticks: 0, energy: 0, at: 0)
            }()
            k.proc.ppid = ppid
            var ru = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &ru) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            } == 0
            if ok {
                let t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), ticks = ru.ri_user_time &+ ru.ri_system_time
                if k.at > 0, t > k.at {
                    let dt = Double(t - k.at)
                    k.proc.cpu = Double(ticks &- k.ticks) * nsPerTick / dt * 100
                    k.proc.watts = Double(ru.ri_energy_nj &- k.energy) / dt
                }
                k.ticks = ticks; k.energy = ru.ri_energy_nj; k.at = t
                k.proc.cpuSeconds = Double(ticks) * nsPerTick / 1_000_000_000
                k.proc.memory = ru.ri_phys_footprint
                k.proc.memoryIsFootprint = true
            } else if let f = fallback[pid] {
                k.proc.memory = f.rss; k.proc.cpu = f.cpu; k.proc.memoryIsFootprint = false
            }
            next[key] = k
        }
        classify(fresh, in: &next)
        details(&next, now: now)
        known = next
        return ProcessTable(date: now, procs: next.values.map(\.proc))
    }

    private func describe(_ key: ProcKey, ppid: pid_t, uid: uid_t) -> Proc {
        var buf = [CChar](repeating: 0, count: 4096)
        let len = proc_pidpath(key.pid, &buf, 4096)
        let path = len > 0 ? String(decoding: buf.prefix(Int(len)).map(UInt8.init(bitPattern:)), as: UTF8.self) : ""
        var name = (path as NSString).lastPathComponent
        if name.isEmpty {
            var nb = [CChar](repeating: 0, count: 256)
            let c = proc_name(key.pid, &nb, 256)
            name = c > 0 ? String(decoding: nb.prefix(Int(c)).map(UInt8.init(bitPattern:)), as: UTF8.self) : "pid \(key.pid)"
        }
        let (args, marker) = uid == me ? arguments(key.pid) : ([], nil)
        var p = Proc(key: key, ppid: ppid, uid: uid, name: name, path: path, args: args, marker: marker, family: .system)
        p.simulators = args.compactMap(Simulators.udid)
        p.isInstalledApp = path.contains("/data/Containers/Bundle/Application/") && path.hasSuffix(".app/" + name)
        return p
    }

    /// Reads argv and only the whitelisted marker keys. Other environment values are never copied out.
    private func arguments(_ pid: pid_t) -> ([String], SessionMarker?) {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return ([], nil) }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return ([], nil) }
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var args: [String] = [], marker: SessionMarker?, count = 0
        while i < size {
            let s = i
            while i < size, buf[i] != 0 { i += 1 }
            if count < argc {
                if args.count < 40 { args.append(String(decoding: buf[s..<min(i, s + 400)], as: UTF8.self)) }
            } else if i == s {
                break
            } else {
                for (k, provider) in markers where buf[s..<i].starts(with: (k + "=").utf8) {
                    marker = SessionMarker(provider: provider, sessionID: String(decoding: buf[(s + k.utf8.count + 1)..<i], as: UTF8.self))
                }
            }
            count += 1
            i += 1
        }
        return (args, marker)
    }

    // MARK: classification

    private static let buildTools: Set<String> = ["swift-frontend", "swiftc", "swift-driver", "swift-build", "swift-test", "clang", "clang++", "ld", "ld-prime", "xcodebuild", "SWBBuildService", "XCBBuildService", "ibtool", "ibtoold", "actool", "AssetCatalogSimulatorAgent", "dsymutil", "make", "ninja", "cmake", "cargo", "rustc", "tsc", "esbuild", "gradle", "metal", "momc"]
    private static let agentTools: Set<String> = ["claude", "codex", "gemini", "aider", "opencode", "copilot-runtime", "cursor-agent", "disclaimer"]
    static let runtimes: Set<String> = ["node", "python", "python3", "Python", "ruby", "deno", "bun", "java", "php", "go", "caddy", "nginx", "postgres", "redis-server", "mongod", "vite", "next-server"]

    private func classify(_ fresh: [ProcKey], in all: inout [ProcKey: Known]) {
        guard !fresh.isEmpty else { return }
        var byPid: [pid_t: ProcKey] = [:]
        for k in all.keys { byPid[k.pid] = k }
        for key in fresh {
            guard var p = all[key]?.proc else { continue }
            p.family = Self.family(name: p.name, path: p.path)
            if p.family != .simulators {
                var cur = p.ppid, hops = 0
                while cur > 1, hops < 12, let k = byPid[cur], let a = all[k]?.proc {
                    if a.name == "launchd_sim" { p.family = .simulators; break }
                    cur = a.ppid; hops += 1
                }
            }
            all[key]?.proc = p
        }
    }

    static func family(name: String, path: String) -> Family {
        if name == "launchd_sim" || path.contains("CoreSimulator") || path.contains("SimulatorRuntime")
            || path.contains("/Simulator.app/") || path.contains("/DeviceHub.app/") { return .simulators }
        if buildTools.contains(name) { return .builds }
        if agentTools.contains(name) || ["/Claude.app/", "/ChatGPT.app/", "/Gemini.app/", "/Cursor.app/", "/claude-code/"].contains(where: path.contains) { return .agents }
        if path.contains("/Xcode") && path.contains(".app/Contents/") && !runtimes.contains(name) || ["lldb-rpc-server", "SourceKitService", "sourcekit-lsp"].contains(name) { return .xcode }
        if ["/Google Chrome", "/Safari.app/", "/Brave Browser.app/", "/Firefox.app/", "/Arc.app/", "com.apple.WebKit", "SafariPlatformSupport"].contains(where: path.contains) { return .browsers }
        if path.contains(".app/") && !path.hasPrefix("/System/") && !path.hasPrefix("/Library/Apple/") { return .apps }
        if path.hasPrefix("/System/") || path.hasPrefix("/usr/") || path.hasPrefix("/sbin/") || path.hasPrefix("/bin/") || path.hasPrefix("/Library/Apple/") || path.isEmpty { return .system }
        return .apps
    }

    /// Working folder and listening ports, only for processes where they matter, refreshed every 15 s.
    private func details(_ all: inout [ProcKey: Known], now: Date) {
        for (key, k) in all where k.proc.uid == me && now.timeIntervalSince(k.details) > 15 {
            let p = k.proc
            guard p.marker != nil || Self.runtimes.contains(p.name) || Self.agentTools.contains(p.name) else { continue }
            all[key]?.proc.cwd = Self.cwd(p.pid)
            let ports = Self.listeningPorts(p.pid)
            all[key]?.proc.ports = ports
            if !ports.isEmpty, Self.runtimes.contains(p.name), p.family != .simulators { all[key]?.proc.family = .servers }
            all[key]?.details = now
        }
    }

    static func cwd(_ pid: pid_t) -> String? {
        var v = proc_vnodepathinfo()
        let s = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, s) == s else { return nil }
        return withUnsafeBytes(of: &v.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static func fds(_ pid: pid_t) -> [proc_fdinfo] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &list, size)
        return Array(list.prefix(Int(max(0, got)) / MemoryLayout<proc_fdinfo>.stride))
    }

    static func listeningPorts(_ pid: pid_t) -> [UInt16] {
        var out: Set<UInt16> = []
        for fd in fds(pid) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &s, size) == size,
                  s.psi.soi_kind == Int32(SOCKINFO_TCP), s.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
            out.insert(UInt16(truncatingIfNeeded: s.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport).byteSwapped)
        }
        return out.sorted()
    }

    /// Who has something open under `prefix`: working folder, executable or open file.
    public static func users(ofPath prefix: String) -> [(pid: pid_t, name: String)] {
        let base = prefix.hasSuffix("/") ? prefix : prefix + "/"
        func inside(_ p: String) -> Bool { p == prefix || p.hasPrefix(base) }
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 256)
        let n = proc_listallpids(&pids, Int32(pids.count * 4))
        var out: [(pid_t, String)] = []
        for pid in pids.prefix(Int(max(0, n))) where pid > 0 && pid != getpid() {
            var buf = [CChar](repeating: 0, count: 4096)
            let len = proc_pidpath(pid, &buf, 4096)
            let exe = len > 0 ? String(decoding: buf.prefix(Int(len)).map(UInt8.init(bitPattern:)), as: UTF8.self) : ""
            var hit = inside(exe) || (cwd(pid).map(inside) ?? false)
            if !hit {
                for fd in fds(pid) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                    var v = vnode_fdinfowithpath()
                    let s = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                    guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &v, s) == s else { continue }
                    let path = withUnsafeBytes(of: &v.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                    if inside(path) { hit = true; break }
                }
            }
            if hit { out.append((pid, exe.isEmpty ? "pid \(pid)" : (exe as NSString).lastPathComponent)) }
        }
        return out
    }

    private func refreshFallback() {
        guard let out = try? Shell.runSync("/bin/ps", ["-axo", "pid=,rss=,pcpu="], timeout: 10), out.status == 0 else { return }
        fallback.removeAll(keepingCapacity: true)
        for line in out.stdout.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            if f.count == 3, let pid = pid_t(f[0]), let rss = UInt64(f[1]), let cpu = Double(f[2]) { fallback[pid] = (rss * 1024, cpu) }
        }
    }
}
