import ObservatoryCore
import SwiftUI

extension AppModel.Place {
    var title: String { switch self { case .overview: "Overview"; case .sessions: "Sessions"; case .simulators: "Simulators"; case .storage: "Storage"; case .cleanup: "Cleanup" } }
    var symbol: String { switch self { case .overview: "circle.circle"; case .sessions: "point.3.connected.trianglepath.dotted"; case .simulators: "iphone.gen3"; case .storage: "square.grid.3x3.square"; case .cleanup: "leaf" } }
}

struct MainView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        NavigationSplitView {
            List(selection: Binding { model.place } set: { if let p = $0 { model.place = p } }) {
                ForEach(AppModel.Place.allCases) { p in Label(p.title, systemImage: p.symbol).badge(badge(p)).tag(p) }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .safeAreaInset(edge: .bottom) { SurveyFooter(survey: model.survey, measuredAt: model.storage?.measuredAt, start: model.measureStorage, cancel: model.cancelSurvey) }
        } detail: {
            PlaceView(model: model).navigationTitle(model.place.title).toolbarTitleDisplayMode(.inline)
        }
        .frame(minWidth: 860, minHeight: 560)
        .onAppear { AppWindows.open = openWindow; model.watch("window", true) }
        .sheet(item: $model.reviewing) { r in ReviewSheet(model: model, items: r.items) }
        .alert("That didn't go as planned", isPresented: Binding { model.notice != nil } set: { if !$0 { model.notice = nil } }) { Button("OK") {} } message: { Text(model.notice ?? "") }
    }
    private func badge(_ p: AppModel.Place) -> Text? {
        switch p {
        case .sessions: let n = model.sessions.count { $0.state == .working }; return n > 0 ? Text("\(n)") : nil
        case .simulators: return model.running.isEmpty ? nil : Text("\(model.running.count)")
        case .cleanup: return model.reclaimable > 1_000_000_000 ? Text(model.reclaimable.size) : nil
        default: return nil
        }
    }
}

struct PlaceView: View {
    let model: AppModel
    var body: some View {
        switch model.place {
        case .overview: OverviewView(model: model)
        case .sessions: SessionsView(model: model)
        case .simulators: SimulatorsView(model: model)
        case .storage: StorageView(model: model)
        case .cleanup: CleanupView(model: model)
        }
    }
}

struct SurveyFooter: View {
    let survey: AppModel.SurveyState?, measuredAt: Date?
    let start: () -> Void, cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let s = survey {
                ProgressView(value: Double(s.done), total: Double(max(1, s.total))).controlSize(.small)
                HStack { Text("Measuring, \(s.files.formatted()) files"); Spacer(); Button("Stop", action: cancel).buttonStyle(.plain) }
            } else {
                HStack {
                    Text(measuredAt.map { "Disk measured \($0.ago)" } ?? "Disk not measured yet")
                    Spacer()
                    Button("Measure disk", systemImage: "arrow.clockwise", action: start).labelStyle(.iconOnly).buttonStyle(.plain).help("Measure storage again")
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary).monospacedDigit().padding(.horizontal, 16).padding(.vertical, 12)
    }
}

// MARK: Overview

enum Lens: String, CaseIterable, Identifiable {
    case memory = "Memory", processor = "Processor", energy = "Energy"
    var id: String { rawValue }
    func value(_ u: FamilyUsage) -> Double { switch self { case .memory: Double(u.memory); case .processor: u.cpu; case .energy: u.watts } }
    func value(_ g: ProcGroup) -> Double { switch self { case .memory: Double(g.memory); case .processor: g.cpu; case .energy: g.watts } }
    func text(_ v: Double) -> String { switch self { case .memory: UInt64(max(0, v)).memory; case .processor: v.cores; case .energy: v < 0.05 ? "—" : "\(v.formatted(.number.precision(.fractionLength(1)))) W" } }
}

struct OverviewView: View {
    let model: AppModel
    @State private var lens = Lens.memory
    @State private var hovered: String?
    @State private var expanded: Family?

    var body: some View {
        Page(title: model.verdict.headline, detail: model.verdict.detail) {
            if !model.insights.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle(title: "Worth a look")
                    Panel { InsightList(insights: model.insights, explain: model.consequence) { model.act($0) } }
                }
            }
            if !model.mayLookInside { LookInside { model.lookInside() } }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Who is using what").font(.headline)
                    Spacer()
                    Picker("Show", selection: $lens) { ForEach(Lens.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                StackedBar(parts: model.usage.map { .init(id: $0.id.rawValue, value: lens.value($0), color: $0.family.color, label: "\($0.family.title), \(lens.text(lens.value($0)))") }, height: 22, hovered: $hovered)
                VStack(spacing: 0) {
                    ForEach(model.usage.sorted { lens.value($0) > lens.value($1) }) { u in
                        FamilyRow(family: u.family, count: u.count, value: lens.text(lens.value(u)), dimmed: hovered != nil && hovered != u.id.rawValue, expanded: expanded == u.family) {
                            withAnimation(.smooth(duration: 0.25)) { expanded = expanded == u.family ? nil : u.family }
                        }
                        .onHover { hovered = $0 ? u.id.rawValue : nil }
                        if expanded == u.family { GroupRows(groups: (model.groups[u.family] ?? []).sorted { lens.value($0) > lens.value($1) }.prefix(6).map { $0 }, lens: lens) }
                    }
                }
                Text(lens == .energy ? "Processor energy as macOS estimates it. Screen, radios and most of the graphics work aren't included." : lens == .memory ? "Memory each process is accountable for, including what is compressed or in swap, so the total can exceed what's installed." : "Averaged over the last few seconds.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.history.count > 3 {
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle(title: "Since you started watching", note: "\(model.system.swapUsed.memory) in swap")
                    HStack(spacing: 16) {
                        Trace(title: "Processor", points: model.history.map { ($0.date, $0.cpu) }, color: .blue1)
                        Trace(title: "Memory", points: model.history.map { ($0.date, $0.memory) }, color: .blue1)
                    }
                }
            }
        }
    }
}

