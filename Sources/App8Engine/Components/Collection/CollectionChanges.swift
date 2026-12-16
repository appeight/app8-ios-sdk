import Foundation

/// What changed between two states of a collection, by section key and item identity
/// (collections.md, "Animated Changes"). Index paths follow `performBatchUpdates`: removals
/// are in the old state, insertions in the new one.
struct CollectionChanges: Equatable {
    struct Move: Equatable { let from: IndexPath; let to: IndexPath }

    var removedSections = IndexSet()
    var addedSections = IndexSet()
    var removed: [IndexPath] = []
    var added: [IndexPath] = []
    var moved: [Move] = []

    var isEmpty: Bool { self == CollectionChanges() }
    var replacesSections: Bool { !removedSections.isEmpty && !addedSections.isEmpty }

    /// Nil when the kept sections changed order, or a key is used twice: the list reloads.
    init?(from old: [(key: String, items: [String])], to new: [(key: String, items: [String])]) {
        self.init()
        let oldIndex = Dictionary(old.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { first, _ in first })
        let newIndex = Dictionary(new.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { first, _ in first })
        guard oldIndex.count == old.count, newIndex.count == new.count else { return nil }
        let kept = old.map(\.key).filter { newIndex[$0] != nil }
        guard kept == new.map(\.key).filter({ oldIndex[$0] != nil }) else { return nil }

        removedSections = IndexSet(old.indices.filter { newIndex[old[$0].key] == nil })
        addedSections = IndexSet(new.indices.filter { oldIndex[new[$0].key] == nil })
        for key in kept {
            guard let o = oldIndex[key], let n = newIndex[key] else { continue }
            for change in new[n].items.difference(from: old[o].items).inferringMoves() {
                switch change {
                case .remove(let offset, _, let to):
                    if let to { moved.append(Move(from: IndexPath(item: offset, section: o), to: IndexPath(item: to, section: n))) }
                    else { removed.append(IndexPath(item: offset, section: o)) }
                case .insert(let offset, _, let from):
                    if from == nil { added.append(IndexPath(item: offset, section: n)) }
                }
            }
        }
    }

    private init() {}

    /// One identity per item: its key, or its position when it has none; a repeated key is numbered.
    static func identities(_ ids: [String?]) -> [String] {
        var seen: [String: Int] = [:]
        return ids.enumerated().map { index, id in
            let base = id ?? "@\(index)"
            let count = seen[base, default: 0]
            seen[base] = count + 1
            return count == 0 ? base : "\(base)#\(count)"
        }
    }
}
