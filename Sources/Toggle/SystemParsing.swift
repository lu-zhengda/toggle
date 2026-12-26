import Foundation

/// Pure parsers shared by system adapters and covered by unit tests.
enum SystemParsing {
    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let left = versionParts(candidate)
        let right = versionParts(current)
        let count = max(left.count, right.count)
        for index in 0..<count {
            let candidatePart = index < left.count ? left[index] : 0
            let currentPart = index < right.count ? right[index] : 0
            if candidatePart != currentPart { return candidatePart > currentPart }
        }
        return false
    }

    static func versionParts(_ version: String) -> [Int] {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutPrefix = trimmed.drop(while: { $0 == "v" || $0 == "V" })
        let core = withoutPrefix.prefix(while: { $0.isNumber || $0 == "." })
        return core.split(separator: ".", omittingEmptySubsequences: true)
            .compactMap { Int($0) }
    }

    /// The documented default applies to an absent key only. A malformed
    /// value cannot establish a baseline for a timer or verify a write.
    static func boolPreference(_ raw: Any?, defaultValue: Bool = false) -> Bool? {
        guard let raw else { return defaultValue }
        if let number = raw as? NSNumber {
            switch number.doubleValue {
            case 0: return false
            case 1: return true
            default: return nil
            }
        }
        guard let text = raw as? String else { return nil }
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "yes", "1": return true
        case "false", "no", "0": return false
        default: return nil
        }
    }

    static func lowPowerModeValue(in output: String) -> Bool? {
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, parts[0].lowercased() == "lowpowermode" else { continue }
            switch parts[1].lowercased() {
            case "1", "true": return true
            case "0", "false": return false
            default: continue
            }
        }
        return nil
    }
}
