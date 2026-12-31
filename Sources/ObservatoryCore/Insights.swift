import Foundation

public struct FamilyUsage: Identifiable, Sendable, Equatable {
    public let family: Family
    public var cpu: Double = 0
    public var memory: UInt64 = 0
    public var watts: Double = 0
    public var count = 0
    public var id: Family { family }

    public static func summarize(_ t: ProcessTable) -> [FamilyUsage] {
        var d: [Family: FamilyUsage] = [:]
        for p in t.procs {
            var u = d[p.family] ?? FamilyUsage(family: p.family)
            u.cpu += p.cpu; u.memory += p.memory; u.watts += p.watts; u.count += 1
            d[p.family] = u
        }
        return Family.allCases.compactMap { d[$0] }
    }
}

public struct Verdict: Sendable, Equatable {
    public enum Level: Int, Sendable, Comparable { case calm, busy, strained, critical
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue } }
    public var level = Level.calm
    public var headline = "Looking around"
    public var detail = ""
    public init() {}
}

public struct Insight: Identifiable, Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case shutDownSimulators([String]), stopProcesses([ProcKey]), show(Place)
    }
    public enum Place: String, Sendable { case sessions, simulators, storage, cleanup }
    public let id: String
    public let symbol: String
    public let title: String
    public let detail: String
    public let weight: Double
    public let actionTitle: String
    public let action: Action
}

