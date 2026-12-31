import ObservatoryCore
import ServiceManagement
import SwiftUI

struct CleanupView: View {
    let model: AppModel
    @State private var chosen: Set<String> = []
    @State private var open: String?
    @State private var showHistory = false

    var body: some View {
        let items = model.cleanup, picked = CleanupPlanner.withoutNested(items.filter { chosen.contains($0.id) })
        // The bar sits under the list, never over it, so a press meant for it can't land on a row.
        VStack(spacing: 0) {
            Page(title: model.reclaimable > 0 ? "\(model.reclaimable.size) can come back safely." : "Nothing obvious to clean.",
                 detail: "That counts only build output and caches that tools make again. Everything else is listed for you to judge, and nothing is removed until you review it.") {
                if model.storage == nil {
                    Panel { HStack { Text("Measure the disk to find build output, caches and scratch files."); Spacer(); Button("Measure Disk") { model.measureStorage() }.disabled(model.survey != nil) }.padding(14) }
                }
                ForEach(Safety.allCases) { safety in
                    let list = items.filter { $0.safety == safety }
                    if !list.isEmpty { SafetySection(safety: safety, items: list, chosen: $chosen, open: $open) }
                }
            }
            if !picked.isEmpty {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 16) {
                        Text("\(picked.count) chosen, \(picked.reduce(Int64(0)) { $0 + $1.recoverable }.size)").monospacedDigit().contentTransition(.numericText())
                        Spacer()
                        Button("Clear") { chosen = [] }
                        Button("Review…") { model.reviewing = .init(items: picked) }.buttonStyle(.borderedProminent).keyboardShortcut(.return)
                    }.padding(.horizontal, 36).padding(.vertical, 12)
                }.background(.bar).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.25), value: picked.isEmpty)
        .toolbar { ToolbarItem { Button("History", systemImage: "clock.arrow.circlepath") { showHistory = true }.popover(isPresented: $showHistory, arrowEdge: .bottom) { HistoryView(entries: model.journal) { model.putBack($0) } } } }
        .onChange(of: model.cleanup.map(\.id)) { _, ids in chosen.formIntersection(ids) }
    }
}

struct SafetySection: View {
    let safety: Safety, items: [CleanupItem]
    @Binding var chosen: Set<String>; @Binding var open: String?
    @State private var expanded: Set<CleanupKind> = []
    @State private var shown = false
    private var about: String {
        switch safety {
        case .regenerable: "Tools make these again. Choosing a group is fine."
        case .review: "Probably unneeded, but only you know."
        case .valuable: "Holds media, documents or release builds. Look inside first."
        case .protected: "Running, recently changed, or holding unsaved work. These can't be chosen."
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) { Image(systemName: safety.symbol).frame(width: 20); Text(safety.title) }.font(.headline)
            Text(about).font(.callout).foregroundStyle(.secondary)
            Panel {
                VStack(spacing: 0) {
                    let kinds = CleanupKind.allCases.map { k in (k, items.filter { $0.kind == k }) }.filter { !$0.1.isEmpty }.sorted { $0.1.reduce(0) { $0 + $1.recoverable } > $1.1.reduce(0) { $0 + $1.recoverable } }
                    ForEach(kinds, id: \.0) { kind, list in
                        KindHeader(title: kind.title, count: list.count, bytes: CleanupPlanner.withoutNested(list).reduce(0) { $0 + $1.recoverable }, expanded: expanded.contains(kind),
                                   state: safety == .protected ? nil : list.allSatisfy { chosen.contains($0.id) } ? true : list.contains { chosen.contains($0.id) } ? nil : false, selectable: safety != .protected,
                                   toggle: { withAnimation(.smooth(duration: 0.25)) { if !expanded.insert(kind).inserted { expanded.remove(kind) } } },
                                   choose: { on in if on { chosen.formUnion(list.map(\.id)) } else { chosen.subtract(list.map(\.id)) } })
                        if expanded.contains(kind) {
                            ForEach(list.prefix(shown ? 500 : 12)) { i in
                                ItemRow(item: i, chosen: chosen.contains(i.id), open: open == i.id, choose: { if $0 { chosen.insert(i.id) } else { chosen.remove(i.id) } }) { withAnimation(.smooth(duration: 0.2)) { open = open == i.id ? nil : i.id } }
                            }
                            if list.count > 12, !shown { Button("Show \(list.count - 12) more") { shown = true }.buttonStyle(.link).padding(.vertical, 8).frame(maxWidth: .infinity) }
                        }
                        if kind != kinds.last?.0 { Divider() }
                    }
                }
            }
        }
    }
}

