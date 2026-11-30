import Foundation
import IOKit.pwr_mgt
import VigilCore

/// Per-feature definition of which IOKit power assertions to hold.
enum AssertionSet {
    static func definitions(for feature: Feature) -> [(CFString, String)] {
        switch feature {
        case .lidAwake:
            // Stronger set: includes PreventSystemSleep, which keeps the
            // machine alive even when the lid closes. Paired with the
            // privileged `pmset disablesleep 1` profile.
            return [
                (kIOPMAssertionTypePreventSystemSleep as CFString,
                 "Vigil Lid-Awake: prevent system sleep"),
                (kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                 "Vigil Lid-Awake: prevent idle system sleep"),
                (kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                 "Vigil Lid-Awake: prevent idle display sleep"),
            ]

        case .caffeinate:
            // Idle-sleep prevention only. Manual Apple-menu Sleep and lid
            // close still send the machine to sleep — by design.
            return [
                (kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                 "Vigil Caffeinate: prevent idle system sleep"),
                (kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                 "Vigil Caffeinate: prevent idle display sleep"),
            ]
        }
    }
}

// MARK: - Shared session helpers

enum FeatureSessionHelpers {
    /// Shared battery-floor preflight for both Lid-Awake and Caffeinate.
    static func validateBatteryFloor(
        _ floor: Int?,
        feature: Feature,
        battery: BatteryState,
        requiresApprovedHelper: Bool,
        isRearm: Bool
    ) throws {
        guard let floor else { return }

        guard (1...99).contains(floor) else {
            throw RuntimeError.refused("--battery-floor must be between 1 and 99 (got \(floor)).")
        }

        if requiresApprovedHelper {
            guard Privilege.approvedHelperIsUsable() else {
                throw RuntimeError.refused("""
                --battery-floor requires Approve All so the agent can restore
                power settings non-interactively when the battery floor trips.
                Run `vigil approve-all` first.
                """)
            }
        }

        // Pre-arm refusal: enabling on battery at-or-below the floor would
        // race to immediate trip. Skip on `--rearm` so a Sparkle relaunch
        // hands the trip off to the agent's startup sample (which emits a
        // proper `.batteryThreshold` event instead of orphaning the session).
        if !isRearm,
           battery.isBatteryPower,
           let percent = battery.internalBatteryPercentInt,
           percent <= floor {
            throw RuntimeError.refused("""
            Battery is at \(percent)%, at or below the configured floor of \(floor)%.
            Plug in AC power before enabling \(feature.displayName), or lower --battery-floor.
            """)
        }
    }

    /// Build and append a `.sessionEnded` event from the persisted session
    /// (and lid telemetry for `.lidAwake`), routed through `SessionMetrics.compute`.
    /// Best-effort: no-ops if the session file is already gone.
    static func emitSessionEnded(
        for feature: Feature,
        reason: StatsEvent.EndReason,
        at endedAt: Date = Date()
    ) {
        guard let session = FeatureStateStore.shared.read(feature) else { return }
        let tracksLid = feature == .lidAwake
        let telemetry = tracksLid ? LidTelemetry.load() : nil
        let metrics = SessionMetrics.compute(
            session: session,
            accumulatedLidClosedSeconds: telemetry?.accumulatedLidClosedSeconds ?? 0,
            lidClosedSince: telemetry?.lidClosedAt,
            lastLidCloseSeconds: telemetry?.lastClosedSeconds,
            at: endedAt,
            tracksLid: tracksLid
        )
        StatsLog.shared.append(.sessionEnded(.init(
            sessionID: session.id,
            feature: feature,
            startedAt: session.enabledAt,
            endedAt: endedAt,
            endReason: reason,
            elapsedSeconds: metrics.elapsedSeconds,
            lidClosedSeconds: metrics.lidClosedSeconds,
            lastLidCloseSeconds: metrics.lastLidCloseSeconds
        )))
    }

    static func printEnableSummary(for session: FeatureSession) {
        let name = session.feature.displayName
        print("\(name) agent is \(LaunchAgent.isRunning(for: session.feature) ? "running" : "not running").")
        if let remaining = session.remainingSeconds() {
            print("Auto-disables in \(remaining) seconds.")
        }
        if let floor = session.batteryFloorPercent {
            print("Auto-disables when battery drops to \(floor)% on battery power.")
        }
        print("Disable with: vigil \(session.feature.rawValue) off")
    }
}

// MARK: - Lid-Awake controller

/// Enable / disable / toggle for the lid-closed-awake feature. Layered on:
///   1. A reversible privileged `pmset` profile (snapshotted on first enable,
///      restored on disable / auto-expiry / battery trip).
///   2. A persistent user LaunchAgent (`com.vigil.app.lid-awake`) that runs
///      `vigil hold lid-awake` and holds three IOKit assertions while the
///      session sentinel exists.
enum LidAwakeController {

