import CoreGraphics

/// Squarified treemap (Bruls, Huizing, van Wijk). Values must be sorted, largest first.
public enum Squarify {
    public static func layout(_ values: [Double], in rect: CGRect) -> [CGRect] {
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return values.map { _ in .zero } }
        let scale = Double(rect.width * rect.height) / total, areas = values.map { $0 * scale }
        var out: [CGRect] = [], free = rect, i = 0
        func worst(_ row: ArraySlice<Double>, _ side: Double) -> Double {
            let s = row.reduce(0, +)
            guard s > 0, let hi = row.first, let lo = row.last, lo > 0 else { return .infinity }
            return max(side * side * hi / (s * s), s * s / (side * side * lo))
        }
        while i < areas.count {
            let side = Double(min(free.width, free.height))
            var j = i + 1
            while j < areas.count, worst(areas[i...j], side) <= worst(areas[i..<j], side) { j += 1 }
            let sum = areas[i..<j].reduce(0, +), thick = side > 0 ? sum / side : 0
            var at = 0.0
            for a in areas[i..<j] {
                let len = thick > 0 ? a / thick : 0
                out.append(free.width >= free.height ? CGRect(x: free.minX, y: free.minY + at, width: thick, height: len) : CGRect(x: free.minX + at, y: free.minY, width: len, height: thick))
                at += len
            }
            if free.width >= free.height { free.origin.x += thick; free.size.width -= thick } else { free.origin.y += thick; free.size.height -= thick }
            i = j
        }
        return out
    }
}
