import Foundation

/// Reads and writes per-feature `FeatureSession` records.
///
/// The session file is independent of the launchd sentinel file
/// (`Paths.sentinelFile(for:)`); see the note on `Paths.sentinelFile` for
/// why. Sessions are written atomically with ISO-8601 dates and sorted keys
/// so they diff cleanly in source-control-style inspection.
public struct FeatureStateStore: Sendable {
    public static let shared = FeatureStateStore()

    private let baseDirectory: URL?

    /// Creates a store backed by `Paths.appSupportDirectory` when
    /// `baseDirectory` is `nil`, or a custom directory (useful in tests).
    public init(baseDirectory: URL? = nil) {
        self.baseDirectory = baseDirectory
    }

    private func sessionURL(for feature: Feature) -> URL {
        if let baseDirectory {
            return baseDirectory.appendingPathComponent("state-\(feature.rawValue).json")
        }
        return Paths.sessionFile(for: feature)
    }

    private func sentinelURL(for feature: Feature) -> URL {
        if let baseDirectory {
            return baseDirectory.appendingPathComponent("sentinel-\(feature.rawValue)")
        }
        return Paths.sentinelFile(for: feature)
    }

    private func ensureDirectoryExists() throws {
        if let baseDirectory {
            try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        } else {
            try Paths.ensureAppSupportDirectoryExists()
        }
    }

    public func read(_ feature: Feature) -> FeatureSession? {
        let url = sessionURL(for: feature)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONCoding.iso8601Decoder().decode(FeatureSession.self, from: data)
    }

    public func write(_ session: FeatureSession) throws {
        try ensureDirectoryExists()
        let data = try JSONCoding.iso8601Encoder().encode(session)
        try data.write(to: sessionURL(for: session.feature), options: .atomic)
    }

    public func clear(_ feature: Feature) {
        try? FileManager.default.removeItem(at: sessionURL(for: feature))
    }

    public func touchSentinel(for feature: Feature) throws {
        try ensureDirectoryExists()
        let url = sentinelURL(for: feature)
        if !FileManager.default.fileExists(atPath: url.path) {
            try Data().write(to: url, options: .atomic)
        }
    }

    public func removeSentinel(for feature: Feature) {
        try? FileManager.default.removeItem(at: sentinelURL(for: feature))
    }

    public func sentinelExists(for feature: Feature) -> Bool {
        FileManager.default.fileExists(atPath: sentinelURL(for: feature).path)
    }
}
