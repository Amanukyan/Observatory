import ObservatoryCore
import SwiftUI

struct Tile: Identifiable, Equatable { let id: String, title: String, bytes: Int64, recoverable: Int64, changed: Date?, color: Color, opens: Bool, note: String }

struct StorageView: View {
    let model: AppModel
    enum Mode: String, CaseIterable, Identifiable { case kind = "Kind", project = "Project", age = "Last changed"; var id: String { rawValue } }
    @State private var mode = Mode.kind
    @State private var trail: [String] = []
    @State private var hovered: String?

    var body: some View {
        if let s = model.storage, !s.branches.isEmpty {
            let tiles = tiles(s), total = tiles.reduce(Int64(0)) { $0 + $1.bytes }, back = tiles.reduce(Int64(0)) { $0 + $1.recoverable }
            let used = model.system.diskTotal - model.system.diskFree, images = model.runtimes.reduce(Int64(0)) { $0 + $1.size }
            Page(title: headline(tiles, total), detail: detail(tiles, total, back)) {
                let shut = s.branches.filter { $0.node.measure.files == 0 && $0.node.measure.unreadable > 0 }
                if trail.isEmpty, !shut.isEmpty {
                    Panel { HStack {
                        Text("macOS didn't let Observatory into \(shut.map(\.root.title).formatted()), so \(shut.count == 1 ? "it isn't" : "they aren't") counted here."); Spacer()
                        Button("Open Privacy Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!) }
                    }.padding(14) }
                }
                if trail.isEmpty, mode == .kind { DiskBar(snapshot: s, runtimes: images, used: used, free: model.system.diskFree) }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Crumbs(trail: trail.map { (id: $0, title: name($0, s)) }, root: mode == .kind ? "Everything measured" : "All projects") { n in withAnimation(.smooth(duration: 0.3)) { trail = Array(trail.prefix(n)) } }
                        Spacer()
                        Picker("Group by", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    Treemap(tiles: tiles, hovered: $hovered) { open($0) }.frame(height: 320)
                    TileList(tiles: tiles, total: total, hovered: $hovered, open: open)
                }
            }
            .onChange(of: mode) { trail = [] }
        } else {
            ContentUnavailableView {
                Label("Your disk hasn't been measured", systemImage: "square.grid.3x3.square")
            } description: { Text("Observatory reads folder sizes in your projects, Xcode, simulators and AI tools. It opens no files. macOS may ask for access to your Desktop.") } actions: {
                Button("Measure Disk") { model.measureStorage() }.buttonStyle(.glassProminent).disabled(model.survey != nil)
            }
        }
    }

    private func open(_ t: Tile) { if t.opens { withAnimation(.smooth(duration: 0.3)) { trail.append(t.id) }; hovered = nil } else if t.id.hasPrefix("/") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: t.id)]) } }
    private func name(_ id: String, _ s: StorageSnapshot) -> String { StorageCategory(rawValue: id)?.title ?? s.branches.first { $0.id == id }?.root.title ?? (id as NSString).lastPathComponent }
    private func headline(_ t: [Tile], _ total: Int64) -> String {
        guard let top = t.first else { return "Nothing here." }
        return trail.isEmpty ? "\(top.title) \(top.title.hasSuffix("s") ? "take" : "takes") the most space." : "\(name(trail.last!, model.storage!)) holds \(total.size)."
    }
    private func detail(_ t: [Tile], _ total: Int64, _ back: Int64) -> String {
        if trail.isEmpty { return "\(total.size) in \(mode == .kind ? "the places developer tools fill up" : "\(t.count) projects"). Sizes are what each folder occupies." }
        if total - back > max(1_000_000_000, total / 20) { return "Deleting all of it would free \(back.size). The rest is shared with copies elsewhere." }
        return t.count > 1 ? "Mostly \(t.prefix(2).map(\.title).formatted())." : ""
    }

    private func tiles(_ s: StorageSnapshot) -> [Tile] {
        let out: [Tile]
        if let last = trail.last {
            // Inside one kind, colour has nothing left to tell apart, so it steps back.
            let color = (StorageCategory(rawValue: trail[0]) ?? .projects).color.opacity(0.5)
            if let c = StorageCategory(rawValue: last) {
                out = s.branches.filter { $0.root.category == c }.map { tile($0.node, title: $0.root.title, color) } + (c == .simulators ? [runtimes()] : [])
            } else if let n = find(last, s) {
                out = n.children.map { tile($0, title: label($0), color) } + (n.folded.allocated > 0 ? [Tile(id: "rest", title: "Smaller items", bytes: n.folded.allocated + loose(n), recoverable: n.folded.recoverable, changed: n.folded.newest, color: .quiet, opens: false, note: "")] : [])
            } else { out = [] }
        } else {
            switch mode {
            case .kind:
                out = StorageCategory.allCases.map { c in
                    var m = s.branches.filter { $0.root.category == c }.reduce(into: Measure()) { $0.allocated += $1.node.measure.allocated; $0.recoverable += $1.node.measure.recoverable }
                    if c == .simulators { m.allocated += runtimes().bytes; m.recoverable += runtimes().bytes }
                    return Tile(id: c.rawValue, title: c.title, bytes: m.allocated, recoverable: m.recoverable, changed: nil, color: c.color, opens: true, note: "")
                }
            case .project: out = s.projects.map { tile($0, title: $0.name, StorageCategory.projects.color.opacity(0.5)) }
            case .age:
                let bands: [(String, Double)] = [("This week", 7), ("This month", 31), ("Last three months", 92), ("Older", .infinity)]
                return bands.enumerated().flatMap { i, b in
                    s.projects.filter { p in let d = -(p.measure.newest ?? .distantPast).timeIntervalSinceNow / 86_400; return d < b.1 && (i == 0 || d >= bands[i - 1].1) }.map { p in
                        var t = tile(p, title: p.name, StorageCategory.projects.color.opacity([1, 0.65, 0.4, 0.2][i])); t = Tile(id: t.id, title: t.title, bytes: t.bytes, recoverable: t.recoverable, changed: t.changed, color: t.color, opens: t.opens, note: b.0); return t
                    }
                }.sorted { $0.bytes > $1.bytes }
            }
        }
        return out.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
    }
    private func loose(_ n: StorageNode) -> Int64 { max(0, n.measure.allocated - n.children.reduce(0) { $0 + $1.measure.allocated } - n.folded.allocated) }
    private func runtimes() -> Tile { let b = model.runtimes.reduce(Int64(0)) { $0 + $1.size }; return Tile(id: "runtimes", title: "Runtimes", bytes: b, recoverable: b, changed: nil, color: StorageCategory.simulators.color, opens: false, note: "\(model.runtimes.count) installed") }
    private func label(_ n: StorageNode) -> String { model.devices.first { $0.udid == n.name }?.name ?? model.sessions.first { $0.id == n.name }?.title ?? n.name }
    private func tile(_ n: StorageNode, title: String, _ c: Color) -> Tile {
        Tile(id: n.path, title: title, bytes: n.measure.allocated, recoverable: n.measure.recoverable, changed: n.measure.newest, color: c, opens: !n.children.isEmpty, note: n.artifact != nil ? "Can be rebuilt" : n.measure.works > 20 ? "\(n.measure.works.formatted()) media files" : "")
    }
    private func find(_ path: String, _ s: StorageSnapshot) -> StorageNode? {
        func go(_ n: StorageNode) -> StorageNode? { n.path == path ? n : path.hasPrefix(n.path + "/") ? n.children.lazy.compactMap(go).first : nil }
        return s.branches.lazy.compactMap { go($0.node) }.first
    }
}

