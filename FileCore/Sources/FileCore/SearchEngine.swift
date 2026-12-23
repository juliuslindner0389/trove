import Foundation

public struct SearchHit: Sendable, Equatable {
    public var path: String
    public var name: String
    public var isDirectory: Bool
    public var isPackage: Bool
    public var size: Int64
    public var modified: Date
    public var score: Int
}

public struct SearchResults: Sendable {
    public var hits: [SearchHit] = []
    public var total = 0
    /// True when only similar spellings were found.
    public var isApproximate = false
    public init(hits: [SearchHit] = [], total: Int = 0, isApproximate: Bool = false) {
        self.hits = hits; self.total = total; self.isApproximate = isApproximate
    }
}

/// Scans every name in the index in parallel. Callers hold the read lock.
struct SearchEngine {
    let storage: IndexStorage
    let query: SearchQuery
    let limit: Int
    let usage: [Int32: Int]
    let isCancelled: @Sendable () -> Bool

    private struct Candidate { var id: Int32; var score: Int32 }
    private enum Mode { case exact, approximate }

    private let view: IndexView
    private let terms: [[UInt8]]
    private let patterns: [FuzzyPattern?]
    private let scope: Int32?
    private let scopeMissing: Bool
    private let folderName: [UInt8]?
    private let now = Int64(Date().timeIntervalSince1970)

    init(storage: IndexStorage, query: SearchQuery, limit: Int, usage: [Int32: Int], isCancelled: @escaping @Sendable () -> Bool) {
        self.storage = storage
        view = IndexView(storage)
        self.query = query
        self.limit = limit
        self.usage = usage
        self.isCancelled = isCancelled
        terms = query.terms.map { Array($0.utf8) }
        patterns = terms.map(FuzzyPattern.init)
        scope = query.folderPath.flatMap(storage.node(at:))
        scopeMissing = query.folderPath != nil && scope == nil
        folderName = query.folderName.map { Array($0.utf8) }
    }

    func run() -> SearchResults {
        guard !query.isEmpty, !scopeMissing else { return SearchResults() }
        var (best, total) = pass(.exact)
        var approximate = false
        if total == 0, patterns.contains(where: { $0 != nil }) {
            (best, total) = pass(.approximate)
            approximate = total > 0
        }
        return SearchResults(hits: best.map(hit), total: total, isApproximate: approximate)
    }

    private func pass(_ mode: Mode) -> ([Candidate], Int) {
        let chunk = 32_768, count = view.count
        let chunks = (count + chunk - 1) / chunk
        let gate = NSLock()
        var merged: [Candidate] = [], total = 0
        // The hot loop only touches plain pointers. Going through objects here would make
        // all threads compete for the same reference counts.
        let needles = Needles(terms: terms, patterns: mode == .approximate ? patterns : [])
        let raw = needles.items
        DispatchQueue.concurrentPerform(iterations: chunks) { index in
            if isCancelled() { return }
            var local: [Candidate] = [], matched = 0
            for i in (index * chunk)..<min(count, (index + 1) * chunk) {
                if view.flags[i].contains(.removed) { continue }
                let name = view.foldedBytes(Int32(i))
                var possible = true
                for needle in raw where !needle.mayMatch(name) { possible = false; break }
                guard possible, let score = score(i, mode, raw) else { continue }
                matched += 1
                local.append(.init(id: Int32(i), score: score))
                if local.count >= limit * 8 { local = top(local) }
            }
            guard matched > 0 else { return }
            local = top(local)
            gate.lock(); defer { gate.unlock() }
            total += matched
            merged.append(contentsOf: local)
            if merged.count >= limit * 8 { merged = top(merged) }
        }
        withExtendedLifetime(needles) {}
        return (top(merged), total)
    }

