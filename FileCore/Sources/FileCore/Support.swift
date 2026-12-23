import Foundation
import Synchronization

/// Growable list of plain values. It never moves, because its whole address range is reserved from the start,
/// so search threads can read it without copies. Only the filled part takes memory, and none while it shows a file.
final class Column<T: BitwiseCopyable> {
    let base: UnsafeMutablePointer<T>
    private(set) var count = 0
    /// Offsets into the text have 32 bits, so nothing gets larger than this.
    private let space = 1 << 32
    private let capacity: Int

    init() {
        capacity = space / MemoryLayout<T>.stride
        let start = mmap(nil, space, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0)
        guard let start, start != MAP_FAILED else { fatalError("No address space for the file index") }
        base = start.bindMemory(to: T.self, capacity: capacity)
    }

    deinit { munmap(base, space) }

    subscript(i: Int) -> T {
        get { base[i] }
        set { base[i] = newValue }
    }

    func append(_ value: T) {
        precondition(count < capacity)
        base[count] = value
        count += 1
    }

    func append(_ source: UnsafeBufferPointer<T>) {
        guard let start = source.baseAddress, !source.isEmpty else { return }
        precondition(count + source.count <= capacity)
        (base + count).update(from: start, count: source.count)
        count += source.count
    }

    var bytes: UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: base, count: count * MemoryLayout<T>.stride) }

    /// Shows `n` values of an open file instead, starting on a page. Changes stay in memory and never reach the file.
    func map(_ file: Int32, at offset: Int, count n: Int) -> Bool {
        guard n <= capacity, mmap(base, n * MemoryLayout<T>.stride, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_FIXED, file, off_t(offset)) != MAP_FAILED else { return false }
        count = n
        return true
    }
}

/// Many searches may read at once; index updates get exclusive access.
final class ReadWriteLock {
    private let lock = UnsafeMutablePointer<pthread_rwlock_t>.allocate(capacity: 1)
    init() { pthread_rwlock_init(lock, nil) }
    deinit { pthread_rwlock_destroy(lock); lock.deallocate() }

    func read<R>(_ body: () throws -> R) rethrows -> R {
        pthread_rwlock_rdlock(lock); defer { pthread_rwlock_unlock(lock) }
        return try body()
    }

    func write<R>(_ body: () throws -> R) rethrows -> R {
        pthread_rwlock_wrlock(lock); defer { pthread_rwlock_unlock(lock) }
        return try body()
    }
}

/// Tells running work from any thread that it is no longer needed.
final class Flag: Sendable {
    private let value = Atomic(false)
    var isSet: Bool { value.load(ordering: .relaxed) }
    func set() { value.store(true, ordering: .relaxed) }
}

enum Fold {
    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    /// Case- and accent-insensitive form used on both sides of every comparison.
    static func string(_ s: String) -> String { s.folding(options: options, locale: nil) }
    static func bytes(_ s: String) -> [UInt8] { Array(string(s).utf8) }
}
