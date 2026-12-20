//
//  BoundTextWriter.swift
//  App8Engine
//

import Foundation

/// Writes a text input's text into its `bindVariable` 50 ms after the last
/// change, and at once when anything asks for it: an action that is about to
/// run (a tap on a button, Return, `onSubmit`) or the field losing focus.
/// Before, the write came only after the 50 ms, so an action run within them
/// read the text as it was before the last keystrokes.
@MainActor
final class BoundTextWriter {

    private let write: (String) -> Void
    private var pending: String?
    private var timer: Timer?

    init(write: @escaping (String) -> Void) {
        self.write = write
    }

    /// A change typed into the field: written after 50 ms of quiet.
    func changed(_ text: String) {
        pending = text
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        BoundTextWriter.waiting.insert(ObjectIdentifier(self))
        BoundTextWriter.registry[ObjectIdentifier(self)] = WeakWriter(self)
    }

    /// Writes the waiting text now, if any.
    func flush() {
        timer?.invalidate()
        timer = nil
        BoundTextWriter.waiting.remove(ObjectIdentifier(self))
        guard let text = pending else { return }
        pending = nil
        write(text)
    }

    /// Drops a waiting write (the variable changed from outside).
    func cancel() {
        timer?.invalidate()
        timer = nil
        pending = nil
        BoundTextWriter.waiting.remove(ObjectIdentifier(self))
    }

    var hasPending: Bool { pending != nil }

    // MARK: - Every writer with a waiting text

    private final class WeakWriter {
        weak var writer: BoundTextWriter?
        init(_ writer: BoundTextWriter) { self.writer = writer }
    }

    private static var registry: [ObjectIdentifier: WeakWriter] = [:]
    private static var waiting: Set<ObjectIdentifier> = []

    /// Writes every waiting text now. Runs before each action, so an action
    /// always reads what is in the fields.
    static func flushAll() {
        guard !waiting.isEmpty else { return }
        for id in waiting {
            registry[id]?.writer?.flush()
        }
        waiting.removeAll()
        registry = registry.filter { $0.value.writer != nil }
    }
}