struct Crumbs: View {
    let trail: [(id: String, title: String)], root: String
    let go: (Int) -> Void
    var body: some View {
        HStack(spacing: 6) {
            if trail.isEmpty { Text(root) } else { Button(root) { go(0) }.foregroundStyle(.secondary) }
            ForEach(Array(trail.suffix(3).enumerated()), id: \.element.id) { i, t in
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                if t.id == trail.last?.id { Text(t.title).lineLimit(1) } else { Button(t.title) { go(trail.count - min(3, trail.count) + i + 1) }.foregroundStyle(.secondary).lineLimit(1) }
            }
        }.buttonStyle(.plain).font(.headline)
    }
}

struct DiskBar: View {
    let snapshot: StorageSnapshot, runtimes: Int64, used: Int64, free: Int64
    @State private var hovered: String?
    var body: some View {
        let sums = StorageCategory.allCases.map { c in (c, snapshot.branches.filter { $0.root.category == c }.reduce(Int64(0)) { $0 + $1.node.measure.recoverable } + (c == .simulators ? runtimes : 0)) }
        let rest = max(0, used - sums.reduce(0) { $0 + $1.1 })
        VStack(alignment: .leading, spacing: 9) {
            StackedBar(parts: sums.map { .init(id: $0.0.id, value: Double($0.1), color: $0.0.color, label: "\($0.0.title), \($0.1.size)") } + [.init(id: "rest", value: Double(rest), color: .quiet, label: "Not measured, \(rest.size)"), .init(id: "free", value: Double(free), color: .primary.opacity(0.07), label: "Free, \(free.size)")], height: 22, hovered: $hovered)
            HStack(spacing: 14) {
                ForEach(sums, id: \.0) { c, _ in HStack(spacing: 5) { Swatch(color: c.color); Text(c.title) } }
                HStack(spacing: 5) { Swatch(color: .quiet); Text("Not measured \(rest.size)") }.help("macOS, apps, photos and other folders Observatory doesn't look into")
                Spacer(minLength: 0)
                Text("\(free.size) free")
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct Treemap: View {
    let tiles: [Tile]; @Binding var hovered: String?
    let open: (Tile) -> Void
    @Environment(\.self) private var environment
    var body: some View {
        GeometryReader { g in
            let shown = Array(tiles.prefix(40)), rects = Squarify.layout(shown.map { Double($0.bytes) }, in: CGRect(origin: .zero, size: g.size))
            ForEach(Array(zip(shown, rects)), id: \.0.id) { t, r in
                let w = max(0, r.width - 2), h = max(0, r.height - 2)
                Button { open(t) } label: {
                    RoundedRectangle(cornerRadius: min(6, min(w, h) / 3)).fill(t.color.opacity(hovered == nil || hovered == t.id ? 1 : 0.5))
                        .overlay(alignment: .topLeading) {
                            if w > 64, h > 22 {
                                VStack(alignment: .leading, spacing: 1) { Text(t.title).font(.callout.weight(.semibold)).lineLimit(1); if h > 42 { Text(t.bytes.size).font(.caption).monospacedDigit().opacity(0.85) } }
                                    .foregroundStyle(t.color.ink(in: environment)).padding(.horizontal, 9).padding(.vertical, h > 42 ? 8 : 3)
                            }
                        }
                }
                .buttonStyle(.plain).frame(width: w, height: h).position(x: r.midX, y: r.midY).onHover { hovered = $0 ? t.id : (hovered == t.id ? nil : hovered) }
                .help("\(t.title), \(t.bytes.size)").accessibilityLabel("\(t.title), \(t.bytes.size)").transition(.opacity.combined(with: .scale(0.97)))
            }
        }
        .animation(.smooth(duration: 0.2), value: hovered)
    }
}

struct TileList: View {
    let tiles: [Tile], total: Int64; @Binding var hovered: String?
    let open: (Tile) -> Void
    var body: some View {
        VStack(spacing: 0) {
            ForEach(tiles.prefix(60)) { t in
                Button { open(t) } label: {
                    HStack(spacing: 10) {
                        Swatch(color: t.color)
                        Text(t.title).lineLimit(1).truncationMode(.middle)
                        if !t.note.isEmpty { Tag(text: t.note) }
                        if t.bytes - t.recoverable > max(50_000_000, t.bytes / 20) { Tag(text: "\(t.recoverable.size) unshared", symbol: "square.on.square").help("The rest is shared with copies elsewhere, so deleting this alone frees only the unshared part.") }
                        Spacer()
                        if let c = t.changed { Text("Changed \(c.ago)").font(.callout).foregroundStyle(.secondary) }
                        Text(t.bytes.size).monospacedDigit().frame(width: 84, alignment: .trailing)
                        Image(systemName: t.opens ? "chevron.right" : "magnifyingglass").font(.caption).foregroundStyle(.tertiary).frame(width: 12).opacity(t.opens || t.id.hasPrefix("/") ? 1 : 0)
                    }.padding(.vertical, 7).contentShape(.rect).opacity(hovered == nil || hovered == t.id ? 1 : 0.55)
                }.buttonStyle(.plain).onHover { hovered = $0 ? t.id : nil }
                Divider()
            }
        }
    }
}