public enum Analyst {
    static func bytes(_ b: UInt64) -> String { Bytes.memory(b) }
    static func disk(_ b: Int64) -> String { Bytes.disk(b) }
    static func number(_ n: Int) -> String { n < 10 ? ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"][n] : "\(n)" }

    /// States what is measured and names the largest user. It never claims that user is the cause.
    public static func verdict(_ s: SystemSnapshot, _ usage: [FamilyUsage], bootedSimulators: Int) -> Verdict {
        var v = Verdict()
        let swapFull = s.swapTotal > 0 ? Double(s.swapUsed) / Double(s.swapTotal) : 0
        let swapHeavy = s.swapUsed > s.memoryTotal / 2
        let loadPerCore = s.load / Double(max(1, s.cores))
        let memoryTight = s.pressure >= .warning || swapHeavy
        let cpuTight = s.cpu > 0.85 || loadPerCore > 3
        let diskTight = s.diskTotal > 0 && (Double(s.diskFree) / Double(s.diskTotal) < 0.08 || s.diskFree < 25_000_000_000)

        if s.pressure == .critical || diskTight && s.diskFree < 8_000_000_000 || memoryTight && cpuTight && swapFull > 0.9 { v.level = .critical }
        else if memoryTight || diskTight || cpuTight && loadPerCore > 3 { v.level = .strained }
        else if s.cpu > 0.5 || loadPerCore > 1.2 { v.level = .busy }

        switch (memoryTight, cpuTight, diskTight) {
        case (true, true, _): v.headline = "Memory and processor are both stretched."
        case (true, false, _): v.headline = "Memory is tight."
        case (false, true, _): v.headline = "The processor is stretched."
        case (false, false, true): v.headline = "Disk space is running low."
        default: v.headline = v.level == .busy ? "Busy, with room to spare." : "All calm."
        }
        func label(_ u: FamilyUsage) -> String {
            u.family == .simulators && bootedSimulators > 0 ? "\(number(bootedSimulators).capitalized) running simulator\(bootedSimulators == 1 ? "" : "s")" : u.family.title
        }
        if memoryTight, let top = usage.max(by: { $0.memory < $1.memory }) {
            let one = top.family == .simulators && bootedSimulators == 1 || [.xcode, .system].contains(top.family)
            v.detail = "\(label(top)) \(one ? "is" : "are") the largest user of memory, at \(bytes(top.memory))."
            if s.swapUsed > 2_000_000_000 { v.detail += " \(bytes(s.swapUsed)) has spilled to disk." }
        } else if cpuTight || v.level == .busy, let top = usage.max(by: { $0.cpu < $1.cpu }) {
            v.detail = "\(label(top)) \(top.family == .xcode || top.family == .system ? "is" : "are") using the most processor time, about \((top.cpu / 100).formatted(.number.precision(.fractionLength(1)))) cores."
        } else if diskTight {
            v.detail = "\(disk(s.diskFree)) is left on this Mac."
        } else {
            v.detail = "\(bytes(s.memoryTotal - min(s.memoryTotal, s.memoryUsed))) of memory and \(disk(s.diskFree)) of disk are free."
        }
        return v
    }

    public static func insights(system s: SystemSnapshot, table: ProcessTable, sessions: [AgentSession], simulators: [SimulatorDevice], reclaimable: Int64?, now: Date = Date()) -> [Insight] {
        var out: [Insight] = []
        let booted = simulators.filter(\.booted)
        // Busy now, and busy on average ever since the app was opened hours ago. One of the two alone would also catch a test run.
        func average(_ p: Proc) -> Double { p.cpuSeconds / max(1, now.timeIntervalSince(p.startedAt)) }
        let spinning = booted.filter { d in d.apps.contains { $0.cpu > 20 && average($0) > 0.2 && now.timeIntervalSince($0.startedAt) > 3 * 3600 } }
        if !spinning.isEmpty {
            let apps = spinning.flatMap(\.apps), cpu = spinning.reduce(0) { $0 + $1.cpu }, usual = apps.reduce(0) { $0 + average($1) }
            let names = Set(apps.map(\.name)).sorted(), days = Int(now.timeIntervalSince(apps.map(\.startedAt).max() ?? now) / 86_400)
            out.append(Insight(id: "spinning", symbol: "flame", title: "\(names.formatted()) \(names.count == 1 ? "keeps" : "keep") \(spinning.count == 1 ? "a simulator" : "\(number(spinning.count)) simulators") busy",
                               detail: "About \((cpu / 100).formatted(.number.precision(.fractionLength(1)))) cores now, and \(usual.formatted(.number.precision(.fractionLength(1)))) on average since it was opened\(days > 0 ? " more than \(days) day\(days == 1 ? "" : "s") ago" : "").",
                               weight: 90 + cpu / 100, actionTitle: "Shut Down", action: .shutDownSimulators(spinning.map(\.udid))))
        }
        if booted.count >= 3 {
            out.append(Insight(id: "many-sims", symbol: "iphone.gen3", title: "\(number(booted.count).capitalized) simulators are running",
                               detail: "Together they hold \(bytes(booted.reduce(0) { $0 + $1.memory })). Shutting one down keeps its apps and data.",
                               weight: 60 + Double(booted.count), actionTitle: "Choose", action: .show(.simulators)))
        }
        for session in sessions {
            for m in session.leftovers {
                let days = Int(now.timeIntervalSince(m.proc.startedAt) / 86_400), age = days > 0 ? "\(days) day\(days == 1 ? "" : "s")" : "a few hours"
                let port = m.proc.ports.first.map { " on port \($0)" } ?? ""
                out.append(Insight(id: "left-\(m.proc.pid)", symbol: "wind", title: "A server\(port) outlived its session",
                                   detail: "“\(session.title)” ended, and \(m.proc.name) has been running for \(age).", weight: 40 + Double(min(days, 60)) / 10, actionTitle: "Stop", action: .stopProcesses([m.id])))
            }
        }
        if let hog = table.procs.filter({ $0.family == .system && $0.memory > 3_000_000_000 }).max(by: { $0.memory < $1.memory }) {
            out.append(Insight(id: "system-hog", symbol: "gearshape.2", title: "\(hog.name) has grown to \(bytes(hog.memory))",
                               detail: "This is part of macOS. Restarting the Mac is the safe way to reset it. It has been up for \(Int(s.uptime / 86_400)) days.", weight: 55, actionTitle: "", action: .show(.sessions)))
        }
        if s.diskTotal > 0, Double(s.diskFree) / Double(s.diskTotal) < 0.12 {
            out.append(Insight(id: "disk", symbol: "internaldrive", title: "\(disk(s.diskFree)) of disk space is left", detail: "macOS needs some of it for swap and updates.", weight: 70, actionTitle: "Review", action: .show(.cleanup)))
        }
        if let r = reclaimable, r > 5_000_000_000 {
            out.append(Insight(id: "reclaim", symbol: "leaf", title: "\(disk(r)) can be rebuilt on demand", detail: "Build output and caches that tools will make again when needed.", weight: 20, actionTitle: "Review", action: .show(.cleanup)))
        }
        return out.sorted { ($0.weight, $0.id) > ($1.weight, $1.id) }
    }
}
