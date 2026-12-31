import ObservatoryCore
import SwiftUI

/// macOS keeps a closed popover's views alive, and they would redraw at every check. While closed, this holds only the size.
struct MenuBarPopover: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var shown = false
    @State private var height: CGFloat = 520

    var body: some View {
        ZStack(alignment: .top) {
            if shown { PopoverView(model: model).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 } } else { Color.clear.frame(width: 360, height: height) }
        }
        .onAppear { AppWindows.open = openWindow; shown = true; model.watch("popover", true) }
        .onDisappear { shown = false; model.watch("popover", false) }
    }
}

struct PopoverView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VerdictHeader(verdict: model.verdict)
            VStack(spacing: 7) {
                MeterRow(title: "Processor", value: model.system.cpu.formatted(.percent.precision(.fractionLength(0))), fraction: model.system.cpu, alert: model.system.cpu > 0.9)
                MeterRow(title: "Memory", value: model.system.memoryUsed.memory, fraction: model.system.memoryFraction, alert: model.system.pressure >= .warning)
                MeterRow(title: "Disk", value: "\(model.system.diskFree.size) free", fraction: model.system.diskFraction, alert: model.system.diskFraction > 0.92)
            }
            MemoryGlance(usage: model.usage)
            if !model.insights.isEmpty { InsightList(insights: Array(model.insights.prefix(3)), compact: true, explain: model.consequence) { model.act($0) } }
            LiveSessions(sessions: model.sessions.filter { $0.state == .working }, idle: model.sessions.filter { $0.state == .idle }.count) { id in
                model.selectedSession = id; model.place = .sessions; AppWindows.openMain()
            }
            Divider()
            HStack {
                Button("Open Observatory") { AppWindows.openMain() }.keyboardShortcut("o")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut("q")
            }
        }
        .padding(18)
        .frame(width: 360)
    }
}

struct VerdictHeader: View {
    let verdict: Verdict
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label { Text(verdict.level.word) } icon: { Image(systemName: verdict.level.symbol).foregroundStyle(verdict.level.color) }.font(.callout).foregroundStyle(.secondary)
            Text(verdict.headline).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Text(verdict.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct MemoryGlance: View {
    let usage: [FamilyUsage]
    @State private var hovered: String?
    var body: some View {
        let top = usage.sorted { $0.memory > $1.memory }.prefix(4)
        VStack(alignment: .leading, spacing: 8) {
            Text("Who holds the memory").font(.callout.weight(.medium))
            StackedBar(parts: usage.map { .init(id: $0.id.rawValue, value: Double($0.memory), color: $0.family.color, label: "\($0.family.title), \($0.memory.memory)") }, height: 10, hovered: $hovered)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 4) {
                ForEach(top) { u in
                    HStack(spacing: 6) { Swatch(color: u.family.color); Text(u.family.title).lineLimit(1); Spacer(minLength: 2); Text(u.memory.memory).foregroundStyle(.secondary).monospacedDigit() }.font(.caption)
                }
            }
        }
    }
}

struct InsightList: View {
    let insights: [Insight]; var compact = false
    /// What the action would do, in full, shown before it happens.
    let explain: (Insight) -> String
    let act: (Insight) -> Void
    @State private var confirming: Insight?
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 0) {
            ForEach(insights) { i in
                let asking = compact && confirming?.id == i.id
                InsightRow(symbol: i.symbol, title: i.title, detail: i.detail, actionTitle: asking ? "" : i.actionTitle, compact: compact) {
                    if case .show = i.action { act(i) } else { confirming = i }
                }
                if asking, let c = confirming { InlineConfirmation(message: explain(c), actionTitle: c.actionTitle) { confirming = nil } act: { act(c); confirming = nil } }
                if !compact, i.id != insights.last?.id { Divider().padding(.leading, 48) }
            }
        }
        // A dialog would hold the popover open after you click elsewhere, so only the window uses one.
        .confirmationDialog(confirming?.title ?? "", isPresented: Binding { !compact && confirming != nil } set: { if !$0 { confirming = nil } }, presenting: confirming) { i in
            Button(i.actionTitle) { act(i) }
        } message: { Text(explain($0)) }
        .onDisappear { confirming = nil }
    }
}

struct InlineConfirmation: View {
    let message: String, actionTitle: String
    let cancel: () -> Void, act: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Cancel", action: cancel).keyboardShortcut(.cancelAction); Button(actionTitle, action: act) }.controlSize(.small)
        }.padding(.leading, 26)
    }
}

struct InsightRow: View {
    let symbol: String, title: String, detail: String, actionTitle: String, compact: Bool
    let action: () -> Void
    var body: some View {
        HStack(alignment: compact ? .firstTextBaseline : .center, spacing: compact ? 8 : 14) {
            Image(systemName: symbol).font(compact ? .callout : .title3).foregroundStyle(.secondary).frame(width: compact ? 18 : 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(compact ? .callout.weight(.medium) : .body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                if !compact { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            if !actionTitle.isEmpty { Button(actionTitle, action: action).controlSize(compact ? .small : .regular) }
        }
        .padding(compact ? 0 : 14)
        .help(compact ? detail : "")
    }
}

struct LiveSessions: View {
    let sessions: [AgentSession], idle: Int
    let open: (String) -> Void
    var body: some View {
        if !sessions.isEmpty || idle > 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text(sessions.isEmpty ? "No agent is working" : "Agents at work").font(.callout.weight(.medium))
                ForEach(sessions.prefix(4)) { s in
                    Button { open(s.id) } label: {
                        HStack(spacing: 6) {
                            StateDot(state: s.state)
                            Text(s.title).lineLimit(1)
                            Spacer(minLength: 6)
                            // A clipped project name says less than none.
                            ViewThatFits(in: .horizontal) { Text(s.projectName).foregroundStyle(.secondary).lineLimit(1).fixedSize(); Color.clear.frame(width: 0, height: 1) }.layoutPriority(-1)
                        }.font(.callout).contentShape(.rect)
                    }.buttonStyle(.plain)
                }
                if idle > 0 { Text("\(idle) more waiting for you").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

struct StateDot: View {
    let state: AgentSession.State
    var body: some View {
        Image(systemName: state == .working ? "circle.fill" : state == .idle ? "circle" : "circle.dotted").font(.system(size: 7)).foregroundStyle(state == .working ? AnyShapeStyle(Color.aqua3) : AnyShapeStyle(.secondary))
            .accessibilityLabel(state == .working ? "Working" : state == .idle ? "Waiting" : "Ended")
    }
}
