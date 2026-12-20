//
//  CCameraModel.swift
//  App8Engine
//
//  The `camera` component (docs/components/camera.md, since 0.7.27): the live
//  camera inside a screen, its children over it.
//

import Foundation

extension DSL.Model.Component {

    struct Camera {
        typealias C = Content<Camera.Properties, DSL.Model.Style.View>
        typealias Entity = ConcreteEntity<C>

        struct Properties: Decodable, Sendable {
            /// `back` or `front`, an expression allowed. Default back.
            let position: String?
            /// `photo` or `video`. Default photo.
            let mode: String?
            /// Boolean or expression. Default true.
            let isActive: String?
            /// Zoom factor, a number or expression. Default 1.
            let zoom: String?
            let pinchToZoom: Bool?
            let mirrorFront: Bool?
            /// Seconds, a number or expression.
            let maxDuration: String?
            /// Kinds of code to read (`qr`, `ean13`, …); unknown names dropped.
            let codes: [String]?
            /// `state`, `isRecording`, `recorded`, `zoom` → variable names.
            let outputVariables: [String: String]?

            private enum CodingKeys: String, CodingKey {
                case position, mode, isActive, zoom, pinchToZoom, mirrorFront, maxDuration, codes, outputVariables
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                position = (try? c.decodeIfPresent(String.self, forKey: .position)) ?? nil
                mode = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? nil
                isActive = c.decodeFlagIfPresent(forKey: .isActive)
                zoom = (try? c.decodeScalarOrExpressionIfPresent(forKey: .zoom)) ?? nil
                pinchToZoom = (try? c.decodeIfPresent(Bool.self, forKey: .pinchToZoom)) ?? nil
                mirrorFront = (try? c.decodeIfPresent(Bool.self, forKey: .mirrorFront)) ?? nil
                maxDuration = (try? c.decodeScalarOrExpressionIfPresent(forKey: .maxDuration)) ?? nil
                codes = (try? c.decodeIfPresent([DSL.Model.Action.LenientText].self, forKey: .codes))?.compactMap(\.value)
                outputVariables = (try? c.decodeIfPresent([String: String].self, forKey: .outputVariables)) ?? nil
            }
        }
    }
}
