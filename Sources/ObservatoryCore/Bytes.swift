import Foundation

/// Sizes with one decimal at most. More digits would suggest a precision nobody needs and make every number flicker.
public enum Bytes {
    public static func disk(_ b: Int64) -> String { text(Double(b), step: 1000) }
    public static func memory(_ b: UInt64) -> String { text(Double(b), step: 1024) }

    private static let units: [UnitInformationStorage] = [.bytes, .kilobytes, .megabytes, .gigabytes, .terabytes]
    private static func text(_ value: Double, step: Double) -> String {
        var v = value, i = 0
        while abs(v) >= 999.5, i < units.count - 1 { v /= step; i += 1 }
        let digits = i < 3 || abs(v) >= 99.95 ? 0...0 : 0...1
        return Measurement(value: v, unit: units[i]).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(digits))))
    }
}