    private func top(_ candidates: [Candidate]) -> [Candidate] {
        Array(candidates.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            let first = view.modified[Int(a.id)], second = view.modified[Int(b.id)]
            return first != second ? first > second : a.id < b.id
        }.prefix(limit))
    }

    // MARK: Matching

    private func score(_ i: Int, _ mode: Mode, _ needles: UnsafeMutableBufferPointer<Needles.Item>) -> Int32? {
        let flags = view.flags[i]
        if i == 0 || flags.contains(.removed) { return nil }
        let id = Int32(i)
        let folded = view.foldedBytes(id)
        var quality = 0, matchedLength = 0
        for needle in needles {
            let term = needle.bytes
            let exact = exactQuality(term, in: folded, id: id)
            if let exact {
                quality += exact
            } else if mode == .approximate, needle.masks != nil, let similar = typoQuality(term, in: folded, id: id) {
                quality += similar
            } else { return nil }
            matchedLength += term.count
        }
        guard passesFilters(i, flags, folded) else { return nil }
        if needles.count > 0 {
            quality /= needles.count
            quality -= min(80, max(0, folded.count - matchedLength))
        }

        switch view.tier[i] {
        case .documents: quality += 150
        case .home: quality += 80
        case .apps: quality += 120
        case .system: quality -= 100
        case .noise: quality -= 400
        }
        if flags.contains(.hidden) { quality -= 150 }
        if flags.contains(.directory) { quality += 30 }
        let age = now - Int64(view.modified[i])
        if age < 7 * 86_400 { quality += 60 } else if age < 30 * 86_400 { quality += 40 } else if age < 365 * 86_400 { quality += 20 }
        if !usage.isEmpty, let opened = usage[id] { quality += min(240, 80 * opened) }
        return Int32(quality)
    }

    /// 1000 whole name, 800 start of name, 600 start of a word, 250 anywhere else.
    private func exactQuality(_ term: UnsafeMutableBufferPointer<UInt8>, in name: UnsafeBufferPointer<UInt8>, id: Int32) -> Int? {
        guard name.count >= term.count, let base = name.baseAddress else { return nil }
        let needle = term
        var best: Int?
        var from = 0
        while from + needle.count <= name.count,
              let match = memmem(base + from, name.count - from, needle.baseAddress!, needle.count) {
            let start = UnsafePointer(match.assumingMemoryBound(to: UInt8.self)) - base
            let end = start + needle.count
            let endsWord = end == name.count || !Self.isWord(name[end])
            let value: Int
            if start == 0 {
                if end == name.count || (name[end] == UInt8(ascii: ".") && !name[(end + 1)...].contains(UInt8(ascii: "."))) { return 1000 }
                value = endsWord ? 850 : 800
            } else if startsWord(start, name, id) {
                value = endsWord ? 700 : 600
            } else { value = 250 }
            if value > best ?? 0 { best = value }
            if best! >= 700 { break }
            from = start + 1
        }
        return best
    }

    /// Rates a match with one or two typing mistakes that begins at the start of a word.
    /// Swapped letters count as one mistake.
    private func typoQuality(_ term: UnsafeMutableBufferPointer<UInt8>, in name: UnsafeBufferPointer<UInt8>, id: Int32) -> Int? {
        let allowed = term.count >= 8 ? 2 : 1
        var best: Int?
        for start in 0..<name.count {
            // The first letter is almost never wrong, except when it was swapped with the second.
            guard name[start] == term[0] || name[start] == term[1], start == 0 || startsWord(start, name, id) else { continue }
            let width = min(name.count - start, term.count + allowed)
            guard width + allowed >= term.count else { break }
            var older = [Int](repeating: 0, count: width + 1), previous = Array(0...width), row = previous
            for i in 1...term.count {
                row[0] = i
                for j in stride(from: 1, through: width, by: 1) {
                    let a = term[i - 1], b = name[start + j - 1]
                    row[j] = min(previous[j] + 1, row[j - 1] + 1, previous[j - 1] + (a == b ? 0 : 1))
                    if i > 1, j > 1, a == name[start + j - 2], term[i - 2] == b { row[j] = min(row[j], older[j - 2] + 1) }
                }
                (older, previous) = (previous, row)
            }
            let mistakes = previous.min()!
            if mistakes <= allowed { best = max(best ?? 0, 500 - 100 * mistakes + (start == 0 ? 100 : 0)) }
        }
        return best
    }

    private func startsWord(_ i: Int, _ folded: UnsafeBufferPointer<UInt8>, _ id: Int32) -> Bool {
        if !Self.isWord(folded[i - 1]) { return true }
        if Self.isDigit(folded[i]) != Self.isDigit(folded[i - 1]) { return true }
        // camelCase: folding hides capitals, so look at the original when positions line up.
        let original = view.nameBytes(id)
        guard original.count == folded.count else { return false }
        return (65...90).contains(original[i]) && !(65...90).contains(original[i - 1])
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 48 && byte <= 57 }
    private static func isWord(_ byte: UInt8) -> Bool { byte >= 0x80 || isDigit(byte) || (byte >= 97 && byte <= 122) }

    private func passesFilters(_ i: Int, _ flags: NodeFlags, _ folded: UnsafeBufferPointer<UInt8>) -> Bool {
        let isFolder = flags.contains(.directory) && !flags.contains(.package)
        if query.includesFolders || !query.extensions.isEmpty {
            if isFolder {
                if !query.includesFolders { return false }
            } else {
                guard let dot = folded.lastIndex(of: UInt8(ascii: ".")), folded.count - dot <= 16,
                      query.extensions.contains(String(decoding: folded[(dot + 1)...], as: UTF8.self)) else { return false }
            }
        }
        if query.minSize != nil || query.maxSize != nil {
            if flags.contains(.directory) { return false }
            if let least = query.minSize, storage.size(of: Int32(i)) < least { return false }
            if let most = query.maxSize, storage.size(of: Int32(i)) > most { return false }
        }
        if let after = query.after, Int64(view.modified[i]) < Int64(after.timeIntervalSince1970) { return false }
        if let before = query.before, Int64(view.modified[i]) >= Int64(before.timeIntervalSince1970) { return false }
        if scope != nil || folderName != nil {
            var inScope = scope == nil || scope == 0, inNamed = folderName == nil
            var node = view.parent[i]
            while node > 0, !(inScope && inNamed) {
                if node == scope { inScope = true }
                if let folderName, view.foldedBytes(node).elementsEqual(folderName) { inNamed = true }
                node = view.parent[Int(node)]
            }
            if !inScope || !inNamed { return false }
        }
        return true
    }

    private func hit(_ candidate: Candidate) -> SearchHit {
        let i = Int(candidate.id), flags = storage.flags[i]
        return SearchHit(path: storage.path(candidate.id), name: storage.name(candidate.id),
                         isDirectory: flags.contains(.directory), isPackage: flags.contains(.package),
                         size: flags.contains(.directory) ? 0 : storage.size(of: candidate.id), modified: Date(timeIntervalSince1970: TimeInterval(storage.modified[i])),
                         score: Int(candidate.score))
    }
}

