//
//  CodeTracker.swift
//  App8Engine
//
//  Once per code (docs/components/camera.md, "Reading codes"): a code runs
//  `codeDetected` once; the same kind and value again only after it was out of
//  sight for `gap` seconds. Several in one picture run largest first.
//

import Foundation

struct CodeTracker {

    /// `properties.codes` names, in the closed list.
    static let kinds = ["qr", "ean8", "ean13", "upce", "code128", "code39", "pdf417", "aztec", "dataMatrix"]

    struct Seen: Equatable {
        let type: String
        let value: String
        let area: Double
    }

    let gap: TimeInterval
    private var lastSeen: [String: TimeInterval] = [:]

    init(gap: TimeInterval = 1) { self.gap = gap }

    /// What one look found; answers those to run, largest first.
    mutating func see(_ found: [Seen], now: TimeInterval) -> [Seen] {
        var fire: [Seen] = []
        var looked = Set<String>()
        for code in found.sorted(by: { $0.area > $1.area }) {
            let key = code.type + "\u{0}" + code.value
            guard looked.insert(key).inserted else { continue }
            if let last = lastSeen[key], now - last < gap {} else { fire.append(code) }
            lastSeen[key] = now
        }
        lastSeen = lastSeen.filter { now - $0.value < gap }
        return fire
    }
}