/// Says what will be read before macOS asks, so its dialog isn't a surprise.
struct LookInside: View {
    let allow: () -> Void
    var body: some View {
        Panel {
            HStack(spacing: 14) {
                Image(systemName: "folder.badge.questionmark").font(.title3).foregroundStyle(.secondary).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your project folders are still closed").fontWeight(.medium)
                    Text("Branches, worktrees and unsaved work come from folders macOS guards, such as Desktop. It will ask you first.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Look Inside…", action: allow)
            }.padding(14)
        }
    }
}

struct FamilyRow: View {
    let family: Family, count: Int, value: String, dimmed: Bool, expanded: Bool
    let toggle: () -> Void
    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(expanded ? 90 : 0))
                Swatch(color: family.color)
                Text(family.title)
                Text("\(count)").foregroundStyle(.secondary).font(.callout).monospacedDigit().help("\(count) processes")
                Spacer()
                Text(value).monospacedDigit()
            }
            .padding(.vertical, 7).contentShape(.rect).opacity(dimmed ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityHint(expanded ? "Hides processes" : "Shows the largest processes")
    }
}

struct GroupRows: View {
    let groups: [ProcGroup], lens: Lens
    var body: some View {
        VStack(spacing: 5) {
            ForEach(groups) { g in
                HStack {
                    Text(g.name).lineLimit(1).truncationMode(.middle)
                    if g.count > 1 { Text("×\(g.count)").foregroundStyle(.tertiary) }
                    if g.partial, lens == .memory { Image(systemName: "info.circle").foregroundStyle(.tertiary).help("Owned by the system, so macOS only shares its resident size") }
                    Spacer()
                    Text(lens.text(lens.value(g))).monospacedDigit()
                }
            }
        }
        .font(.callout).foregroundStyle(.secondary).padding(.leading, 40).padding(.bottom, 10).transition(.opacity)
    }
}

/// One measure over time on its own 0–100% scale.
struct Trace: View {
    let title: String, points: [(Date, Double)], color: Color
    @State private var at: CGFloat?
    var body: some View {
        let first = points.first?.0 ?? .now, span = max(1, (points.last?.0 ?? .now).timeIntervalSince(first))
        let pick = at.flatMap { f in points.min { abs($0.0.timeIntervalSince(first) / span - f) < abs($1.0.timeIntervalSince(first) / span - f) } }
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title).foregroundStyle(.secondary); Spacer(); if let pick { Text(pick.0.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary) }; Text((pick ?? points.last)?.1.formatted(.percent.precision(.fractionLength(0))) ?? "").monospacedDigit() }.font(.callout)
            GeometryReader { g in
                let line = Path { p in
                    for (i, v) in points.enumerated() {
                        let pt = CGPoint(x: g.size.width * v.0.timeIntervalSince(first) / span, y: g.size.height * (1 - min(1, v.1)))
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                }
                var area: Path { var a = line; a.addLine(to: CGPoint(x: g.size.width, y: g.size.height)); a.addLine(to: CGPoint(x: 0, y: g.size.height)); a.closeSubpath(); return a }
                Path { p in for f in [0.0, 0.5, 1] { p.move(to: CGPoint(x: 0, y: g.size.height * f)); p.addLine(to: CGPoint(x: g.size.width, y: g.size.height * f)) } }.stroke(.separator.opacity(0.6), lineWidth: 1)
                area.fill(color.opacity(0.1))
                line.stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                if let pick {
                    let x = g.size.width * pick.0.timeIntervalSince(first) / span
                    Path { p in p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: g.size.height)) }.stroke(.secondary, lineWidth: 1)
                    Circle().fill(color).stroke(.background, lineWidth: 2).frame(width: 9, height: 9).position(x: x, y: g.size.height * (1 - min(1, pick.1)))
                }
                Color.clear.contentShape(.rect).onContinuousHover { if case .active(let p) = $0 { at = p.x / g.size.width } else { at = nil } }
            }
            .frame(height: 76)
        }
        .padding(14)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .ignore).accessibilityLabel("\(title) \(points.last?.1.formatted(.percent.precision(.fractionLength(0))) ?? "")")
    }
}