    static func enable(
        duration: Duration,
        forceBattery: Bool,
        batteryFloorPercent: Int? = nil,
        isRearm: Bool = false
    ) throws {
        let battery = BatteryState.load()
        if battery.isBatteryPower && !forceBattery {
            throw RuntimeError.refused("""
            Refusing to enable lid-awake while on battery power.
            Power source: \(battery.source)
            Re-run with --force-battery if you really want that.
            """)
        }

        try FeatureSessionHelpers.validateBatteryFloor(
            batteryFloorPercent,
            feature: .lidAwake,
            battery: battery,
            requiresApprovedHelper: true,
            isRearm: isRearm
        )

        try savePmsetSnapshotIfNeeded()
        try saveVisualStateIfNeeded()

        print("Enabling closed-lid full-awake profile.")
        try Privilege.runPMSetBatch([
            ["-a", "disablesleep", "1", "sleep", "0", "disksleep", "0", "ttyskeepawake", "1", "tcpkeepalive", "1"]
        ])

        try saveVisualOptions(VisualOptions.fromCommandLine())

        // Persist the session BEFORE touching the sentinel so the hold agent
        // can read its expiry on the first run-loop turn.
        let session = FeatureSession(
            feature: .lidAwake,
            enabledAt: Date(),
            duration: duration,
            batteryFloorPercent: batteryFloorPercent
        )
        try FeatureStateStore.shared.write(session)
        try saveInitialLidTelemetry()
        try LaunchAgent.install(for: .lidAwake)
        try FeatureStateStore.shared.touchSentinel(for: .lidAwake)
        LaunchAgent.waitForStartup(of: .lidAwake)

        // Emit the start event AFTER everything is in place so a failure above
        // never leaves a phantom start in the log.
        StatsLog.shared.append(.sessionStarted(.init(
            sessionID: session.id,
            feature: .lidAwake,
            timestamp: session.enabledAt,
            duration: duration
        )))

        print("SleepDisabled is now \(PowerDomainState.load().sleepDisabled.map(Utility.formatBool) ?? "unknown").")
        FeatureSessionHelpers.printEnableSummary(for: session)
    }

    static func disable() throws {
        print("Disabling closed-lid full-awake profile.")

        // Emit sessionEnded BEFORE removing session / telemetry so durations
        // can be computed. Idempotent on sessionID.
        FeatureSessionHelpers.emitSessionEnded(for: .lidAwake, reason: .userDisabled)

        try restoreVisualState(removeSnapshot: true)
        FeatureStateStore.shared.removeSentinel(for: .lidAwake)
        FeatureStateStore.shared.clear(.lidAwake)
        LidTelemetry.remove()
        LaunchAgent.kill(for: .lidAwake)
        try restorePmsetSnapshot()
        print("SleepDisabled is now \(PowerDomainState.load().sleepDisabled.map(Utility.formatBool) ?? "unknown").")
        print("Lid-awake agent is \(LaunchAgent.isRunning(for: .lidAwake) ? "running" : "stopped").")
    }

    static func toggle(duration: Duration, forceBattery: Bool, batteryFloorPercent: Int? = nil) throws {
        if PowerDomainState.load().sleepDisabled ?? false {
            try disable()
        } else {
            try enable(duration: duration, forceBattery: forceBattery, batteryFloorPercent: batteryFloorPercent)
        }
    }

    // MARK: - Snapshot / restore

    static func savePmsetSnapshotIfNeeded() throws {
        guard !FileManager.default.fileExists(atPath: Paths.pmsetSnapshotFile.path) else { return }

        try Paths.ensureAppSupportDirectoryExists()
        let state = StateFile(
            createdAt: Date(),
            sleepDisabled: PowerDomainState.load().sleepDisabled,
            settings: PMSetSnapshot.capture()
        )
        try JSONCoding.iso8601Encoder().encode(state).write(to: Paths.pmsetSnapshotFile, options: .atomic)
    }

    static func saveVisualStateIfNeeded() throws {
        guard !FileManager.default.fileExists(atPath: Paths.visualStateFile.path) else { return }

        try Paths.ensureAppSupportDirectoryExists()
        let state = VisualStateFile(
            createdAt: Date(),
            displayBrightness: DisplayBrightness.capture(),
            keyboardBrightness: KeyboardBacklight.capture()
        )
        try JSONCoding.iso8601Encoder().encode(state).write(to: Paths.visualStateFile, options: .atomic)
    }

    static func saveVisualOptions(_ options: VisualOptions) throws {
        try Paths.ensureAppSupportDirectoryExists()
        try JSONCoding.iso8601Encoder().encode(options).write(to: Paths.visualOptionsFile, options: .atomic)
    }

