import ObservatoryCore
import SwiftUI

struct SessionsView: View {
    @Bindable var model: AppModel
    var body: some View {
        HStack(spacing: 0) {
            List(selection: $model.selectedSession) {
                group("Working", .working); group("Waiting for you", .idle); group("Ended, but left something running", .ended)
            }
            .listStyle(.inset).frame(width: 280)
            Divider()
            if let s = model.sessions.first(where: { $0.id == model.selectedSession }) ?? model.sessions.first {
                SessionDetail(session: s, simulators: model.devices.filter { d in d.links.contains { $0.sessionID == s.id } }, storage: model.storage(of: s), stopping: model.stopping) { model.stop($0) }.id(s.id)
            } else {
                ContentUnavailableView("No sessions", systemImage: "moon.zzz", description: Text("Claude Code sessions appear here while they're open."))
            }
        }
    }
    @ViewBuilder private func group(_ title: String, _ state: AgentSession.State) -> some View {
        let list = model.sessions.filter { $0.state == state }
        if !list.isEmpty { Section(title) { ForEach(list) { SessionRow(title: $0.title, project: $0.projectName, state: $0.state, memory: $0.memory).tag($0.id) } } }
    }
}

struct SessionRow: View {
    let title: String, project: String, state: AgentSession.State, memory: UInt64
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StateDot(state: state)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                HStack { Text(project); Spacer(); Text(memory.memory).monospacedDigit() }.font(.callout).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }
}

struct SessionDetail: View {
    let session: AgentSession, simulators: [SimulatorDevice], storage: [(title: String, bytes: Int64)], stopping: Set<String>
    let stop: ([ProcKey]) -> Void
    @State private var confirming: SessionMember?

    var body: some View {
        Page(title: session.title, detail: summary) {
            HStack(spacing: 36) {
                Figure(label: "Memory", value: session.memory.memory)
                Figure(label: "Processor", value: session.cpu.cores)
                Figure(label: "Processes", value: "\(session.members.count)")
                ForEach(storage, id: \.title) { Figure(label: $0.title, value: $0.bytes.size) }
            }
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "What belongs to it")
                Lineage(session: session, simulators: simulators)
                HStack(spacing: 18) {
                    HStack(spacing: 7) { Connector(dashed: false).frame(width: 26, height: 8); Text("Confirmed") }.help("macOS or the session's own ID proves it")
                    HStack(spacing: 7) { Connector(dashed: true).frame(width: 26, height: 8); Text("Inferred") }.help("Likely, from indirect evidence")
                }.font(.caption).foregroundStyle(.secondary)
            }
            let others = session.members.filter { $0.evidence != .agent }
            if !others.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle(title: "Running for this session")
                    Panel {
                        VStack(spacing: 0) {
                            ForEach(others.prefix(12)) { m in
                                MemberRow(command: m.proc.displayCommand, explanation: m.explanation, ports: m.proc.ports, since: m.proc.startedAt, memory: m.proc.memory, busy: stopping.contains("\(m.proc.pid)"),
                                          stop: m.proc.ports.isEmpty && session.state != .ended ? nil : { confirming = m })
                                if m.id != others.prefix(12).last?.id { Divider().padding(.leading, 14) }
                            }
                        }
                    }
                    if others.count > 12 { Text("And \(others.count - 12) smaller ones").font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
        .confirmationDialog("Stop \(confirming?.proc.name ?? "")?", isPresented: Binding { confirming != nil } set: { if !$0 { confirming = nil } }, presenting: confirming) { m in
            Button("Stop") { stop([m.id]) }
        } message: { m in Text("\(m.proc.displayCommand)\n\nIt is asked to quit. It is never forced.") }
    }
    private var summary: String {
        var p = [session.projectName]
        if let b = session.checkout?.branch { p.append("on \(b)") }
        let state = switch session.state { case .working: "working now"; case .idle: "waiting for you"; case .ended: "ended" }
        if let s = session.startedAt, session.state != .ended { p.append("open for \(duration(since: s))") } else if let l = session.lastActivity { p.append("last active \(l.ago)") }
        return p.joined(separator: ", ") + ". It is \(state)."
    }
}

struct Figure: View {
    let label: String, value: String
    var body: some View { VStack(alignment: .leading, spacing: 3) { Text(label).font(.callout).foregroundStyle(.secondary); Text(value).font(.title2.weight(.semibold)) }.accessibilityElement(children: .combine) }
}

struct MemberRow: View {
    let command: String, explanation: String, ports: [UInt16], since: Date, memory: UInt64, busy: Bool
    let stop: (() -> Void)?
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(command).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Text("\(explanation), running for \(duration(since: since))").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            ForEach(ports, id: \.self) { Tag(text: "Port \(String($0))", symbol: "network") }
            Text(memory.memory).foregroundStyle(.secondary).monospacedDigit()
            if busy { ProgressView().controlSize(.small) } else if let stop { Button("Stop", action: stop) }
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }
}

struct Connector: Shape {
    var dashed: Bool
    func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) }.strokedPath(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: dashed ? [3, 4] : [])) }
}

