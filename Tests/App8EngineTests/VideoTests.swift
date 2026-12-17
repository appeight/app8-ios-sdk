//
//  VideoTests.swift
//  App8EngineTests
//
//  Video references (photos.md, "Videos"): `video://<id>` values are files the
//  engine stored; requests read only those, `video` exports an MP4 first, and
//  the poster is the stored photo with the same id.
//

import AVFoundation
import XCTest
@testable import App8Engine

/// Writes a silent H.264 movie of `seconds` at `width`×`height` (a few frames per second).
func makeTestMovie(seconds: Double, width: Int, height: Int) async throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("app8-test-\(UUID().uuidString).mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let fps = 5
    let frames = Int(seconds * Double(fps))
    for i in 0...frames {
        while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = CVPixelBufferGetBaseAddress(pixels)!
        memset(base, Int32(40 + (i * 20) % 200), CVPixelBufferGetBytesPerRow(pixels) * height)
        CVPixelBufferUnlockBaseAddress(pixels, [])
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    return url
}

@MainActor
final class VideoTests: XCTestCase {

    private let appId = "video-tests"
    private var movie: URL!

    override func setUp() async throws {
        movie = try await makeTestMovie(seconds: 3, width: 1920, height: 1080)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: movie)
        if let dir = VideoStore.directory(appId: appId) { try? FileManager.default.removeItem(at: dir) }
        if let dir = PhotoStore.directory(appId: appId) { try? FileManager.default.removeItem(at: dir) }
    }

    private func stored() async throws -> StoredVideo {
        let result = await CViewModel.storeVideo(movie, appId: appId)
        return try XCTUnwrap(result)
    }

    func testReferencesAreOnlyEngineMade() {
        let id = UUID().uuidString.lowercased()
        XCTAssertEqual(VideoStore.videoId("video://\(id)"), id)
        for bad in ["video://x", "video://\(id.uppercased())", "photo://\(id)", "file:///tmp/a.mov", "/tmp/a.mov", nil] as [String?] {
            XCTAssertNil(VideoStore.videoId(bad), bad ?? "nil")
        }
    }

    func testAStoredVideoHasFactsAndAPosterWithTheSameId() async throws {
        let video = try await stored()
        let id = try XCTUnwrap(VideoStore.videoId(video.ref))
        XCTAssertEqual(video.poster, "photo://\(id)")
        XCTAssertEqual(video.facts.width, 1920)
        XCTAssertEqual(video.facts.height, 1080)
        XCTAssertEqual(video.facts.duration, 3, accuracy: 0.3)
        XCTAssertGreaterThan(video.facts.bytes, 0)
        XCTAssertNotNil(VideoStore.fileURL(appId: appId, id: id))
        let poster = await PhotoStore.loadImage(appId: appId, id: id)
        XCTAssertNotNil(poster, "the poster is a stored photo")
    }

    func testARequestSendsTheStoredVideoAndRefusesAnyOtherValue() async throws {
        let video = try await stored()
        let raw = try await RequestBody.encode(["file": video.ref, "contentType": "video/quicktime"], appId: appId)
        let original = try Data(contentsOf: try XCTUnwrap(VideoStore.fileURL(appId: appId, id: VideoStore.videoId(video.ref)!)))
        XCTAssertEqual(raw?.data, original, "as stored without `video`")
        let path = VideoStore.fileURL(appId: appId, id: VideoStore.videoId(video.ref)!)!.path
        let other = try await CViewModel.storeVideo(movie, appId: "another-app").map(\.ref)
        defer { other.flatMap(VideoStore.videoId).map { VideoStore.delete(appId: "another-app", id: $0) } }
        for bad in [path, "file://\(path)", "video://not-a-uuid", "video://00000000-0000-4000-8000-000000000000", other ?? "x"] {
            await assertThrowsAsync(bad) { _ = try await RequestBody.encode(["file": bad, "contentType": "video/mp4"], appId: self.appId) }
            await assertThrowsAsync(bad) { _ = try await RequestBody.encode(["file": bad, "contentType": "video/mp4", "video": ["maxHeight": 1280]], appId: self.appId) }
        }
    }

    func testVideoExportsAnMP4WithinMaxHeight() async throws {
        let video = try await stored()
        let encoded = try await RequestBody.encode(["file": video.ref, "contentType": "video/mp4", "video": ["maxHeight": 1280, "maxDuration": 60]], appId: appId)
        let data = try XCTUnwrap(encoded?.data)
        XCTAssertEqual(String(decoding: data[4..<8], as: UTF8.self), "ftyp", "an MP4 container")
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("app8-check-\(UUID().uuidString).mp4")
        try data.write(to: out)
        defer { try? FileManager.default.removeItem(at: out) }
        let facts = try await VideoStore.facts(out)
        XCTAssertLessThanOrEqual(max(facts.width, facts.height), 1280)
        XCTAssertGreaterThan(max(facts.width, facts.height), 0)
    }

    func testAVideoLongerThanMaxDurationIsNotSent() async throws {
        let video = try await stored()
        do {
            _ = try await RequestBody.encode(["file": video.ref, "contentType": "video/mp4", "video": ["maxDuration": 1]], appId: appId)
            XCTFail("a 3 s video went out with maxDuration 1")
        } catch let failure as RequestBody.Failure {
            guard case .video(let message) = failure else { return XCTFail("\(failure)") }
            XCTAssertTrue(message.contains("longer than maxDuration"), message)
        }
    }

    func testDeletePhotoWithAVideoReferenceRemovesTheVideoAndItsPoster() async throws {
        let video = try await stored()
        let id = try XCTUnwrap(VideoStore.videoId(video.ref))
        let harness = RenderHarness()
        harness.service.context.persistenceId = appId
        try harness.render(#"{ "id": "root", "type": "view", "content": { "layout": { "width": 10, "height": 10 } } }"#)
        let root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "deletePhoto", "ref": "\#(video.ref)" }"#.utf8)))
        XCTAssertNil(VideoStore.fileURL(appId: appId, id: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoStore.fileURL(appId: appId, id: id)!.path))
    }

    func testTheSweepKeepsMentionedVideosAndEndSessionRemovesAll() async throws {
        let kept = try await stored(), gone = try await stored()
        let keptId = VideoStore.videoId(kept.ref)!, goneId = VideoStore.videoId(gone.ref)!
        let removed = VideoStore.sweep(appId: appId, persistedJSON: [#"{"clip":"video:\/\/\#(keptId)"}"#], now: Date().addingTimeInterval(2 * 3600))
        XCTAssertEqual(removed, [goneId])
        XCTAssertNotNil(VideoStore.fileURL(appId: appId, id: keptId))
        App8.clearPersistedData()
        XCTAssertNil(VideoStore.fileURL(appId: appId, id: keptId))
    }

    func testShareTakesOnlyVideoReferences() {
        let id = UUID().uuidString.lowercased()
        let items = SystemActions.shareItems([["video": "video://\(id)"], ["video": "/tmp/a.mov"], ["video": "https://example.com/a.mp4"]])
        XCTAssertEqual(items.count, 1)
        if case .video(let ref) = items.first { XCTAssertEqual(ref, "video://\(id)") } else { XCTFail("\(items)") }
    }
}
