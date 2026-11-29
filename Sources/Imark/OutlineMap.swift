import Foundation
import ImarkRender

/// The outline's headings matched to the headings of an editor's buffer.
///
/// The outline comes from the last render of the file. A buffer with unsaved
/// changes may have moved, added, removed or renamed headings since, so the
/// outline's own lines can point at the wrong place. The two lists are matched
/// as a diff of their titles: a heading keeps its partner while others come and
/// go around it, a repeated title is told apart by its order, and a title is
/// only ever matched to the same title — never to a longer one that contains
/// it. A heading renamed in place is matched to whatever took its place
/// between the same two neighbours.
///
/// Built once per buffer and outline. Scrolling only looks things up in it.
struct OutlineMap {
    let outline: [TocEntry]
    let buffer: [HeadingPlace]
    /// For each outline entry, by position, the buffer heading it is now.
    private(set) var partner: [Int?]
    /// For each buffer heading, by position, the outline entry it was.
    private(set) var owner: [Int?]

    init(outline: [TocEntry], buffer: [HeadingPlace]) {
        self.outline = outline
        self.buffer = buffer
        let old = outline.map { Self.key($0.title) }
        let new = buffer.map { Self.key($0.title) }
        var partner = [Int?](repeating: nil, count: old.count)
        var owner = [Int?](repeating: nil, count: new.count)

        var removed = IndexSet()
        var inserted = IndexSet()
        for change in new.difference(from: old).inferringMoves() {
            switch change {
            case let .remove(offset, _, moved):
                removed.insert(offset)
                if let moved { partner[offset] = moved; owner[moved] = offset }
            case let .insert(offset, _, moved):
                inserted.insert(offset)
                if let moved { owner[offset] = moved; partner[moved] = offset }
            }
        }

        // What the diff kept, pair by pair and in order. These are the anchors
        // a renamed heading is placed between.
        var kept: [(old: Int, new: Int)] = []
        var next = 0
        for index in old.indices where !removed.contains(index) {
            while inserted.contains(next) { next += 1 }
            partner[index] = next
            owner[next] = index
            kept.append((index, next))
            next += 1
        }

        // Between two kept headings, as many unmatched on each side: renamed
        // in place, one for one.
        let bounds = [(old: -1, new: -1)] + kept + [(old: old.count, new: new.count)]
        for (before, after) in zip(bounds, bounds.dropFirst()) {
            let lost = (before.old + 1 ..< after.old).filter { partner[$0] == nil }
            let found = (before.new + 1 ..< after.new).filter { owner[$0] == nil }
            guard !lost.isEmpty, lost.count == found.count else { continue }
            for (o, n) in zip(lost, found) {
                partner[o] = n
                owner[n] = o
            }
        }

        self.partner = partner
        self.owner = owner
    }

    /// What a title is compared on: its letters and digits, in lower case. The
    /// outline and the buffer's titles come out of the same renderer, so this
    /// only forgives spacing, punctuation and a change of case.
    static func key(_ title: String) -> String {
        String(String.UnicodeScalarView(title.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    /// The buffer line an outline entry's heading is on now. One the buffer no
    /// longer has is placed as far from its nearest matched predecessor as it
    /// was in the file; with none, the file's own line.
    func line(of entry: TocEntry) -> Int? {
        guard let index = outline.firstIndex(where: { $0.id == entry.id }) else { return entry.line }
        if let match = partner[index] { return buffer[match].line }
        guard let saved = entry.line else { return nil }
        for earlier in stride(from: index - 1, through: 0, by: -1) {
            guard let match = partner[earlier], let was = outline[earlier].line else { continue }
            return max(0, buffer[match].line + saved - was)
        }
        return saved
    }

    /// The outline entry for a buffer line at the top of an editor: the last
    /// heading at or above it that the outline knows. Nil above them all.
    func activeID(atOrAbove top: Int) -> String? {
        // Asked on every scroll: the last heading at or above, by halving.
        var low = 0
        var high = buffer.count
        while low < high {
            let middle = (low + high) / 2
            if buffer[middle].line <= top { low = middle + 1 } else { high = middle }
        }
        for index in stride(from: low - 1, through: 0, by: -1) {
            if let entry = owner[index] { return outline[entry].id }
        }
        return nil
    }
}
