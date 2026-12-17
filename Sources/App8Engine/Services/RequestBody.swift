//
//  RequestBody.swift
//  App8Engine
//
//  File bodies of `request` and operations (operations.md, "Sending files"):
//  `{ file, contentType, image? }` sends the file's bytes, `{ multipart: { … } }`
//  a form. A file value is only ever a reference the engine made (a stored
//  `photo://` photo or `video://` video of this app); anything else is never
//  read. `video` exports a video as MP4 first.
//

import UIKit

enum RequestBody {

    enum Failure: Error, Equatable {
        /// The file value is not a reference this engine made on this device for this app.
        case notAReference(String)
        /// The stored file could not be read.
        case unreadable(String)
        /// A video could not be exported, or is longer than `maxDuration`.
        case video(String)

        var message: String {
            switch self {
            case .notAReference(let v): return "request.file.notAReference: '\(v.prefix(80))' is not a file reference made by the engine; nothing was sent"
            case .unreadable(let v): return "request.file.unreadable: '\(v.prefix(80))' could not be read; nothing was sent"
            case .video(let v): return "request.file.video: \(v); nothing was sent"
            }
        }
    }

    /// Bytes and their `Content-Type`.
    struct Encoded {
        let data: Data
        let contentType: String
    }

    /// A body is a file when it has exactly `file` and `contentType`, and maybe `image` or `video`.
    static func fileSpec(_ body: Any?) -> [String: Any]? {
        guard let o = body as? [String: Any], o["file"] != nil, o["contentType"] != nil,
              Set(o.keys).isSubset(of: ["file", "contentType", "image", "video"]) else { return nil }
        return o
    }

    /// A body is a form when its one key is `multipart`, an object.
    static func multipartSpec(_ body: Any?) -> [String: Any]? {
        guard let o = body as? [String: Any], o.count == 1, let parts = o["multipart"] as? [String: Any] else { return nil }
        return parts
    }

    static func isFileOrForm(_ body: Any?) -> Bool { fileSpec(body) != nil || multipartSpec(body) != nil }

    /// The stored file a value names, or a failure. Only `photo://<uuid>` of an existing photo of `appId`,
    /// or `video://<uuid>` of an existing video of `appId`.
    static func fileURL(_ value: Any?, appId: String) throws -> URL {
        let text = (value as? String) ?? (value.map { "\($0)" } ?? "null")
        if let id = VideoStore.videoId(value) {
            guard let url = VideoStore.fileURL(appId: appId, id: id) else { throw Failure.notAReference(text) }
            return url
        }
        guard let id = PhotoStore.photoId(value), let url = PhotoStore.fileURL(appId: appId, id: id),
              FileManager.default.fileExists(atPath: url.path) else { throw Failure.notAReference(text) }
        return url
    }

    /// Reads (for `image`, scales and re-encodes; for `video`, exports as MP4) one file.
    static func fileData(_ spec: [String: Any], appId: String) async throws -> Data {
        let url = try fileURL(spec["file"], appId: appId)
        let name = "\(spec["file"] ?? "")"
        if let video = spec["video"] as? [String: Any], VideoStore.videoId(spec["file"]) != nil {
            let exported: URL
            do {
                exported = try await VideoStore.exportMP4(
                    url, maxHeight: PhotoProcessing.Options.number(video["maxHeight"]),
                    maxDuration: PhotoProcessing.Options.number(video["maxDuration"]))
            } catch VideoStore.ExportFailure.tooLong(let seconds, let max) {
                throw Failure.video("'\(name.prefix(80))' is \(Int(seconds.rounded())) s, longer than maxDuration \(Int(max)) s")
            } catch {
                throw Failure.video("'\(name.prefix(80))' could not be exported: \(error)")
            }
            defer { try? FileManager.default.removeItem(at: exported) }
            guard let data = try? Data(contentsOf: exported) else { throw Failure.unreadable(name) }
            return data
        }
        guard let raw = try? Data(contentsOf: url) else { throw Failure.unreadable(name) }
        guard let image = spec["image"] as? [String: Any], PhotoStore.photoId(spec["file"]) != nil else { return raw }
        return try scaled(raw, options: image, name: name)
    }

    /// `image`: shorter side down to `shorterSide` (never enlarged), JPEG at `quality` (0.8).
    static func scaled(_ data: Data, options: [String: Any], name: String) throws -> Data {
        guard let source = UIImage(data: data) else { throw Failure.unreadable(name) }
        let w = source.size.width * source.scale, h = source.size.height * source.scale
        let size = targetSize(width: w, height: h, shorterSide: PhotoProcessing.Options.number(options["shorterSide"]))
        let quality = min(1, max(0.1, PhotoProcessing.Options.number(options["quality"]) ?? 0.8))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let out = UIGraphicsImageRenderer(size: size, format: format).image { _ in source.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = out.jpegData(compressionQuality: quality) else { throw Failure.unreadable(name) }
        return jpeg
    }

    /// The size after scaling the shorter side down to `shorterSide`.
    static func targetSize(width w: CGFloat, height h: CGFloat, shorterSide: Double?) -> CGSize {
        guard let side = shorterSide, side > 0, min(w, h) > CGFloat(side) else { return CGSize(width: w, height: h) }
        let k = CGFloat(side) / min(w, h)
        return CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
    }

    /// The bytes of a file or form body; nil for a JSON body. Throws before anything is read
    /// when a file value is not a reference the engine made.
    static func encode(_ body: Any?, appId: String, boundary: String = "app8-" + UUID().uuidString.lowercased()) async throws -> Encoded? {
        if let spec = fileSpec(body) {
            return Encoded(data: try await fileData(spec, appId: appId), contentType: "\(spec["contentType"] ?? "application/octet-stream")")
        }
        guard let parts = multipartSpec(body) else { return nil }
        // Every file value is checked before any file is read.
        for (_, value) in parts { if let o = value as? [String: Any], o["file"] != nil { _ = try fileURL(o["file"], appId: appId) } }
        var data = Data()
        func add(_ s: String) { data.append(Data(s.utf8)) }
        for key in parts.keys.sorted() {
            let value = parts[key]!
            if let o = value as? [String: Any], o["file"] != nil {
                let name = (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key
                let type = (o["contentType"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "application/octet-stream"
                add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(key))\"; filename=\"\(quoted(name))\"\r\nContent-Type: \(type)\r\n\r\n")
                data.append(try await fileData(o, appId: appId))
                add("\r\n")
            } else if let text = textValue(value) {
                add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(key))\"\r\n\r\n\(text)\r\n")
            }
        }
        add("--\(boundary)--\r\n")
        return Encoded(data: data, contentType: "multipart/form-data; boundary=\(boundary)")
    }

    /// A text part: strings as they are, numbers and booleans as text, objects and arrays as JSON, null left out.
    static func textValue(_ value: Any) -> String? {
        switch value {
        case is NSNull: return nil
        case let s as String: return s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return "\(n)"
        case let b as Bool: return b ? "true" : "false"
        default:
            guard JSONSerialization.isValidJSONObject(value) else { return "\(value)" }
            return (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    private static func quoted(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }
}
