import AppKit
import ObservatoryCore
import SwiftUI

extension Color {
    init(light: UInt32, dark: UInt32) {
        func ns(_ h: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
        let l = ns(light), d = ns(dark)
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l })
    }
    // In this order, neighbours in a bar stay apart for colour-blind readers in both appearances. Map tiles can touch in any order, so they carry their names.
    static let blue1 = Color(light: 0x257de0, dark: 0x338ced), orange2 = Color(light: 0xf47230, dark: 0xe76624), aqua3 = Color(light: 0x00b894, dark: 0x00a888)
    static let yellow4 = Color(light: 0xf2a600, dark: 0xd28e05), magenta5 = Color(light: 0xee7fac, dark: 0xe24d8b), green6 = Color(light: 0x008a17, dark: 0x0aac23)
    static let violet7 = Color(light: 0x6a4ce2, dark: 0x9887ef), quiet = Color(light: 0xb4b4b8, dark: 0x5c5c61)
    static let warn = Color(light: 0xfbb315, dark: 0xfbb315), serious = Color(light: 0xf18a59, dark: 0xf18a59), critical = Color(light: 0xdc3c3d, dark: 0xdc3c3d), good = Color(light: 0x0aac23, dark: 0x0aac23)
}

extension Color {
    /// Black or white, whichever reads better on this colour over the window background.
    func ink(in e: EnvironmentValues) -> Color {
        let c = resolve(in: e), a = Double(c.opacity), under = e.colorScheme == .dark ? 0.013 : 1.0
        let l = (0.2126 * Double(c.linearRed) + 0.7152 * Double(c.linearGreen) + 0.0722 * Double(c.linearBlue)) * a + under * (1 - a)
        return 1.05 / (l + 0.05) >= 4 ? .white : .black.opacity(0.85)
    }
}

extension Family {
    var color: Color {
        switch self {
        case .simulators: .blue1
        case .builds: .orange2
        case .agents: .aqua3
        case .servers: .yellow4
        case .browsers: .magenta5
        case .xcode: .green6
        case .apps: .violet7
        case .system: .quiet
        }
    }
}
extension StorageCategory {
    var color: Color {
        switch self {
        case .projects: .magenta5
        case .simulators: .blue1
        case .scratch: .orange2
        case .agents: .aqua3
        case .xcode: .green6
        case .packages: .yellow4
        }
    }
}
extension Verdict.Level {
    var color: Color { switch self { case .calm: .good; case .busy: .blue1; case .strained: .warn; case .critical: .critical } }
    var symbol: String { switch self { case .calm: "checkmark.circle.fill"; case .busy: "gauge.with.dots.needle.50percent"; case .strained: "exclamationmark.triangle.fill"; case .critical: "exclamationmark.octagon.fill" } }
    var word: String { switch self { case .calm: "Calm"; case .busy: "Busy"; case .strained: "Strained"; case .critical: "Overloaded" } }
}
extension Safety {
    var symbol: String { switch self { case .regenerable: "arrow.triangle.2.circlepath"; case .review: "eye"; case .valuable: "star"; case .protected: "lock" } }
}

extension Int64 { var size: String { Bytes.disk(self) } }
extension UInt64 { var memory: String { Bytes.memory(self) } }
extension Double {
    /// Percent of one core, said the way people think about it.
    var cores: String { self < 10 ? "idle" : self < 95 ? "\(Int(rounded()))% of a core" : "\((self / 100).formatted(.number.precision(.fractionLength(1)))) cores" }
}
extension Date { var ago: String { formatted(.relative(presentation: .named)) } }
func duration(since d: Date) -> String {
    Duration.seconds(max(60, -d.timeIntervalSinceNow)).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 1))
}

/// Parts of a whole. Neighbours are separated by a gap, not a line.
struct StackedBar: View {
    struct Part: Identifiable, Equatable { let id: String; let value: Double; let color: Color; let label: String }
    let parts: [Part]
    var height: CGFloat = 14
    @Binding var hovered: String?

    var body: some View {
        GeometryReader { g in
            let shown = parts.filter { $0.value > 0 }, total = max(shown.reduce(0) { $0 + $1.value }, .ulpOfOne)
            let room = g.size.width - CGFloat(max(0, shown.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(shown) { p in
                    Rectangle().fill(p.color).opacity(hovered == nil || hovered == p.id ? 1 : 0.3)
                        .frame(width: max(2, room * p.value / total))
                        .onHover { hovered = $0 ? p.id : (hovered == p.id ? nil : hovered) }
                        .help(p.label)
                }
            }
        }
        .frame(height: height)
        .clipShape(.rect(cornerRadius: 4))
        .animation(.smooth(duration: 0.4), value: parts)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parts.map(\.label).formatted())
    }
}

struct MeterRow: View {
    let title: String, value: String, fraction: Double, alert: Bool
    var body: some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(.secondary).frame(width: 62, alignment: .leading)
            GeometryReader { g in
                Capsule().fill(.quaternary)
                Capsule().fill(alert ? AnyShapeStyle(Color.critical) : AnyShapeStyle(.primary.opacity(0.75))).frame(width: max(4, g.size.width * min(1, fraction)))
            }
            .frame(height: 4)
            Text(value).monospacedDigit().frame(width: 92, alignment: .trailing)
        }
        .font(.callout)
        .animation(.smooth, value: fraction)
        .accessibilityElement(children: .combine)
    }
}

struct Swatch: View { let color: Color; var body: some View { RoundedRectangle(cornerRadius: 2.5).fill(color).frame(width: 9, height: 9).accessibilityHidden(true) } }

struct Tag: View {
    let text: String; var symbol: String?
    var body: some View {
        HStack(spacing: 4) { if let symbol { Image(systemName: symbol) }; Text(text) }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 7).padding(.vertical, 2.5).background(.quaternary.opacity(0.6), in: .capsule)
    }
}

/// Every page reads the same way: one plain sentence, then the evidence.
struct Page<Content: View>: View {
    let title: String, detail: String
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 26, weight: .semibold)).tracking(-0.3)
                    Text(detail).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                content.allowsHitTesting(!Pose.isOn)
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, 36).padding(.top, 20).padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }
}

struct SectionTitle: View {
    let title: String; var note: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            Spacer()
            if let note { Text(note).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
        }
    }
}

struct Panel<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { content.background(.background.secondary, in: .rect(cornerRadius: 12)).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)) } }
}