    static func saveInitialLidTelemetry() throws {
        let telemetry = LidTelemetry(
            enabledAt: Date(),
            lidClosedAt: nil,
            accumulatedLidClosedSeconds: 0,
            lastClosedSeconds: nil
        )
        try telemetry.write()
    }

    static func restorePmsetSnapshot() throws {
        guard FileManager.default.fileExists(atPath: Paths.pmsetSnapshotFile.path) else {
            try Privilege.runPMSetBatch(
                [["-a", "disablesleep", "0"]] + restorePowerSettingCommands(PMSetSnapshot.fallbackSettings)
            )
            return
        }

        let state = try JSONCoding.iso8601Decoder().decode(
            StateFile.self,
            from: Data(contentsOf: Paths.pmsetSnapshotFile)
        )

        try Privilege.runPMSetBatch(
            [["-a", "disablesleep", (state.sleepDisabled == true ? "1" : "0")]]
                + restorePowerSettingCommands(state.settings)
        )

        try? FileManager.default.removeItem(at: Paths.pmsetSnapshotFile)
    }

    static func restorePowerSettingCommands(_ settingsBySource: [String: [String: Int]]) -> [[String]] {
        var commands: [[String]] = []
        for source in ["AC Power", "Battery Power"] {
            guard let settings = settingsBySource[source], !settings.isEmpty else { continue }
            let flag = source == "AC Power" ? "-c" : "-b"
            var arguments = [flag]
            for key in PMSetSnapshot.argumentsChangedByEnable {
                if let value = settings[key] {
                    arguments += [key, "\(value)"]
                }
            }
            if arguments.count > 1 {
                commands.append(arguments)
            }
        }
        return commands
    }

    static func restoreVisualState(removeSnapshot: Bool) throws {
        guard FileManager.default.fileExists(atPath: Paths.visualStateFile.path) else { return }
        let state = try JSONCoding.iso8601Decoder().decode(
            VisualStateFile.self,
            from: Data(contentsOf: Paths.visualStateFile)
        )
        DisplayBrightness.restore(state.displayBrightness)
        if let keyboardBrightness = state.keyboardBrightness {
            KeyboardBacklight.set(keyboardBrightness)
        }
        if removeSnapshot {
            try? FileManager.default.removeItem(at: Paths.visualStateFile)
        }
    }
}

// MARK: - Caffeinate controller

/// Enable / disable / toggle for the caffeinate feature.
///
/// No privileged ops, no `pmset` mutation, no visual dim/restore. The
/// LaunchAgent holds two IOKit assertions while the sentinel file exists,
/// and the in-agent expiry timer releases them at the deadline.
enum CaffeinateController {

    static func enable(
        duration: Duration,
        forceBattery: Bool,
        batteryFloorPercent: Int? = nil,
        isRearm: Bool = false
    ) throws {
        let battery = BatteryState.load()
        if battery.isBatteryPower && !forceBattery {
            print("Note: starting caffeinate on battery power.")
        }

        try FeatureSessionHelpers.validateBatteryFloor(
            batteryFloorPercent,
            feature: .caffeinate,
            battery: battery,
            requiresApprovedHelper: false,
            isRearm: isRearm
        )

        let session = FeatureSession(
            feature: .caffeinate,
            enabledAt: Date(),
            duration: duration,
            batteryFloorPercent: batteryFloorPercent
        )
        try FeatureStateStore.shared.write(session)
        try LaunchAgent.install(for: .caffeinate)
        try FeatureStateStore.shared.touchSentinel(for: .caffeinate)
        LaunchAgent.waitForStartup(of: .caffeinate)

        StatsLog.shared.append(.sessionStarted(.init(
            sessionID: session.id,
            feature: .caffeinate,
            timestamp: session.enabledAt,
            duration: duration
        )))

        FeatureSessionHelpers.printEnableSummary(for: session)
    }

    static func disable() throws {
        print("Disabling caffeinate.")
        FeatureSessionHelpers.emitSessionEnded(for: .caffeinate, reason: .userDisabled)
        FeatureStateStore.shared.removeSentinel(for: .caffeinate)
        FeatureStateStore.shared.clear(.caffeinate)
        LaunchAgent.kill(for: .caffeinate)
        print("Caffeinate agent is \(LaunchAgent.isRunning(for: .caffeinate) ? "running" : "stopped").")
    }

    static func toggle(duration: Duration, forceBattery: Bool, batteryFloorPercent: Int? = nil) throws {
        if LaunchAgent.isRunning(for: .caffeinate) {
            try disable()
        } else {
            try enable(duration: duration, forceBattery: forceBattery, batteryFloorPercent: batteryFloorPercent)
        }
    }
}
