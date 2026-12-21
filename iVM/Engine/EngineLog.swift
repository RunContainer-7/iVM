import Foundation

/// One append-only log for the local RV32 engine, at
/// `Documents/ivm-engine.log`.
///
/// A hard failure — a fault inside generated code, or iOS terminating the app
/// for memory — cannot put a message on screen. The last line left in this
/// file says what the session was doing when it stopped: how much RAM it
/// asked for, which engine it picked, and whether a translated block had
/// started.
enum EngineLog {
    private static let lock = NSLock()
    private static let maximumBytes = 256 * 1024

    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ivm-engine.log")
    }

    static func write(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(message)\n"
        lock.lock()
        defer { lock.unlock() }

        let url = fileURL
        let manager = FileManager.default
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize, size > maximumBytes {
            try? manager.removeItem(at: url)
        }
        if !manager.fileExists(atPath: url.path) {
            manager.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }
}