struct KindHeader: View {
    let title: String, count: Int, bytes: Int64, expanded: Bool, state: Bool?, selectable: Bool
    let toggle: () -> Void, choose: (Bool) -> Void
    var body: some View {
        HStack(spacing: 10) {
            if selectable {
                Button { choose(state != true) } label: { Image(systemName: state == true ? "checkmark.square.fill" : state == nil ? "minus.square.fill" : "square").foregroundStyle(state == false ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint)) }.buttonStyle(.plain).accessibilityLabel("Choose all \(title)")
            }
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Text(title).fontWeight(.medium); Text("\(count)").foregroundStyle(.secondary)
                    Spacer(); Text(bytes.size).monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(expanded ? 90 : 0))
                }.contentShape(.rect)
            }.buttonStyle(.plain)
        }.padding(.horizontal, 14).padding(.vertical, 11)
    }
}

struct ItemRow: View {
    let item: CleanupItem, chosen: Bool, open: Bool
    let choose: (Bool) -> Void, toggle: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if item.safety != .protected { Toggle(item.title, isOn: Binding { chosen } set: { choose($0) }).labelsHidden().toggleStyle(.checkbox) }
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        Text(item.title).lineLimit(1).truncationMode(.middle)
                        if let o = item.owner, o != item.title { Text(o).foregroundStyle(.secondary).font(.callout).lineLimit(1) }
                        Spacer()
                        if item.safety == .protected { Text(item.reasons.last ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1) } else if let d = item.lastUsed { Text("\(item.lastUsedLabel) \(d.ago)").font(.callout).foregroundStyle(.secondary) }
                        Text(item.recoverable.size).monospacedDigit().frame(width: 78, alignment: .trailing)
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
            }
            if open { ItemFacts(item: item).transition(.opacity) }
        }.padding(.leading, 34).padding(.trailing, 36).padding(.vertical, 6)
    }
}

struct ItemFacts: View {
    let item: CleanupItem
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.consequence)
            ForEach(item.reasons, id: \.self) { Label($0, systemImage: "circle.fill").labelStyle(Bullet()) }
            if item.allocated - item.recoverable > 50_000_000 { Label("It occupies \(item.allocated.size), but \((item.allocated - item.recoverable).size) is shared with copies elsewhere", systemImage: "circle.fill").labelStyle(Bullet()) }
            if let p = item.location { Button((p as NSString).abbreviatingWithTildeInPath) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }.buttonStyle(.link).lineLimit(1).truncationMode(.middle).help("Show in Finder") }
        }.font(.callout).foregroundStyle(.secondary).padding(.leading, 26).padding(.bottom, 6)
    }
}
struct Bullet: LabelStyle { func makeBody(configuration c: Configuration) -> some View { HStack(alignment: .firstTextBaseline, spacing: 7) { c.icon.font(.system(size: 4)); c.title } } }

/// Dry run first, then a button that says exactly what it will do.
struct ReviewSheet: View {
    let model: AppModel, items: [CleanupItem]
    @Environment(\.dismiss) private var dismiss
    @State private var checks: [String: CleanupEngine.Check] = [:]
    @State private var results: [String: JournalEntry] = [:]
    @State private var phase = Phase.checking
    enum Phase { case checking, ready, working, done }

    var body: some View {
        let ready = items.filter { checks[$0.id] == .ready }, toTrash = ready.filter(\.method.isReversible), forGood = ready.filter { !$0.method.isReversible }
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title(ready)).font(.title2.weight(.semibold))
                Text(phase == .done ? doneText : explain(toTrash.count, forGood.count)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(spacing: 0) { ForEach(items) { i in ReviewRow(title: i.title, consequence: i.consequence, place: place(i), bytes: i.recoverable, check: checks[i.id], result: results[i.id]); Divider() } }
            }.frame(minHeight: 120, maxHeight: 340)
            HStack {
                if phase == .checking || phase == .working { ProgressView().controlSize(.small); Text(phase == .checking ? "Checking what's in use…" : "Working…").foregroundStyle(.secondary) }
                Spacer()
                if phase == .done { Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) } else {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(phase == .working)
                    // Never the default button, so Return can't delete anything.
                    Button(verb(toTrash.count, forGood.count), role: forGood.isEmpty ? nil : .destructive) {
                        phase = .working
                        Task { await model.perform(ready) { i, e in withAnimation { results[i.id] = e } }; phase = .done }
                    }.disabled(phase != .ready || ready.isEmpty)
                }
            }
        }
        .padding(24).frame(width: 600).interactiveDismissDisabled(phase == .working)
        .task {
            for i in items { let c = await model.check(i); withAnimation(.smooth) { checks[i.id] = c } }
            phase = .ready
        }
    }
    private func place(_ i: CleanupItem) -> String {
        if let l = i.location { return (l as NSString).abbreviatingWithTildeInPath }
        return [i.owner, i.lastUsed.map { "\(i.lastUsedLabel.lowercased()) \($0.ago)" }].compactMap(\.self).joined(separator: ", ")
    }
    private func title(_ r: [CleanupItem]) -> String { phase == .done ? "Finished" : phase == .checking ? "Looking before touching anything" : r.isEmpty ? "Nothing here can be removed now" : "\(r.count) item\(r.count == 1 ? "" : "s"), \(r.reduce(Int64(0)) { $0 + $1.recoverable }.size)" }
    private func explain(_ t: Int, _ g: Int) -> String {
        var s: [String] = []
        if t > 0 { s.append("\(t) move\(t == 1 ? "s" : "") to the Trash, where you can put \(t == 1 ? "it" : "them") back. The space returns when you empty the Trash.") }
        if g > 0 { s.append("\(g) \(g == 1 ? "is" : "are") deleted for good and can't be undone.") }
        return s.isEmpty ? "Each item is checked for open files, running processes and unsaved work." : s.joined(separator: " ")
    }
    private func verb(_ t: Int, _ g: Int) -> String { g == 0 ? "Move \(t) to Trash" : t == 0 ? "Delete \(g) for Good" : "Move \(t) to Trash, Delete \(g) for Good" }
    private var doneText: String {
        let ok = results.values.filter { $0.outcome == .trashed || $0.outcome == .removed }, skipped = items.count - ok.count
        return "\(ok.count) removed" + (skipped > 0 ? ", \(skipped) left alone." : ".") + " Everything is recorded in History."
    }
}