/// The search terms as plain memory, for the quick check that rules out most names.
private final class Needles {
    struct Item {
        let bytes: UnsafeMutableBufferPointer<UInt8>
        let masks: UnsafeMutablePointer<UInt64>?
        let length: Int

        func mayMatch(_ name: UnsafeBufferPointer<UInt8>) -> Bool {
            if name.count >= length, memmem(name.baseAddress!, name.count, bytes.baseAddress!, length) != nil { return true }
            guard let masks else { return false }
            return FuzzyPattern.mayMatch(masks: masks, length: length, name)
        }
    }

    let items: UnsafeMutableBufferPointer<Item>

    init(terms: [[UInt8]], patterns: [FuzzyPattern?]) {
        items = .allocate(capacity: terms.count)
        for (i, term) in terms.enumerated() {
            let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: term.count)
            _ = bytes.initialize(from: term)
            var masks: UnsafeMutablePointer<UInt64>?
            if i < patterns.count, let pattern = patterns[i] {
                masks = .allocate(capacity: 256)
                masks!.initialize(from: pattern.masks, count: 256)
            }
            items.initializeElement(at: i, to: Item(bytes: bytes, masks: masks, length: term.count))
        }
    }

    deinit {
        for item in items { item.bytes.deallocate(); item.masks?.deallocate() }
        items.deallocate()
    }
}

/// Rough check for a term with up to two mistakes anywhere in a name (Myers' bit-parallel algorithm).
struct FuzzyPattern {
    private(set) var masks = [UInt64](repeating: 0, count: 256)

    init?(_ term: [UInt8]) {
        guard term.count >= 4, term.count <= 64 else { return nil }
        for (i, byte) in term.enumerated() { masks[Int(byte)] |= 1 << UInt64(i) }
    }

    static func mayMatch(masks: UnsafeMutablePointer<UInt64>, length: Int, _ text: UnsafeBufferPointer<UInt8>) -> Bool {
        // Two swapped letters cost two steps here, so shorter terms need the same allowance;
        // longer ones may contain two swaps.
        let allowed = length >= 8 ? 4 : 2
        guard text.count + allowed >= length else { return false }
        let last: UInt64 = 1 << UInt64(length - 1)
        var positive = ~UInt64(0), negative: UInt64 = 0, score = length
        for byte in text {
            let equal = masks[Int(byte)]
            let vertical = equal | negative
            let horizontal = (((equal & positive) &+ positive) ^ positive) | equal
            var up = negative | ~(horizontal | positive)
            var down = positive & horizontal
            if up & last != 0 { score += 1 }
            if down & last != 0 { score -= 1; if score <= allowed { return true } }
            up <<= 1; down <<= 1
            positive = down | ~(vertical | up)
            negative = up & vertical
        }
        return false
    }
}
