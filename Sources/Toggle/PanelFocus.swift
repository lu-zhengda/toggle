import Foundation

enum PanelTarget: Hashable, Sendable {
    case section(ToggleSection, Int)
    case tile(ToggleID)
}

enum FocusDirection: Sendable {
    case up
    case down
    case left
    case right
}

struct PanelFocusMap: Equatable, Sendable {
    var rows: [[PanelTarget]]
    var allowsHorizontal: Bool

    static func grid(
        runs: [ToggleRun],
        collapsed: Set<ToggleSection>,
        columns: Int = 4
    ) -> PanelFocusMap {
        var rows: [[PanelTarget]] = []
        var seen: [ToggleSection: Int] = [:]
        let width = max(1, columns)
        for run in runs {
            let occurrence = seen[run.section, default: 0]
            seen[run.section] = occurrence + 1
            rows.append([.section(run.section, occurrence)])
            if collapsed.contains(run.section) { continue }
            var index = 0
            while index < run.ids.count {
                let end = min(index + width, run.ids.count)
                rows.append(run.ids[index..<end].map { .tile($0) })
                index = end
            }
        }
        return PanelFocusMap(rows: rows, allowsHorizontal: true)
    }

    static func list(ids: [ToggleID]) -> PanelFocusMap {
        PanelFocusMap(rows: ids.map { [.tile($0)] }, allowsHorizontal: false)
    }

    func includingFavorites(_ ids: [ToggleID]) -> PanelFocusMap {
        guard !ids.isEmpty else { return self }
        var copy = self
        copy.rows.insert(ids.map { .tile($0) }, at: 0)
        return copy
    }

    func column(of target: PanelTarget?) -> Int? {
        guard let target else { return nil }
        return index(of: target)?.column
    }

    func moved(_ current: PanelTarget?, direction: FocusDirection, preferredColumn: Int? = nil) -> PanelTarget? {
        guard let first = rows.first?.first else { return nil }
        guard let current, let position = index(of: current) else { return first }
        let row = position.row
        let column = position.column
        switch direction {
        case .left:
            guard allowsHorizontal || rows[row].count > 1 else { return current }
            if column > 0 { return rows[row][column - 1] }
            if row > 0, let previous = rows[row - 1].last { return previous }
            return current
        case .right:
            guard allowsHorizontal || rows[row].count > 1 else { return current }
            if column + 1 < rows[row].count { return rows[row][column + 1] }
            if row + 1 < rows.count, let next = rows[row + 1].first { return next }
            return current
        case .up:
            guard row > 0 else { return current }
            let above = rows[row - 1]
            return above[min(max(0, preferredColumn ?? column), above.count - 1)]
        case .down:
            guard row + 1 < rows.count else { return current }
            let below = rows[row + 1]
            return below[min(max(0, preferredColumn ?? column), below.count - 1)]
        }
    }

    private func index(of target: PanelTarget) -> (row: Int, column: Int)? {
        for (row, items) in rows.enumerated() {
            if let column = items.firstIndex(of: target) {
                return (row, column)
            }
        }
        return nil
    }
}
