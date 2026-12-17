//
//  KeyboardReveal.swift
//  App8Engine
//
//  A focused field inside a vertical scroll view comes into view above the
//  keyboard (scroll-view.md, "The keyboard"): the scroll view gets the part
//  of it the keyboard covers as extra bottom room, and scrolls just far
//  enough to show the field and, where there is room, the space down to the
//  next focusable field below it. In a sheet too: the frames are read after
//  the sheet has taken its place for the keyboard.
//

import UIKit

enum KeyboardReveal {

    /// How much of a scroll view (its frame in window coordinates) the
    /// keyboard (its frame in window coordinates) covers.
    static func overlap(scrollFrame: CGRect, keyboardFrame: CGRect) -> CGFloat {
        guard keyboardFrame.height > 0, keyboardFrame.minY < scrollFrame.maxY,
              keyboardFrame.maxX > scrollFrame.minX, keyboardFrame.minX < scrollFrame.maxX else { return 0 }
        return max(0, scrollFrame.maxY - max(keyboardFrame.minY, scrollFrame.minY))
    }

    /// The vertical content offset that shows `field` (content coordinates)
    /// with `gapBelow` under it when the field and the gap fit, the field
    /// alone otherwise; nil when no move is needed.
    ///
    /// - Parameters:
    ///   - offset: the current `contentOffset.y`.
    ///   - height: the scroll view's height.
    ///   - topInset / bottomInset: `adjustedContentInset` top and bottom
    ///     (the bottom with the keyboard's room in it).
    ///   - contentHeight: `contentSize.height`.
    static func offset(showing field: CGRect, gapBelow: CGFloat, offset: CGFloat, height: CGFloat,
                       topInset: CGFloat, bottomInset: CGFloat, contentHeight: CGFloat) -> CGFloat? {
        let visibleTop = offset + topInset
        let visibleBottom = offset + height - bottomInset
        let visibleHeight = visibleBottom - visibleTop
        guard visibleHeight > 0 else { return nil }
        let wanted = field.height + max(0, gapBelow) <= visibleHeight ? field.maxY + max(0, gapBelow) : field.maxY
        var target = offset
        if wanted > visibleBottom {
            target += wanted - visibleBottom
        }
        // The field's top stays in view (a field taller than the room shows its top).
        if field.minY < target + topInset {
            target = field.minY - topInset
        }
        let minOffset = -topInset
        let maxOffset = max(minOffset, contentHeight + bottomInset - height)
        target = min(max(target, minOffset), maxOffset)
        return abs(target - offset) > 0.5 ? target : nil
    }

    /// The space between `field` and the nearest of `others` that starts
    /// below it (all in the same coordinates); nil when there is none.
    static func gapToNext(below field: CGRect, among others: [CGRect]) -> CGFloat? {
        others
            .filter { $0.minY >= field.maxY - 0.5 }
            .map { $0.minY - field.maxY }
            .min()
            .map { max(0, $0) }
    }
}
