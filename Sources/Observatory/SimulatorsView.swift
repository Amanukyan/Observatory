import ObservatoryCore
import SwiftUI

struct SimulatorsView: View {
    let model: AppModel
    @State private var closing: [String]?
    var body: some View {
        let running = model.running, memory = running.reduce(UInt64(0)) { $0 + $1.memory }, size = model.devices.reduce(Int64(0)) { $0 + $1.dataSize }, images = model.runtimes.reduce(Int64(0)) { $0 + $1.size }
        Page(title: running.isEmpty ? "No simulator is running." : "\(running.count) of \(model.devices.count) simulators \(running.count == 1 ? "is" : "are") running.",
             detail: (running.isEmpty ? "" : "They hold \(memory.memory) of memory and use \(running.reduce(0) { $0 + $1.cpu }.cores). ") + "On disk, devices take \(size.size) and \(model.runtimes.count) runtimes take \(images.size).") {
            if !running.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack { Text("Running").font(.headline); Spacer(); let idle = model.idleSimulators; if !idle.isEmpty, idle.count < running.count { Button("Shut Down \(idle.count) Idle") { closing = idle.map(\.udid) }.help(idle.map(\.name).formatted()) }; Button("Shut Down All") { closing = running.map(\.udid) } }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14)], spacing: 14) {
                        ForEach(running.sorted { $0.memory > $1.memory }) { d in
                            RunningCard(name: d.name, kind: "\(d.typeName), \(SimulatorRuntime.title(d.runtimeID))", since: d.bootedSince, cpu: d.cpu, memory: d.memory, apps: d.apps.map(\.name),
                                        link: linkText(d), busy: model.stopping.contains(d.udid)) { model.shutDown([d.udid]) }
                        }
                    }
                }
            }
            ForEach(model.runtimes) { r in
                let devices = model.devices.filter { $0.runtimeID == r.runtimeID }.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
                RuntimeSection(title: r.title, build: r.build, size: r.size, lastUsed: r.lastUsed, devices: devices, stopping: model.stopping, removeRuntime: model.cleanup.first { $0.id == r.id }?.safety == .protected ? nil : { review(r.id) }, shutDown: { model.shutDown([$0]) }, remove: { review($0) })
            }
            let orphans = model.devices.filter { d in !model.runtimes.contains { $0.runtimeID == d.runtimeID } }
            if !orphans.isEmpty { RuntimeSection(title: "Runtime not installed", build: "", size: 0, lastUsed: nil, devices: orphans, stopping: model.stopping, removeRuntime: nil, shutDown: { model.shutDown([$0]) }, remove: { review($0) }) }
        }
        .confirmationDialog("Shut down \(closing?.count ?? 0) simulators?", isPresented: Binding { closing != nil } set: { if !$0 { closing = nil } }, presenting: closing) { ids in
            Button("Shut Down") { model.shutDown(ids) }
        } message: { ids in
            Text("\(model.devices.filter { ids.contains($0.udid) }.map(\.name).formatted()).\n\nTheir apps and data stay. " + (model.inUse(ids) ?? ""))
        }
    }
    /// Recent use protects a simulator from being swept up in a group. Naming one simulator and asking to delete it is a different matter.
    private func review(_ id: String) {
        guard var i = model.cleanup.first(where: { $0.id == id }) else { return }
        if i.kind == .simulatorDevice, model.devices.first(where: { $0.udid == id })?.booted == false { i.safety = .review }
        model.reviewing = .init(items: [i])
    }
    private func linkText(_ d: SimulatorDevice) -> String? {
        let sure = d.links.filter { $0.confidence == .confirmed }, maybe = d.links.filter { $0.confidence == .inferred }
        if let l = sure.first { return "Used by “\(model.session(l.sessionID)?.title ?? "an ended session")”" }
        if maybe.count == 1, let l = maybe.first { return "Probably used by “\(model.session(l.sessionID)?.title ?? "a session")”" }
        return maybe.isEmpty ? nil : "Probably used by \(maybe.count) sessions"
    }
}

struct RunningCard: View {
    let name: String, kind: String, since: Date?, cpu: Double, memory: UInt64, apps: [String], link: String?, busy: Bool
    let shutDown: () -> Void
    @State private var confirming = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) { Text(name).font(.body.weight(.semibold)).lineLimit(1); Text(kind).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if busy { ProgressView().controlSize(.small) } else { Button("Shut down \(name)", systemImage: "power") { confirming = true }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Shut down. Apps and data stay.") }
            }
            HStack(spacing: 14) { Label(memory.memory, systemImage: "memorychip"); Label(cpu.cores, systemImage: "cpu") }.font(.callout).monospacedDigit()
            VStack(alignment: .leading, spacing: 3) {
                Text(apps.isEmpty ? "No app of yours is open" : "Running \(apps.formatted())")
                if let since { Text("Started \(since.ago)") }
                if let link { Text(link).lineLimit(2) }
            }.font(.callout).foregroundStyle(.secondary)
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background.secondary, in: .rect(cornerRadius: 12)).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)) }
        .confirmationDialog("Shut down \(name)?", isPresented: $confirming) { Button("Shut Down", action: shutDown) } message: { Text("Its apps and data stay. " + (link.map { "\($0), which may have to start it again." } ?? "You can start it again from Xcode.")) }
    }
}

struct RuntimeSection: View {
    let title: String, build: String, size: Int64, lastUsed: Date?, devices: [SimulatorDevice], stopping: Set<String>
    let removeRuntime: (() -> Void)?, shutDown: (String) -> Void, remove: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.headline)
                Text([size > 0 ? size.size : "", lastUsed.map { "last used \($0.ago)" } ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if let removeRuntime { Button("Remove Runtime…", action: removeRuntime).buttonStyle(.link) }
            }
            if devices.isEmpty { Text("No simulator uses this runtime.").font(.callout).foregroundStyle(.secondary) } else {
                Panel {
                    VStack(spacing: 0) {
                        ForEach(devices) { d in
                            HStack(spacing: 12) {
                                Image(systemName: d.typeID.contains("iPad") ? "ipad" : d.typeID.contains("Watch") ? "applewatch" : "iphone").foregroundStyle(d.booted ? AnyShapeStyle(Family.simulators.color) : AnyShapeStyle(.secondary)).frame(width: 20)
                                Text(d.name).lineLimit(1)
                                Text(d.typeName == d.name ? "" : d.typeName).foregroundStyle(.secondary).font(.callout).lineLimit(1)
                                Spacer()
                                Text(d.booted ? "Running" : d.lastUsed.map { "Used \($0.ago)" } ?? "No use recorded").foregroundStyle(.secondary).font(.callout)
                                Text(d.dataSize.size).monospacedDigit().frame(width: 76, alignment: .trailing)
                                Menu { if d.booted { Button("Shut Down") { shutDown(d.udid) } }; Button("Delete…") { remove(d.udid) }.disabled(d.booted) } label: { Image(systemName: "ellipsis") }
                                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Actions for \(d.name)")
                            }.padding(.horizontal, 14).padding(.vertical, 8)
                            if d.id != devices.last?.id { Divider().padding(.leading, 46) }
                        }
                    }
                }
            }
        }
    }
}
