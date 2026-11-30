//
//  PhotoSubject.swift
//  App8Engine
//
//  `capturePhoto` `subject` (docs/photos.md, "Subject"): where the hands, the
//  faces or the salient part of a photo are, found with Vision on the device.
//  Runs off the main thread on the downscaled, upright photo; any Vision
//  failure (the simulator, an old device) counts as "not found".
//

import CoreGraphics
import CoreML
import Foundation
import Vision

enum PhotoSubject: String, Sendable {
    case hands, faces, salient

    /// The subject an action names, or nil (missing, not a string, unknown).
    init?(any value: Any?) {
        guard let name = value as? String else { return nil }
        self.init(rawValue: name.trimmingCharacters(in: .whitespaces))
    }
}

enum PhotoSubjectDetector {

    /// Hand points that count: the fingertips and the last joint of each
    /// finger (DIP; the thumb's is IP).
    static let handJoints: [VNHumanHandPoseObservation.JointName] = [
        .thumbTip, .indexTip, .middleTip, .ringTip, .littleTip,
        .thumbIP, .indexDIP, .middleDIP, .ringDIP, .littleDIP,
    ]
    static let minimumHandPointConfidence: Float = 0.3
    static let maximumHandCount = 4

    /// The subject's centre in `image` (an upright bitmap), 0…1 with the
    /// origin at the top left, or nil when it was not found.
    static func focus(of subject: PhotoSubject, in image: CGImage) -> CGPoint? {
        guard let box = visionBox(of: subject, in: image) else { return nil }
        return topLeftCentre(ofVisionBox: box)
    }

    /// The box around the subject in Vision's normalized coordinates (origin
    /// bottom left), or nil.
    static func visionBox(of subject: PhotoSubject, in image: CGImage) -> CGRect? {
        // The bitmap is already upright: no orientation to pass.
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        do {
            switch subject {
            case .hands:
                let request = VNDetectHumanHandPoseRequest()
                request.maximumHandCount = maximumHandCount
                preferCPUOnSimulator(request)
                try handler.perform([request])
                let points = (request.results ?? []).flatMap { observation in
                    handJoints.compactMap { joint -> (CGPoint, Float)? in
                        guard let point = try? observation.recognizedPoint(joint) else { return nil }
                        return (point.location, point.confidence)
                    }
                }
                return boundingBox(of: points, minimumConfidence: minimumHandPointConfidence)
            case .faces:
                let request = VNDetectFaceRectanglesRequest()
                preferCPUOnSimulator(request)
                try handler.perform([request])
                return union((request.results ?? []).map(\.boundingBox))
            case .salient:
                let request = VNGenerateAttentionBasedSaliencyImageRequest()
                preferCPUOnSimulator(request)
                try handler.perform([request])
                let objects = (request.results ?? []).flatMap { $0.salientObjects ?? [] }
                return union(objects.map(\.boundingBox))
            }
        } catch {
            return nil
        }
    }

    // MARK: - Geometry (pure)

    /// The box around the points whose confidence reaches `minimumConfidence`.
    static func boundingBox(of points: [(CGPoint, Float)], minimumConfidence: Float) -> CGRect? {
        let kept = points.filter { $0.1 >= minimumConfidence }.map(\.0)
        guard let first = kept.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in kept.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The union of the boxes, nil when there are none (or they are empty of area and position).
    static func union(_ boxes: [CGRect]) -> CGRect? {
        let valid = boxes.filter { !$0.isNull && $0.width.isFinite && $0.height.isFinite }
        guard var box = valid.first else { return nil }
        for other in valid.dropFirst() { box = box.union(other) }
        return box
    }

    /// The centre of a Vision box (origin bottom left) with the origin at the
    /// top left, clamped to 0…1.
    static func topLeftCentre(ofVisionBox box: CGRect) -> CGPoint {
        let x = min(max(box.midX, 0), 1)
        let y = min(max(1 - box.midY, 0), 1)
        return CGPoint(x: x, y: y)
    }

    /// The simulator has no Neural Engine: ask for the CPU where a request
    /// allows it (it may still fail, which counts as not found).
    private static func preferCPUOnSimulator(_ request: VNRequest) {
        #if targetEnvironment(simulator)
        guard let stages = try? request.supportedComputeStageDevices else { return }
        for (stage, devices) in stages {
            if let cpu = devices.first(where: { if case .cpu = $0 { return true } else { return false } }) {
                request.setComputeDevice(cpu, for: stage)
            }
        }
        #endif
    }
}