struct ReviewRow: View {
    let title: String, consequence: String, place: String, bytes: Int64, check: CleanupEngine.Check?, result: JournalEntry?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                switch (result?.outcome, check) {
                case (.trashed?, _), (.removed?, _): Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.good)
                case (.some, _): Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warn)
                case (nil, .ready?): Image(systemName: "circle").foregroundStyle(.secondary)
                case (nil, .blocked?): Image(systemName: "lock.fill").foregroundStyle(.secondary)
                case (nil, nil): Image(systemName: "ellipsis").foregroundStyle(.tertiary)
                }
            }.frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(place).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(place)
                Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Text(bytes.size).monospacedDigit().foregroundStyle(blocked ? .tertiary : .primary)
        }.padding(.vertical, 9).opacity(blocked ? 0.7 : 1)
    }
    private var blocked: Bool { if case .blocked = check { true } else { false } }
    private var note: String { if let n = result?.note { return n }; if case .blocked(let w) = check { return "Left alone. \(w)." }; return consequence }
}

struct HistoryView: View {
    let entries: [JournalEntry]
    let putBack: (JournalEntry) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("History").font(.headline)
            if entries.isEmpty { Text("Nothing has been removed yet.").foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entries.prefix(100)) { e in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) { Text(e.title).lineLimit(1); Text("\(word(e.outcome)) \(e.date.ago)" + (e.note.map { ". \($0)" } ?? "")).font(.callout).foregroundStyle(.secondary) }
                            Spacer()
                            if e.outcome == .trashed, let p = e.trashedTo, FileManager.default.fileExists(atPath: p) { Button("Put Back") { putBack(e) }.controlSize(.small) } else if e.bytes > 0 { Text(e.bytes.size).foregroundStyle(.secondary).monospacedDigit() }
                        }
                    }
                }
            }.frame(maxHeight: 320)
        }.padding(18).frame(width: 400)
    }
    private func word(_ o: JournalEntry.Outcome) -> String { switch o { case .removed: "Deleted"; case .trashed: "Moved to Trash"; case .skipped: "Left alone"; case .failed: "Failed"; case .restored: "Put back"; case .stopped: "Stopped"; case .shutDown: "Shut down" } }
}

struct SettingsView: View {
    let model: AppModel
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var folders: [String] = []
    var body: some View {
        Form {
            Toggle("Open at login", isOn: $atLogin).onChange(of: atLogin) { _, on in
                do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { atLogin = SMAppService.mainApp.status == .enabled }
            }
            Section {
                ForEach(folders, id: \.self) { f in HStack { Text((f as NSString).abbreviatingWithTildeInPath); Spacer(); Button("Remove", systemImage: "minus.circle") { save(folders.filter { $0 != f }) }.labelStyle(.iconOnly).buttonStyle(.plain) } }
                Button("Add Folder…") {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                    if p.runModal() == .OK, let u = p.url { save(folders + [u.path]) }
                }
            } header: { Text("Where your projects are") } footer: { Text("Everything Observatory learns stays on this Mac. It makes no network connections.").foregroundStyle(.secondary) }
        }
        .formStyle(.grouped).frame(width: 460, height: 340)
        .onAppear { folders = model.roots.filter { $0.category == .projects }.map(\.path) }
    }
    private func save(_ f: [String]) { folders = f; model.projectFolders = f }
}
