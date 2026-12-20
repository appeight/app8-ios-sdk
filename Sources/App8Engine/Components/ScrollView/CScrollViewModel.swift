//
//  CScrollViewModel.swift
//  App8Engine
//

import UIKit

extension DSL.Model.Component {

    struct ScrollView {
        typealias C = Content<ScrollView.Properties, DSL.Model.Style.ScrollView>
        typealias Entity = ConcreteEntity<C>

        struct Properties: Decodable {
            let direction: Direction?
            let showsIndicator: Bool?
            let outputVariable: String?  // Variable name to write scroll offset to
            let scrollThreshold: CGFloat?  // Offset to fire onScrollThreshold action (with $crossed overlay)
            let contentInset: DSL.Model.EdgeInsets?
            let contentInsetAdjustment: ContentInsetAdjustment?
            /// Whether the scroll view bounces past its content edges. Default: true (UIKit default).
            let bounces: Bool?
            /// Whether scrolling snaps to multiples of the scroll view's bounds. Default: false.
            let pagingEnabled: Bool?
            /// How an on-screen keyboard is dismissed while scrolling.
            let keyboardDismissMode: KeyboardDismissMode?
            /// `false`: touches reach the content at once (no `delaysContentTouches`),
            /// and a drag that starts on a button still scrolls (0.7.27). Default true.
            let touchDelay: Bool?
            /// Deceleration rate after a scroll gesture ends.
            let decelerationRate: DecelerationRate?
            /// Optional auto-scroll (marquee/ticker) behavior.
            /// When set, the engine drives `contentOffset` on every display frame
            /// using a `CADisplayLink`. With `infinite: true` the rendered content
            /// is duplicated via a snapshot so the loop wraps seamlessly.
            let autoScroll: AutoScroll?
            /// Smallest pinch zoom. Default 1.
            let minimumZoomScale: CGFloat?
            /// Largest pinch zoom. Above 1 turns zoom on.
            let maximumZoomScale: CGFloat?
            /// Double tap zooms to the tap point / back out. Default true when zoom is on.
            let doubleTapZoom: Bool?
            /// Vertical only: the first child stays pinned to the top on pull-down
            /// and grows by the pull distance (stretchy header).
            let stretchesTopChild: Bool?
            /// Where a focused field comes to rest above the keyboard (scroll-view.md, "The keyboard"). Since 0.7.27.
            let keyboardScroll: KeyboardScroll?

            /// Zoom is on when `maximumZoomScale` > 1 (or `minimumZoomScale` < 1).
            var zoomEnabled: Bool {
                (maximumZoomScale ?? 1) > 1 || (minimumZoomScale ?? 1) < 1
            }

            enum Direction: String, Decodable {
                case vertical, horizontal
            }

            /// Controls UIScrollView.contentInsetAdjustmentBehavior.
            /// Default is `automatic` — matches UIKit default, iOS adjusts insets for safe areas.
            /// Use `never` when the DSL controls all layout (e.g., full-screen scroll with hidden nav bar).
            /// `bottom` (since 0.7.11): content starts at the very top (under a
            /// transparent or hidden bar); only the bottom inset follows the
            /// safe area. Unknown values read as `automatic`.
            enum ContentInsetAdjustment: String, Decodable {
                case never
                case automatic
                case bottom

                init(from decoder: Decoder) throws {
                    let raw = try? decoder.singleValueContainer().decode(String.self)
                    self = raw.flatMap(Self.init(rawValue:)) ?? .automatic
                }
            }

            /// Maps to `UIScrollView.keyboardDismissMode`.
            enum KeyboardDismissMode: String, Decodable {
                case none, onDrag, interactive

                var ui: UIScrollView.KeyboardDismissMode {
                    switch self {
                    case .none:        return .none
                    case .onDrag:      return .onDrag
                    case .interactive: return .interactive
                    }
                }
            }

            /// Maps to `UIScrollView.DecelerationRate`.
            enum DecelerationRate: String, Decodable {
                case normal, fast

                var ui: UIScrollView.DecelerationRate {
                    switch self {
                    case .normal: return .normal
                    case .fast:   return .fast
                    }
                }
            }

            /// Auto-scroll / marquee configuration.
            ///
            /// Example DSL:
            /// ```json
            /// "autoScroll": { "speed": 30, "infinite": true, "loopGap": 30 }
            /// ```
            ///
            /// - `speed`: points per second on the active scroll axis. Positive
            ///   values scroll towards the trailing edge (right for horizontal,
            ///   down for vertical). Negative values reverse.
            /// - `infinite`: when true (default), the engine duplicates the
            ///   rendered content once and places the duplicate adjacent to
            ///   the original so wrapping the offset modulo the cycle length
            ///   produces a seamless loop. When false, scrolling stops at the
            ///   trailing edge (one-shot).
            /// - `loopGap`: gap (in points, on the scroll axis) inserted
            ///   between the original content and the duplicate. Use this to
            ///   preserve the same inter-item spacing across the wrap point —
            ///   e.g. if your row's stack spacing is 30, set `loopGap: 30`
            ///   so the gap between the last item and the first item of the
            ///   loop matches every other gap. Defaults to 0 (touching).
            struct AutoScroll: Decodable {
                let speed: CGFloat
                let infinite: Bool?
                let loopGap: CGFloat?
            }
        }
    }
}
