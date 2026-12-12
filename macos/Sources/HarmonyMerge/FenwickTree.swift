import Foundation

/// Fenwick tree (Binary Indexed Tree) maintaining variable unified row heights in O(log N)
/// for soft-wrap virtualized scrolling (SPEC.md Section 4).
final class RowHeightIndex {
    private(set) var rowCount: Int
    private(set) var defaultRowHeight: Double
    private var overrides: [Int: Double] = [:]
    private var bit: [Double] = []
    private var useTree: Bool = false

    init(rowCount: Int, defaultRowHeight: Double = 24.0) {
        self.rowCount = max(0, rowCount)
        self.defaultRowHeight = defaultRowHeight
    }

    func reset(rowCount: Int, defaultRowHeight: Double? = nil) {
        self.rowCount = max(0, rowCount)
        if let h = defaultRowHeight {
            self.defaultRowHeight = h
        }
        self.overrides.removeAll(keepingCapacity: true)
        self.bit.removeAll(keepingCapacity: false)
        self.useTree = false
    }

    private func ensureTreeAllocated() {
        guard !useTree else { return }
        useTree = true
        bit = Array(repeating: 0.0, count: rowCount + 1)
    }

    /// Update height for `row` (`0 <= row < rowCount`). Only allocates BIT if soft-wrap causes non-default heights.
    func setHeight(_ height: Double, forRow row: Int) {
        guard row >= 0 && row < rowCount else { return }
        let clamped = max(defaultRowHeight, height)
        let prev = overrides[row] ?? defaultRowHeight
        let delta = clamped - prev
        guard abs(delta) > 0.01 else { return }

        ensureTreeAllocated()
        if abs(clamped - defaultRowHeight) < 0.01 {
            overrides.removeValue(forKey: row)
        } else {
            overrides[row] = clamped
        }
        var idx = row + 1
        while idx <= rowCount {
            bit[idx] += delta
            idx += idx & -idx
        }
    }

    @inline(__always)
    func height(forRow row: Int) -> Double {
        if !useTree { return defaultRowHeight }
        return overrides[row] ?? defaultRowHeight
    }

    var totalHeight: Double {
        if rowCount == 0 { return 0 }
        return yOffset(forRow: rowCount)
    }

    /// Cumulative Y offset of the top edge of `row` in O(log N) (or O(1) when fixed-height).
    func yOffset(forRow row: Int) -> Double {
        let r = min(max(0, row), rowCount)
        let base = Double(r) * defaultRowHeight
        if !useTree || r == 0 { return base }
        var extra = 0.0
        var idx = r
        while idx > 0 {
            extra += bit[idx]
            idx -= idx & -idx
        }
        return base + extra
    }

    /// Binary search for the first row whose bottom edge is > `y` in O(log^2 N) (O(1) when fixed-height).
    func row(atY y: Double) -> Int {
        guard rowCount > 0 else { return 0 }
        if y <= 0 { return 0 }
        if !useTree {
            return min(rowCount - 1, Int(y / defaultRowHeight))
        }
        var lo = 0
        var hi = rowCount - 1
        while lo < hi {
            let mid = (lo + hi) >> 1
            let bottom = yOffset(forRow: mid + 1)
            if bottom <= y {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }
}
