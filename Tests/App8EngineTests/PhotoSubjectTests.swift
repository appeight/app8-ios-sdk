//
//  PhotoSubjectTests.swift
//  App8EngineTests
//
//  `capturePhoto` `subject` (docs/photos.md, Subject): the crop centred on
//  the focus point, the focus in the stored image's coordinates, Vision's
//  coordinate conversion, and "not found" on a photo without the subject.
//

import Testing
import UIKit
@testable import App8Engine

@Suite("Photo subject")
struct PhotoSubjectTests {

    private func close(_ a: CGFloat, _ b: CGFloat, _ eps: CGFloat = 0.001) -> Bool { abs(a - b) < eps }

    @Test func subjectNames() {
        #expect(PhotoSubject(any: "hands") == .hands)
        #expect(PhotoSubject(any: "faces") == .faces)
        #expect(PhotoSubject(any: "salient") == .salient)
        #expect(PhotoSubject(any: "feet") == nil)
        #expect(PhotoSubject(any: 3) == nil)
        #expect(PhotoSubject(any: nil) == nil)
    }

    @Test func subjectDecodesFromAnyJSONValue() throws {
        let a = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "capturePhoto", "subject": "hands" }"#.utf8))
        #expect(PhotoSubject(any: a.subject?.value) == .hands)
        // A mistyped subject does not fail the action.
        let b = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "capturePhoto", "subject": 7 }"#.utf8))
        #expect(b.type == .capturePhoto && PhotoSubject(any: b.subject?.value) == nil)
    }

    @Test func cropCentresOnTheFocusClampedToTheEdges() {
        let o = PhotoProcessing.Options(aspectRatio: 1)
        // Landscape 4000×3000, square crop of 3000.
        #expect(PhotoProcessing.geometry(width: 4000, height: 3000, options: o).crop == CGRect(x: 500, y: 0, width: 3000, height: 3000))
        #expect(PhotoProcessing.geometry(width: 4000, height: 3000, options: o, focus: CGPoint(x: 0.1, y: 0.1)).crop.minX == 0)
        #expect(PhotoProcessing.geometry(width: 4000, height: 3000, options: o, focus: CGPoint(x: 0.6, y: 0.5)).crop.minX == 900)
        #expect(PhotoProcessing.geometry(width: 4000, height: 3000, options: o, focus: CGPoint(x: 0.95, y: 0.5)).crop.minX == 1000)
        // Portrait 3000×4000 with hands at the top keeps the top.
        let top = PhotoProcessing.geometry(width: 3000, height: 4000, options: o, focus: CGPoint(x: 0.5, y: 0.1))
        #expect(top.crop == CGRect(x: 0, y: 0, width: 3000, height: 3000))
        #expect(PhotoProcessing.geometry(width: 3000, height: 4000, options: o, focus: CGPoint(x: 0.5, y: 0.5)).crop.minY == 500)
        // The output size does not depend on the focus.
        #expect(top.size == PhotoProcessing.geometry(width: 3000, height: 4000, options: o).size)
        // Without aspectRatio the whole photo is kept, focus or not.
        #expect(PhotoProcessing.geometry(width: 4000, height: 3000, options: .init(), focus: CGPoint(x: 0.9, y: 0.9)).crop == CGRect(x: 0, y: 0, width: 4000, height: 3000))
    }

    @Test func focusInTheCroppedImage() {
        // Centred on the focus: the focus lands in the middle.
        let crop = CGRect(x: 900, y: 0, width: 3000, height: 3000)
        let f = PhotoProcessing.focus(CGPoint(x: 0.6, y: 0.5), inCrop: crop, width: 4000, height: 3000)
        #expect(close(f.x, 0.5) && close(f.y, 0.5))
        // Clamped crop: the focus is off-centre, measured in the crop.
        let left = PhotoProcessing.focus(CGPoint(x: 0.1, y: 0.2), inCrop: CGRect(x: 0, y: 0, width: 3000, height: 3000), width: 4000, height: 3000)
        #expect(close(left.x, 400.0 / 3000) && close(left.y, 0.2))
        // No crop: the same numbers.
        let whole = PhotoProcessing.focus(CGPoint(x: 0.3, y: 0.7), inCrop: CGRect(x: 0, y: 0, width: 4000, height: 3000), width: 4000, height: 3000)
        #expect(close(whole.x, 0.3) && close(whole.y, 0.7))
    }

    @Test func visionBoxToTopLeftCentre() {
        // Vision: origin bottom left. A box near the top left of the photo.
        let c = PhotoSubjectDetector.topLeftCentre(ofVisionBox: CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.2))
        #expect(close(c.x, 0.2) && close(c.y, 0.2))
        let clamped = PhotoSubjectDetector.topLeftCentre(ofVisionBox: CGRect(x: 0.9, y: -0.5, width: 0.4, height: 0.4))
        #expect(close(clamped.x, 1) && close(clamped.y, 1))
    }

    @Test func handPointsBoxKeepsConfidentPoints() throws {
        let points: [(CGPoint, Float)] = [
            (CGPoint(x: 0.2, y: 0.8), 0.9), (CGPoint(x: 0.4, y: 0.6), 0.31),
            (CGPoint(x: 0.95, y: 0.05), 0.1),   // too unsure
            (CGPoint(x: 0.3, y: 0.7), 0.3),     // exactly the floor counts
        ]
        let box = try #require(PhotoSubjectDetector.boundingBox(of: points, minimumConfidence: 0.3))
        #expect(close(box.minX, 0.2) && close(box.maxX, 0.4) && close(box.minY, 0.6) && close(box.maxY, 0.8))
        #expect(PhotoSubjectDetector.boundingBox(of: [(CGPoint(x: 0.5, y: 0.5), 0.2)], minimumConfidence: 0.3) == nil)
        #expect(PhotoSubjectDetector.handJoints.count == 10)
    }

    @Test func unionOfBoxes() throws {
        let u = try #require(PhotoSubjectDetector.union([CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1), CGRect(x: 0.5, y: 0.6, width: 0.2, height: 0.2)]))
        #expect(close(u.minX, 0.1) && close(u.maxX, 0.7) && close(u.minY, 0.1) && close(u.maxY, 0.8))
        #expect(PhotoSubjectDetector.union([]) == nil)
    }

    private func flat(_ size: CGSize, color: UIColor = .systemTeal) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    @Test func noFaceOrHandsInAFlatImage() throws {
        let image = try #require(flat(CGSize(width: 800, height: 600)).cgImage)
        #expect(PhotoSubjectDetector.focus(of: .faces, in: image) == nil)
        #expect(PhotoSubjectDetector.focus(of: .hands, in: image) == nil)
    }

    @Test func encodeWithoutFoundSubjectCropsOnTheCentre() throws {
        let image = flat(CGSize(width: 2000, height: 1000))
        let options = PhotoProcessing.Options(maxDimension: 800, aspectRatio: 1)
        let out = try #require(PhotoProcessing.encode(image, options: options, subject: .faces))
        #expect(out.width == 800 && out.height == 800)
        #expect(out.focus == nil)
        let plain = try #require(PhotoProcessing.encode(image, options: options))
        #expect(plain.focus == nil)
    }

    /// A real hand photo, outside this repo (set `TEST_RUNNER_A8_HAND_PHOTO`
    /// to a file, e.g. a public-domain photo of a back of a hand with the
    /// fingers to the right). Skipped without it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["A8_HAND_PHOTO"] != nil))
    func handsInARealPhoto() throws {
        let path = try #require(ProcessInfo.processInfo.environment["A8_HAND_PHOTO"])
        let image = try #require(UIImage(contentsOfFile: path))
        let options = PhotoProcessing.Options(maxDimension: 1600, aspectRatio: 1)
        let out = try #require(PhotoProcessing.encode(image, options: options, subject: .hands))
        let cg = try #require(image.cgImage)
        let raw = PhotoSubjectDetector.focus(of: .hands, in: cg)
        print("A8_HAND_FOCUS whole=\(String(describing: raw)) stored=\(String(describing: out.focus)) size=\(out.width)x\(out.height)")
        #if targetEnvironment(simulator)
        // The simulator's Vision finds no hand pose (no error, no
        // observation): "not found" there. Devices and macOS find the hand.
        guard out.focus != nil else { return }
        #endif
        let focus = try #require(out.focus)
        #expect((0...1).contains(focus.x) && (0...1).contains(focus.y))
        if let expectX = ProcessInfo.processInfo.environment["A8_HAND_MIN_X"].flatMap(Double.init), let raw {
            #expect(Double(raw.x) >= expectX)
        }
    }
}
