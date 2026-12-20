import CoreGraphics

/// Where the items of a `masonry` section go (collections.md, "Masonry"):
/// each item, in data order, at its own height in the shortest column (the
/// left one on a tie). Frames are relative to the section's top-left inside
/// its insets. Since 0.7.27.
enum MasonryPlacement {
    struct Result: Equatable {
        var frames: [CGRect]
        var height: CGFloat
        var columnWidth: CGFloat
    }

    /// The line split into `columns`, rounded down to the device pixel.
    static func columnWidth(lineWidth: CGFloat, columns: Int, itemSpacing: CGFloat, scale: CGFloat) -> CGFloat {
        let cols = CGFloat(max(1, columns))
        let raw = (lineWidth - itemSpacing * (cols - 1)) / cols
        let s = max(scale, 1)
        return max(0, (raw * s + 0.001).rounded(.down) / s)
    }

    /// - Parameters:
    ///   - count: the items.
    ///   - height: an item's natural height at the given width, asked in order.
    ///   - byItems: `balance: "items"`: count item heights only, not the gaps.
    ///   - fillSingle: `singleItem: "fill"`: a lone item spans the line.
    static func place(
        count: Int,
        lineWidth: CGFloat,
        columns: Int,
        itemSpacing: CGFloat,
        lineSpacing: CGFloat,
        byItems: Bool,
        fillSingle: Bool,
        scale: CGFloat,
        height: (Int, CGFloat) -> CGFloat
    ) -> Result {
        let cols = max(1, columns)
        let width = columnWidth(lineWidth: lineWidth, columns: cols, itemSpacing: itemSpacing, scale: scale)
        if count == 1, fillSingle {
            let h = height(0, lineWidth)
            return Result(frames: [CGRect(x: 0, y: 0, width: lineWidth, height: h)], height: h, columnWidth: width)
        }
        var ends = [CGFloat](repeating: 0, count: cols)
        var counted = [CGFloat](repeating: 0, count: cols)
        var used = [Int](repeating: 0, count: cols)
        var frames: [CGRect] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            var c = 0
            for k in 1..<cols where counted[k] < counted[c] - 0.001 { c = k }
            let y = used[c] > 0 ? ends[c] + lineSpacing : 0
            let h = height(i, width)
            ends[c] = y + h
            counted[c] = byItems ? counted[c] + h : ends[c]
            used[c] += 1
            frames.append(CGRect(x: CGFloat(c) * (width + itemSpacing), y: y, width: width, height: h))
        }
        return Result(frames: frames, height: ends.max() ?? 0, columnWidth: width)
    }
}
