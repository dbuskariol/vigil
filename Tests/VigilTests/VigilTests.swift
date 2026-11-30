import Foundation
import Testing
@testable import VigilCore
@testable import VigilIdentifiers

@Suite("Vigil Core & Invariants")
struct VigilTests {

    // MARK: - IPC & Sudoers Contract

    @Test("IPC contract version and sudoers verbs remain stable")
    func ipcContractInvariants() {
        #expect(VigilIdentifiers.bundleID == "com.vigil.app")
        #expect(VigilIdentifiers.IPCContractVersion == 1)
        #expect(VigilIdentifiers.sudoersVerbs == [
            "privileged-pmset-batch *",
            "approval-status",
            "privileged-version",
            "privileged-ipc-version",
        ])

        let line = VigilIdentifiers.sudoersLine(for: "alice")
        let helper = VigilIdentifiers.privilegedHelperPath
        #expect(line == "alice ALL=(root) NOPASSWD: \(helper) privileged-pmset-batch *, \(helper) approval-status, \(helper) privileged-version, \(helper) privileged-ipc-version")
    }

    @Test("Helper install script quotes paths and validates with visudo")
    func helperInstallScriptSafety() {
        let script = ShellQuoting.helperInstallScript(
            sourcePath: "/Applications/Vigil.app/Contents/Resources/vigil",
            user: "alice"
        )
        #expect(script.contains("set -e"))
        #expect(script.contains("'/Applications/Vigil.app/Contents/Resources/vigil'"))
        #expect(script.contains("'\(VigilIdentifiers.privilegedHelperPath)'"))
        #expect(script.contains("/usr/sbin/visudo -cf '\(VigilIdentifiers.sudoersPath)'"))
    }

    // MARK: - PMSet Allowlist

    @Test("PMSet allowlist accepts valid Lid-Awake enable and restore batches")
    func pmsetAllowlistValidBatches() {
        #expect(PMSetAllowlist.isAllowed(["-a", "disablesleep", "1", "sleep", "0", "disksleep", "0", "ttyskeepawake", "1", "tcpkeepalive", "1"]))
        #expect(PMSetAllowlist.isAllowed(["-a", "disablesleep", "0"]))
        #expect(PMSetAllowlist.isAllowed(["-c", "sleep", "10", "disksleep", "10", "ttyskeepawake", "1", "tcpkeepalive", "1"]))
        #expect(PMSetAllowlist.isAllowed(["-b", "sleep", "86400", "disksleep", "0"]))
    }

    @Test("PMSet allowlist rejects invalid flags, settings, and out-of-range values")
    func pmsetAllowlistRejectsInvalid() {
        #expect(!PMSetAllowlist.isAllowed([]))
        #expect(!PMSetAllowlist.isAllowed(["-g"]))
        #expect(!PMSetAllowlist.isAllowed(["-a", "disablesleep", "2"]))
        #expect(!PMSetAllowlist.isAllowed(["-a", "disablesleep", "-1"]))
        #expect(!PMSetAllowlist.isAllowed(["-a", "sleep", "86401"]))
        #expect(!PMSetAllowlist.isAllowed(["-a", "hibernatemode", "0"]))
        #expect(!PMSetAllowlist.isAllowed(["-a", "sleep"])) // missing value
        #expect(!PMSetAllowlist.isAllowed(["-a", "sleep", "abc"]))
    }

    // MARK: - Shell & AppleScript Quoting

    @Test("Shell and AppleScript quoting escape special characters")
    func quotingHelpers() {
        #expect(ShellQuoting.shellQuote("/Applications/Vigil.app") == "'/Applications/Vigil.app'")
        #expect(ShellQuoting.shellQuote("it's a test") == "'it'\\''s a test'")
        #expect(ShellQuoting.appleScriptString("echo \"hi\" \\") == "\"echo \\\"hi\\\" \\\\\"")
    }

    // MARK: - Duration & Formatting

    @Test("Duration presets have stable raw values and expiry math")
    func durationPresetsAndExpiry() {
        #expect(Duration.allCases.map(\.rawValue) == ["indefinite", "5m", "10m", "15m", "30m", "1h", "2h", "5h"])
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(Duration.indefinite.expiry(from: start) == nil)
        #expect(Duration.m5.expiry(from: start) == start.addingTimeInterval(300))
        #expect(Duration.h2.expiry(from: start) == start.addingTimeInterval(7200))
    }

    @Test("Compact duration formatting across unit boundaries")
    func durationCompactFormat() {
        #expect(DurationFormat.compact(seconds: 0) == "0s")
        #expect(DurationFormat.compact(seconds: 45) == "45s")
        #expect(DurationFormat.compact(seconds: 60) == "1m")
        #expect(DurationFormat.compact(seconds: 312) == "5m 12s")
        #expect(DurationFormat.compact(seconds: 3600) == "1h")
        #expect(DurationFormat.compact(seconds: 4980) == "1h 23m")
        #expect(DurationFormat.compact(seconds: 86400) == "1d")
        #expect(DurationFormat.compact(seconds: 187_200) == "2d 4h")
    }

    // MARK: - FeatureSession & Persistence

    @Test("FeatureSession decodes legacy v0.2.1 JSON without batteryFloorPercent")
    func featureSessionLegacyDecode() throws {
        let legacyJSON = """
        {
          "duration": "1h",
          "enabledAt": "2026-01-15T10:00:00Z",
          "feature": "lid-awake",
          "id": "11111111-2222-3333-4444-555555555555"
        }
        """
        let session = try JSONCoding.iso8601Decoder().decode(FeatureSession.self, from: Data(legacyJSON.utf8))
        #expect(session.feature == .lidAwake)
        #expect(session.duration == .h1)
        #expect(session.batteryFloorPercent == nil)
        #expect(session.expiresAt == session.enabledAt.addingTimeInterval(3600))
    }

    @Test("FeatureStateStore isolates session files and sentinels")
    func featureStateStoreLifecycle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vigil-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = FeatureStateStore(baseDirectory: tempDir)
        let session = FeatureSession(
            feature: .caffeinate,
            enabledAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: .m30,
            batteryFloorPercent: 15
        )

        #expect(store.read(.caffeinate) == nil)
        #expect(!store.sentinelExists(for: .caffeinate))

        try store.write(session)
        try store.touchSentinel(for: .caffeinate)

        #expect(store.read(.caffeinate) == session)
        #expect(store.sentinelExists(for: .caffeinate))
        #expect(store.read(.lidAwake) == nil)

        store.clear(.caffeinate)
        store.removeSentinel(for: .caffeinate)

        #expect(store.read(.caffeinate) == nil)
        #expect(!store.sentinelExists(for: .caffeinate))
    }

    // MARK: - SessionMetrics & LiveLifetime

    @Test("SessionMetrics and liveLifetime include in-flight elapsed and lid-closed time")
    func sessionMetricsAndLiveLifetime() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let closedAt = start.addingTimeInterval(100)
        let now = start.addingTimeInterval(160)

        let session = FeatureSession(feature: .lidAwake, enabledAt: start, duration: .h1)
        let snapshot = StatusReport.FeatureSnapshot(
            feature: .lidAwake,
            active: true,
            agentRunning: true,
            session: session,
            lid: .init(currentClosedSince: closedAt, lastClosedSeconds: 25, accumulatedClosedSeconds: 40),
            stats: .init(
                sessionCount: 2,
                totalEnabledSeconds: 500,
                totalLidClosedSeconds: 120,
                longestSessionSeconds: 300,
                lastEnabledAt: start.addingTimeInterval(-1000),
                danglingSessionCount: 0,
                lastEndReason: .userDisabled
            )
        )

        let metrics = snapshot.currentSessionMetrics(now: now)
        #expect(metrics?.elapsedSeconds == 160)
        #expect(metrics?.lidClosedSeconds == 100) // 40 accumulated + 60 in-flight
        #expect(metrics?.lastLidCloseSeconds == 25)

        let live = snapshot.liveLifetime(now: now)
        #expect(live.sessionCount == 3)
        #expect(live.totalEnabledSeconds == 660)
        #expect(live.totalLidClosedSeconds == 220)
        #expect(live.longestSessionSeconds == 300)
        #expect(live.hasInFlightSession)
    }

    @Test("Caffeinate SessionMetrics omits lid tracking")
    func caffeinateMetricsHasNoLid() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let session = FeatureSession(feature: .caffeinate, enabledAt: start, duration: .indefinite)
        let metrics = SessionMetrics.compute(
            session: session,
            accumulatedLidClosedSeconds: 50,
            lidClosedSince: start,
            lastLidCloseSeconds: 10,
            at: start.addingTimeInterval(90),
            tracksLid: false
        )
        #expect(metrics.elapsedSeconds == 90)
        #expect(metrics.lidClosedSeconds == nil)
        #expect(metrics.lastLidCloseSeconds == nil)
    }

    // MARK: - StatsEvent, StatsAggregate & StatsLog

    @Test("StatsEvent.EndReason decodes unrecognized future raw values as .unknown")
    func endReasonForwardCompatibility() throws {
        let data = Data("\"thermalThrottle\"".utf8)
        let decoded = try JSONDecoder().decode(StatsEvent.EndReason.self, from: data)
        #expect(decoded == .unknown)
    }

    @Test("StatsAggregate folds events, deduplicates sessionEnded, and surfaces dangling sessions")
    func statsAggregateFold() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let id1 = UUID()
        let id2 = UUID()

        let events: [StatsEvent] = [
            .sessionStarted(.init(sessionID: id1, feature: .lidAwake, timestamp: t0, duration: .h1)),
            .sessionEnded(.init(
                sessionID: id1,
                feature: .lidAwake,
                startedAt: t0,
                endedAt: t0.addingTimeInterval(120),
                endReason: .batteryThreshold,
                elapsedSeconds: 120,
                lidClosedSeconds: 45,
                lastLidCloseSeconds: 45
            )),
            // Duplicate sessionEnded for id1 must be ignored (first writer wins).
            .sessionEnded(.init(
                sessionID: id1,
                feature: .lidAwake,
                startedAt: t0,
                endedAt: t0.addingTimeInterval(125),
                endReason: .interrupted,
                elapsedSeconds: 125,
                lidClosedSeconds: 50,
                lastLidCloseSeconds: 50
            )),
            // Dangling session with no end event.
            .sessionStarted(.init(sessionID: id2, feature: .caffeinate, timestamp: t0.addingTimeInterval(300), duration: .m15)),
        ]

        let aggregate = StatsAggregate.fold(events: events)
        let lidStats = aggregate.perFeature[.lidAwake]
        #expect(lidStats?.sessionCount == 1)
        #expect(lidStats?.totalEnabledSeconds == 120)
        #expect(lidStats?.totalLidClosedSeconds == 45)
        #expect(lidStats?.longestSessionSeconds == 120)
        #expect(lidStats?.lastEndReason == .batteryThreshold)

        #expect(aggregate.danglingSessions.count == 1)
        #expect(aggregate.danglingSessions.first?.sessionID == id2)
    }

    @Test("StatsLog enforces sessionEnded idempotency and skips corrupt JSONL lines")
    func statsLogIdempotencyAndRecovery() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vigil-stats-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logURL = tempDir.appendingPathComponent("stats-events.jsonl")
        let log = StatsLog(fileURL: logURL)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let sid = UUID()
        let end1 = StatsEvent.sessionEnded(.init(
            sessionID: sid,
            feature: .caffeinate,
            startedAt: t0,
            endedAt: t0.addingTimeInterval(60),
            endReason: .userDisabled,
            elapsedSeconds: 60,
            lidClosedSeconds: nil,
            lastLidCloseSeconds: nil
        ))
        let end2 = StatsEvent.sessionEnded(.init(
            sessionID: sid,
            feature: .caffeinate,
            startedAt: t0,
            endedAt: t0.addingTimeInterval(65),
            endReason: .interrupted,
            elapsedSeconds: 65,
            lidClosedSeconds: nil,
            lastLidCloseSeconds: nil
        ))

        log.append(end1)
        log.append(end2) // duplicate sessionID should be ignored

        // Inject a truncated/corrupt line to verify line-level recovery.
        let handle = try FileHandle(forWritingTo: logURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{corrupt-json\n".utf8))

        let events = log.readAll()
        #expect(events.count == 1)
        #expect(events.first == end1)

        log.reset()
        #expect(log.readAll().isEmpty)
    }

    // MARK: - StatusReport JSON Round-Trip

    @Test("StatusReport encodes and decodes with schemaVersion 1")
    func statusReportRoundTrip() throws {
        let report = StatusReport(
            version: "1",
            power: .init(sleepDisabled: false, clamshellClosed: false, clamshellCausesSleep: true),
            battery: .init(source: "AC Power", percent: "100%", state: "charged"),
            displays: .init(count: 1),
            keyboardBacklight: .init(apiAvailable: true, brightness: 0.5),
            features: [
                .init(feature: .caffeinate, active: false, agentRunning: false, session: nil, lid: nil, stats: .zero)
            ],
            helper: .init(approved: true, installedVersion: "1", installedIPCContractVersion: 1, expectedIPCContractVersion: 1)
        )

        #expect(report.schemaVersion == 1)
        #expect(report.helper.contractMatches)
        #expect(!report.battery.isBatteryPower)

        let data = try StatusReport.encoder.encode(report)
        let decoded = try StatusReport.decoder.decode(StatusReport.self, from: data)
        #expect(decoded.schemaVersion == 1)
        #expect(decoded.features.count == 1)
        #expect(decoded.helper.contractMatches)
    }
}