/// Session → where it works → what it runs. Solid lines are proven, dashed lines are likely.
struct Lineage: View {
    let session: AgentSession, simulators: [SimulatorDevice]
    struct Leaf: Identifiable { let id: String, symbol: String, title: String, note: String, why: String, color: Color, confirmed: Bool }

    private var leaves: [Leaf] {
        var out: [Leaf] = session.servers.map { m in Leaf(id: "p\(m.proc.pid)", symbol: "network", title: "Server on port \(m.proc.ports.map(String.init).joined(separator: ", "))", note: m.proc.name, why: m.explanation, color: Family.servers.color, confirmed: true) }
        for s in simulators.prefix(4) {
            let link = s.links.first { $0.sessionID == session.id }
            out.append(Leaf(id: s.udid, symbol: "iphone.gen3", title: s.name, note: link?.confidence == .confirmed ? "Seen using it" : "Named in its commands", why: link?.reason ?? "", color: Family.simulators.color, confirmed: link?.confidence == .confirmed))
        }
        let rest = session.members.filter { $0.evidence != .agent && $0.proc.ports.isEmpty }
        let groups = Dictionary(grouping: rest, by: \.proc.name).map { (name: $0.key, list: $0.value, memory: $0.value.reduce(UInt64(0)) { $0 + $1.proc.memory }) }.sorted { ($0.memory, $0.name) > ($1.memory, $1.name) }
        // Shells and other passing helpers share one card.
        let shown = groups.filter { $0.memory > 20_000_000 }.prefix(max(0, 6 - out.count)), hidden = groups.dropFirst(shown.count).reduce(0) { $0 + $1.list.count }
        for (name, list, _) in shown {
            out.append(Leaf(id: name, symbol: "terminal", title: list.count > 1 ? "\(name) ×\(list.count)" : name, note: list.reduce(UInt64(0)) { $0 + $1.proc.memory }.memory, why: list[0].explanation, color: list[0].proc.family.color, confirmed: true))
        }
        if hidden > 0 { out.append(Leaf(id: "rest", symbol: "ellipsis", title: "\(hidden) small helper\(hidden == 1 ? "" : "s")", note: groups.dropFirst(shown.count).reduce(UInt64(0)) { $0 + $1.memory }.memory, why: "Shells and short-lived tools", color: .quiet, confirmed: true)) }
        return out
    }

    var body: some View {
        let leaves = leaves, row: CGFloat = 54, height = max(row * 1.6, row * CGFloat(max(1, leaves.count)))
        GeometryReader { g in
            // The agent and folder have short names. What they run does not, so it gets the room.
            let w = g.size.width, a = min(140, w * 0.21), b = min(190, w * 0.29), gap = max(30, min(80, w * 0.07)), leaf = min(280, w - a - b - gap * 2), mid = height / 2
            let bx = a + (w - a - leaf - b) / 2
            let y = { (i: Int) in height / CGFloat(max(1, leaves.count)) * (CGFloat(i) + 0.5) }
            Path { p in p.move(to: CGPoint(x: a, y: mid)); p.addLine(to: CGPoint(x: bx, y: mid)) }.stroke(.tertiary, lineWidth: 1.5)
            ForEach(Array(leaves.enumerated()), id: \.element.id) { i, l in
                Path { p in
                    let from = CGPoint(x: bx + b, y: mid), to = CGPoint(x: w - leaf, y: y(i)), bend = (to.x - from.x) / 2
                    p.move(to: from); p.addCurve(to: to, control1: CGPoint(x: from.x + bend, y: from.y), control2: CGPoint(x: to.x - bend, y: to.y))
                }.stroke(l.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: l.confirmed ? [] : [3, 4]))
            }
            NodeCard(symbol: "sparkle", title: session.provider.capitalized, note: session.state == .ended ? "Ended" : session.members.first?.proc.memory.memory ?? "", tint: Family.agents.color).frame(width: a).position(x: a / 2, y: mid)
            NodeCard(symbol: session.checkout?.isWorktree == true ? "arrow.triangle.branch" : "folder", title: session.projectName, note: session.checkout.map { $0.branch ?? "No branch" } ?? "Not in Git", tint: StorageCategory.projects.color).frame(width: b).position(x: bx + b / 2, y: mid)
                .help(session.checkout?.isWorktree == true ? "A worktree of \(session.projectName)" : session.cwd ?? "")
            ForEach(Array(leaves.enumerated()), id: \.element.id) { i, l in
                NodeCard(symbol: l.symbol, title: l.title, note: l.note, tint: l.color).frame(width: leaf).position(x: w - leaf / 2, y: y(i)).help(l.why)
            }
            if leaves.isEmpty { Text("Nothing else is running").font(.callout).foregroundStyle(.secondary).frame(width: leaf, alignment: .leading).position(x: w - leaf / 2, y: mid) }
        }
        .frame(height: height)
        .accessibilityElement(children: .combine)
    }
}

struct NodeCard: View {
    let symbol: String, title: String, note: String, tint: Color
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) { Text(title).font(.callout.weight(.medium)).lineLimit(1); Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11).padding(.vertical, 7).background(.background.secondary, in: .rect(cornerRadius: 9)).overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.separator.opacity(0.6)) }
    }
}
