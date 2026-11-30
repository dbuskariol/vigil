import Foundation
import Synchronization

/// Append-only JSONL log of `StatsEvent`s.
///
/// One event per line, ISO-8601 dates, no pretty-printing (each event must
/// be a single line so partial-write recovery is per-line). Writes are
/// `synchronize()`-ed before the file handle is closed, so a power loss
/// at most loses the in-flight event, never corrupts earlier ones.
///
/// `append(_:)` is idempotent for `sessionEnded` events: if the log
/// already contains a `sessionEnded` for the same `sessionID`, the new
/// write is silently dropped. This makes multi-process emission safe
/// without cross-process file locking: the CLI's user-disable path and
/// the agent's signal/expiry paths can both try to emit for the same
/// session, and only the first one persists.
public final class StatsLog: Sendable {
    public static let shared = StatsLog()

    private let customFileURL: URL?
    private let lock = Mutex<Void>(())

    public init(fileURL: URL? = nil) {
        self.customFileURL = fileURL
    }

    private var fileURL: URL {
        customFileURL ?? Paths.statsLogFile
    }

    public func append(_ event: StatsEvent) {
        lock.withLock { _ in
            if case .sessionEnded(let payload) = event,
               readAllUnsafe().contains(where: { existing in
                   if case .sessionEnded(let p) = existing { return p.sessionID == payload.sessionID }
                   return false
               }) {
                return
            }
            appendUnsafe(event)
        }
    }

    public func readAll() -> [StatsEvent] {
        lock.withLock { _ in readAllUnsafe() }
    }

    public func reset() {
        lock.withLock { _ in
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    // MARK: - Lock-confined internals

    private func appendUnsafe(_ event: StatsEvent) {
        // No `.prettyPrinted`: each event must fit on a single line so the
        // log is line-recoverable after partial writes.
        guard let data = try? JSONCoding.iso8601Encoder(prettyPrinted: false).encode(event) else {
            fputs("StatsLog: failed to encode event\n", stderr)
            return
        }
        var line = data
        line.append(0x0A) // \n

        let url = fileURL
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if !FileManager.default.fileExists(atPath: url.path) {
                try Data().write(to: url, options: .atomic)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try handle.synchronize()
        } catch {
            fputs("StatsLog: append failed: \(error)\n", stderr)
        }
    }

    private func readAllUnsafe() -> [StatsEvent] {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return []
        }
        let decoder = JSONCoding.iso8601Decoder()
        return data
            .split(separator: 0x0A, omittingEmptySubsequences: true)
            .compactMap { try? decoder.decode(StatsEvent.self, from: Data($0)) }
    }
}
