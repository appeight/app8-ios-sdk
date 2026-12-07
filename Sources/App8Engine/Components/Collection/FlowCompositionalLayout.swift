//
//  FlowCompositionalLayout.swift
//  App8Engine
//
//  `layout.type: "flow"` (collections.md, "Flow"). Each section is a
//  compositional section of horizontal groups of self-sizing (`.estimated`
//  width) items: the group is the line, so items wrap natively, sections
//  start on a new line under their header, and self-sizing, headers and the
//  size-to-content mode work as in the other layouts. The compositional
//  layout always lays a line out from the leading edge; `lineAlignment`
//  `center` / `trailing` move each line here, right-to-left aware.
//

import UIKit

@MainActor
final class FlowCompositionalLayout: UICollectionViewCompositionalLayout {

    var lineAlignment: FlowLineAlignment = .leading
    /// Section `contentInsets` leading / trailing (the line box).
    var leadingInset: CGFloat = 0
    var trailingInset: CGFloat = 0

    /// Horizontal shift of each item, rebuilt on every `prepare`.
    private var shifts: [IndexPath: CGFloat] = [:]

    override func prepare() {
        super.prepare()
        shifts = [:]
        guard lineAlignment != .leading, let collectionView else { return }
        let width = collectionView.bounds.width
        guard width > 0 else { return }
        let content = collectionViewContentSize
        let all = super.layoutAttributesForElements(in: CGRect(x: 0, y: 0, width: max(width, content.width), height: max(content.height, 1))) ?? []
        let isRTL = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
        var bySection: [Int: [UICollectionViewLayoutAttributes]] = [:]
        for attributes in all where attributes.representedElementCategory == .cell {
            bySection[attributes.indexPath.section, default: []].append(attributes)
        }
        for (_, unsorted) in bySection {
            let items = unsorted.sorted { $0.indexPath.item < $1.indexPath.item }
            // The frames the compositional layout hands out here may be in
            // left-to-right coordinates that the collection view mirrors
            // afterwards, or already mirrored: read the direction off the
            // frames (the second item of a line left of the first: mirrored).
            let rtl = Self.framesRunRightToLeft(items.map(\.frame)) ?? (isRTL && !flipsHorizontallyInOppositeLayoutDirection)
            let minX = rtl ? trailingInset : leadingInset
            let maxX = width - (rtl ? leadingInset : trailingInset)
            let lineShifts = FlowLineLayout.lineShifts(
                frames: items.map(\.frame),
                minX: minX,
                maxX: maxX,
                lineAlignment: lineAlignment,
                rightToLeft: rtl
            )
            for (index, attributes) in items.enumerated() where abs(lineShifts[index]) > 0.01 {
                shifts[attributes.indexPath] = lineShifts[index]
            }
        }
    }

    /// Whether consecutive items on a line run right to left (nil: no line
    /// holds two items).
    static func framesRunRightToLeft(_ frames: [CGRect]) -> Bool? {
        for (a, b) in zip(frames, frames.dropFirst()) where abs(a.minY - b.minY) < 0.5 {
            return b.minX < a.minX
        }
        return nil
    }

    private func shifted(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        guard attributes.representedElementCategory == .cell,
              let shift = shifts[attributes.indexPath],
              let copy = attributes.copy() as? UICollectionViewLayoutAttributes else { return attributes }
        copy.frame = copy.frame.offsetBy(dx: shift, dy: 0)
        return copy
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        // A shifted item may come from just outside `rect`.
        let widened = shifts.isEmpty ? rect : rect.insetBy(dx: -(collectionView?.bounds.width ?? 0), dy: 0)
        guard let attributes = super.layoutAttributesForElements(in: widened) else { return nil }
        guard !shifts.isEmpty else { return attributes }
        return attributes.map(shifted).filter { $0.frame.intersects(rect) || $0.representedElementCategory != .cell }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        super.layoutAttributesForItem(at: indexPath).map(shifted)
    }
}
