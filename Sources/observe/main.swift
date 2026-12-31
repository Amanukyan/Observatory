import Foundation
import ObservatoryCore

// A read-only window into the engine, for checking what the app would say.
let command = CommandLine.arguments.dropFirst().first ?? "now"
let providers: [any AgentProvider] = [ClaudeProvider(), CodexProvider()]
let sampler = ProcessSampler(markers: AgentObserver.markers(for: providers)), system = SystemSampler(), agents = AgentObserver(providers: providers)
func gb(_ b: Int64) -> String { b.formatted(.byteCount(style: .file)) }

switch command {
case "now":
    Checkouts.shared.allowGuarded(true)
    _ = agents.observe(sampler.sample()); _ = system.sample()
    try await Task.sleep(for: .seconds(2))
    let t0 = Date(), table = sampler.sample(), took = -t0.timeIntervalSinceNow
    let s = system.sample(), usage = FamilyUsage.summarize(table), sessions = agents.observe(table)
    let sims = Simulators.overlay((try? await Simulators.devices()) ?? [], on: table)
    let v = Analyst.verdict(s, usage, bootedSimulators: sims.filter(\.booted).count)
    print("\(v.headline) \(v.detail)  [\(v.level)] sweep \(Int(took * 1000)) ms, \(table.procs.count) processes\n")
    for u in usage { print("  \(u.family.title.padding(toLength: 20, withPad: " ", startingAt: 0)) \(Int(u.cpu))%  \(gb(Int64(u.memory)))  \(u.watts.formatted(.number.precision(.fractionLength(1)))) W  \(u.count)") }
    print("\nSessions")
    for a in sessions { print("  [\(a.state)] \(a.title) · \(a.projectName) · \(a.members.count) processes, \(gb(Int64(a.memory)))\(a.servers.isEmpty ? "" : " ports \(a.servers.flatMap(\.proc.ports))")") }
    print("\nSimulators")
    for d in sims where d.booted { print("  \(d.name) \(Int(d.cpu))% \(gb(Int64(d.memory))) apps \(d.apps.map(\.name))") }
    print("\nInsights")
    for i in Analyst.insights(system: s, table: table, sessions: sessions, simulators: sims, reclaimable: nil) { print("  \(i.title) — \(i.detail)") }
case "scan":
    let only = CommandLine.arguments.dropFirst(2)
    let roots = StorageRoot.standard().filter { r in only.isEmpty || only.contains(r.title) }
    await StorageSurvey.run(roots) { b in print("\(gb(b.node.measure.allocated)) occupied, \(gb(b.node.measure.recoverable)) recoverable  \(b.root.title)") }
default: print("usage: observe [now | scan [title…]]")
}
