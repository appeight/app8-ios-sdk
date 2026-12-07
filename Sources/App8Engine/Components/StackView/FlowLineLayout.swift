//
//  FlowLineLayout.swift
//  App8Engine
//
//  Line breaking for wrapping stacks (stack-view.md, "Wrapping") and the
//  line shift of `flow` collections (collections.md, "Flow"). Pure geometry:
//  item sizes in, frames out.
//

import CoreGraphics

/// Where each line sits along the axis.
enum FlowLineAlignment: String, Sendable {
    case leading, center, trailing

    init(_ raw: String?) {
        self = raw.flatMap { FlowLineAlignment(rawValue: $0.lowercased()) } ?? .leading
    }
}

/// Where items sit across the axis inside a line.
enum FlowItemAlignment: Sendable {
    case top, center, bottom, fill

    /// Stack `alignment` values (`leading` / `trailing` read as top / bottom).
    init(_ raw: String?) {
        switch raw?.lowercased() {
        case "top", "leading": self = .top
        case "center": self = .center
        case "bottom", "trailing": self = .bottom
        default: self = .fill
        }
    }
}

enum FlowLineLayout {

    struct Result: Equatable {
        /// One frame per input size, in the container's coordinates (insets
        /// included). Hidden items (nil size) get nil.
        var frames: [CGRect?]
        /// Width of the widest line plus the horizontal insets, and the
        /// height of all lines plus line spacing and the vertical insets.
        var size: CGSize
        /// Indices of the items on each line, in order.
        var lines: [[Int]]
    }

    /// Lays `sizes` out in lines.
    ///
    /// - Parameters:
    ///   - sizes: each item's size; nil for an item that takes no space
    ///     (hidden). Widths wider than the inner width are capped to it.
    ///   - width: the container's width. `.greatestFiniteMagnitude` (or any
    ///     non-finite value): no limit, every item on one line.
    ///   - insets: padding inside the container (`left` / `right` are the
    ///     visual edges; for right-to-left pass the leading inset as `right`).
    ///   - spacing: between neighbours on a line.
    ///   - lineSpacing: between lines.
    ///   - itemAlignment: where items sit inside their line.
    ///   - lineAlignment: where each line sits along the axis.
    ///   - rightToLeft: items flow from the right edge.
    static func layout(
        sizes: [CGSize?],
        width: CGFloat,
        insets: (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) = (0, 0, 0, 0),
        spacing: CGFloat,
        lineSpacing: CGFloat,
        itemAlignment: FlowItemAlignment = .top,
        lineAlignment: FlowLineAlignment = .leading,
        rightToLeft: Bool = false
    ) -> Result {
        let unbounded = !width.isFinite || width >= .greatestFiniteMagnitude / 2
        let inner = unbounded ? CGFloat.greatestFiniteMagnitude : max(0, width - insets.left - insets.right)

        // Break into lines (capped widths).
        var capped: [CGSize?] = sizes.map { size in
            guard let size else { return nil }
            return CGSize(width: max(0, min(size.width, inner)), height: max(0, size.height))
        }
        var lines: [[Int]] = []
        var current: [Int] = []
        var used: CGFloat = 0
        for (index, size) in capped.enumerated() {
            guard let size else { continue }
            let needed = current.isEmpty ? size.width : used + spacing + size.width
            if !current.isEmpty, needed > inner + 0.001 {
                lines.append(current)
                current = [index]
                used = size.width
            } else {
                current.append(index)
                used = needed
            }
        }
        if !current.isEmpty { lines.append(current) }

        // Place the lines.
        var frames = [CGRect?](repeating: nil, count: sizes.count)
        var y = insets.top
        var widest: CGFloat = 0
        for (lineIndex, line) in lines.enumerated() {
            if lineIndex > 0 { y += lineSpacing }
            let lineHeight = line.map { capped[$0]!.height }.max() ?? 0
            let lineWidth = line.map { capped[$0]!.width }.reduce(0, +) + spacing * CGFloat(max(0, line.count - 1))
            widest = max(widest, lineWidth)
            let room = unbounded ? 0 : max(0, inner - lineWidth)
            let lead: CGFloat
            switch lineAlignment {
            case .leading: lead = 0
            case .center: lead = room / 2
            case .trailing: lead = room
            }
            // Distance of the next item's leading edge from the leading inset.
            var offset = lead
            for index in line {
                var size = capped[index]!
                let itemY: CGFloat
                switch itemAlignment {
                case .top: itemY = y
                case .center: itemY = y + (lineHeight - size.height) / 2
                case .bottom: itemY = y + lineHeight - size.height
                case .fill:
                    itemY = y
                    size.height = lineHeight
                    capped[index] = size
                }
                let x: CGFloat
                if rightToLeft {
                    let lineBoxRight = unbounded ? insets.left + lineWidth : width - insets.right
                    x = lineBoxRight - offset - size.width
                } else {
                    x = insets.left + offset
                }
                frames[index] = CGRect(x: x, y: itemY, width: size.width, height: size.height)
                offset += size.width + spacing
            }
            y += lineHeight
        }
        let contentHeight = lines.isEmpty ? insets.top + insets.bottom : y + insets.bottom
        let size = CGSize(width: widest + insets.left + insets.right, height: contentHeight)
        return Result(frames: frames, size: size, lines: lines)
    }

    /// Horizontal shift for each line of already-placed frames (a compositional
    /// layout lays every line out from the leading edge): `center` and
    /// `trailing` move the line inside `[minX, maxX]`. Frames on one line share
    /// their `minY`. Returns the shift per input frame.
    static func lineShifts(
        frames: [CGRect],
        minX: CGFloat,
        maxX: CGFloat,
        lineAlignment: FlowLineAlignment,
        rightToLeft: Bool
    ) -> [CGFloat] {
        guard lineAlignment != .leading, !frames.isEmpty else { return frames.map { _ in 0 } }
        var shifts = [CGFloat](repeating: 0, count: frames.count)
        // Group by line (same top, within half a point).
        var lineTops: [CGFloat] = []
        var members: [[Int]] = []
        for (index, frame) in frames.enumerated() {
            if let line = lineTops.firstIndex(where: { abs($0 - frame.minY) < 0.5 }) {
                members[line].append(index)
            } else {
                lineTops.append(frame.minY)
                members.append([index])
            }
        }
        for line in members {
            let left = line.map { frames[$0].minX }.min() ?? 0
            let right = line.map { frames[$0].maxX }.max() ?? 0
            let room = (maxX - minX) - (right - left)
            guard room > 0.5 else { continue }
            let targetLeft: CGFloat
            switch (lineAlignment, rightToLeft) {
            case (.center, _): targetLeft = minX + room / 2
            case (.trailing, false): targetLeft = minX + room
            case (.trailing, true): targetLeft = minX
            case (.leading, _): targetLeft = left
            }
            let shift = targetLeft - left
            for index in line { shifts[index] = shift }
        }
        return shifts
    }
}
