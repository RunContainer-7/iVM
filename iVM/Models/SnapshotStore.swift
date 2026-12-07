import Foundation

/// One saved state as the library and the overview show it.
struct SnapshotSummary: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var createdAt: Date
    var byteCount: Int
    var memoryMB: Int

    var fileName: String { "\(id.uuidString).ivms" }

    var sizeText: String {
        if byteCount >= 1024 * 1024 {
            return String(format: "%.1f MB", Double(byteCount) / (1024 * 1024))
        }
        return "\(byteCount / 1024) KB"
    }
}

/// The on-disk side of snapshots: one `.ivms` file per state, plus a small
/// index so the overview can list them without opening every one.
enum SnapshotStore {
    static let indexName = "snapshots.json"
    /// The index is read and written from the UI thread and the machine's
    /// worker thread. One lock keeps the read-modify-write from losing an
    /// entry created while another was deleted.
    private static let lock = NSLock()

    static func load(from directory: URL) -> [SnapshotSummary] {
        lock.lock()
        defer { lock.unlock() }
        return loadUnlocked(from: directory)
    }

    private static func loadUnlocked(from directory: URL) -> [SnapshotSummary] {
        let manifest = directory.appendingPathComponent(indexName)
        guard let data = try? Data(contentsOf: manifest) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let records = try? decoder.decode([SnapshotSummary].self, from: data) else {
            return []
        }
        // A record whose file went away is noise, not a snapshot.
        return records.filter { FileManager.default.fileExists(atPath: url(for: $0, in: directory).path) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    static func save(_ snapshots: [SnapshotSummary], to directory: URL) {
        lock.lock()
        defer { lock.unlock() }
        saveUnlocked(snapshots, to: directory)
    }

    private static func saveUnlocked(_ snapshots: [SnapshotSummary], to directory: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshots) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent(indexName), options: .atomic)
    }

    /// Writes a state and adds it to the index. The caller already has the
    /// bytes in memory; this only writes them once.
    static func write(
        _ state: Data,
        named name: String,
        to directory: URL
    ) throws -> SnapshotSummary {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = SnapshotSummary(
            id: UUID(),
            name: trimmed.isEmpty ? "Saved state" : trimmed,
            createdAt: Date(),
            byteCount: state.count,
            memoryMB: MachineSnapshot.memoryMB(in: state)
        )
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try state.write(to: url(for: summary, in: directory), options: .atomic)
        } catch {
            throw SnapshotError.writeFailed(error.localizedDescription)
        }

        lock.lock()
        var all = loadUnlocked(from: directory)
        all.removeAll { $0.id == summary.id }
        all.insert(summary, at: 0)
        saveUnlocked(all, to: directory)
        lock.unlock()
        return summary
    }

    static func remove(_ summary: SnapshotSummary, from directory: URL) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url(for: summary, in: directory))
        var all = loadUnlocked(from: directory)
        all.removeAll { $0.id == summary.id }
        saveUnlocked(all, to: directory)
    }

    static func url(for summary: SnapshotSummary, in directory: URL) -> URL {
        directory.appendingPathComponent(summary.fileName)
    }
}
