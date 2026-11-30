import Foundation
import IOKit.pwr_mgt
import Synchronization
import VigilCore

/// Runs in the LaunchAgent process. Holds the per-feature IOKit assertions,
/// schedules expiry, watches for the sentinel disappearing, enforces the
/// optional battery floor, and (for lid-awake) polls lid state to drive visual
/// dim/restore. Never returns.
enum HoldEngine {
    /// Termination guard. Once any termination path (`handleExpiry`,
    /// `handleBatteryTrip`, `handleSignaledExit`) starts, subsequent
    /// invocations no-op.
    private static let isTerminating = Mutex<Bool>(false)

    private static func beginTermination() -> Bool {
        isTerminating.withLock { flag in
            if flag { return false }
            flag = true
            return true
        }
    }

    static func run(feature: Feature) -> Never {
        var assertionIDs: [IOPMAssertionID] = []
        for (type, name) in AssertionSet.definitions(for: feature) {
            var id = IOPMAssertionID(0)
            let r = IOPMAssertionCreateWithName(
                type, IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &id
            )
            if r == kIOReturnSuccess {
                assertionIDs.append(id)
            } else {
                fputs("Failed to create assertion \(name): \(r)\n", stderr)
            }
        }

        let capturedAssertions = assertionIDs
        let session = FeatureStateStore.shared.read(feature)
        let expiresAt = session?.expiresAt

        // Primary expiry timer: wall-clock-deadline DispatchSourceTimer
        // fires reliably across sleep/wake.
        var primaryTimer: DispatchSourceTimer?
        if let expiresAt {
            let interval = expiresAt.timeIntervalSinceNow
            if interval <= 0 {
                handleExpiry(feature: feature, assertionIDs: capturedAssertions)
            }
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(wallDeadline: .now() + max(0, interval))
            t.setEventHandler {
                handleExpiry(feature: feature, assertionIDs: capturedAssertions)
            }
            t.resume()
            primaryTimer = t
        }

        // Belt-and-suspenders: second wall-deadline timer every 60s checks
        // `expiresAt <= now` independently across sleep/wake cycles.
        var beltTimer: DispatchSourceTimer?
        if expiresAt != nil {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(wallDeadline: .now() + 60, repeating: .seconds(60))
            t.setEventHandler {
                if let s = FeatureStateStore.shared.read(feature), s.isExpired() {
                    handleExpiry(feature: feature, assertionIDs: capturedAssertions)
                }
            }
            t.resume()
            beltTimer = t
        }

        // Sentinel watchdog: self-exit promptly when the sentinel disappears.
        let sentinelWatchdog = DispatchSource.makeTimerSource(queue: .main)
        sentinelWatchdog.schedule(wallDeadline: .now() + 1, repeating: .seconds(1))
        sentinelWatchdog.setEventHandler {
            if !FeatureStateStore.shared.sentinelExists(for: feature) {
                releaseAssertions(capturedAssertions)
                Foundation.exit(0)
            }
        }
        sentinelWatchdog.resume()

        // Lid-awake-only: 1 Hz lid-state polling for visual dim/restore.
        var lidPollTimer: DispatchSourceTimer?
        if feature == .lidAwake {
            let visualOptions = VisualOptions.loadForAssertionAgent()
            let lastLidState = Mutex<Bool?>(PowerDomainState.load().clamshellClosed)
            if lastLidState.withLock({ $0 }) == true {
                markLidClosed()
                try? dimVisualsForClosedLid(options: visualOptions)
            }

            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(wallDeadline: .now() + 1, repeating: .seconds(1))
            t.setEventHandler {
                let lidClosed = PowerDomainState.load().clamshellClosed
                let changed = lastLidState.withLock { previous -> Bool in
                    guard lidClosed != previous else { return false }
                    previous = lidClosed
                    return true
                }
                guard changed else { return }

                if lidClosed == true {
                    markLidClosed()
                    try? dimVisualsForClosedLid(options: visualOptions)
                } else if lidClosed == false {
                    markLidOpened()
                    try? LidAwakeController.restoreVisualState(removeSnapshot: false)
                }
            }
            t.resume()
            lidPollTimer = t
        }

        // Battery-floor watchdog: samples on a utility queue every 60s (plus an
        // immediate startup sample for `--rearm` / immediate-unplug cases).
        var batteryWatchdog: DispatchSourceTimer?
        if let floor = session?.batteryFloorPercent {
            let batteryQueue = DispatchQueue(label: "com.vigil.app.battery-watchdog", qos: .utility)

            let check: @Sendable () -> Void = {
                let battery = BatteryState.load()
                guard battery.isBatteryPower,
                      let percent = battery.internalBatteryPercentInt,
                      percent <= floor else { return }
                DispatchQueue.main.async {
                    handleBatteryTrip(
                        feature: feature,
                        assertionIDs: capturedAssertions,
                        floor: floor,
                        observedPercent: percent
                    )
                }
            }

            batteryQueue.async(execute: check)

            let t = DispatchSource.makeTimerSource(queue: batteryQueue)
            t.schedule(wallDeadline: .now() + 60, repeating: .seconds(60))
            t.setEventHandler(handler: check)
            t.resume()
            batteryWatchdog = t
        }

        // Signal handlers: SIGTERM and SIGINT via DispatchSource so Swift
        // teardown code runs safely outside raw signal context.
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigterm.setEventHandler { handleSignaledExit(feature: feature, assertionIDs: capturedAssertions) }
        sigterm.resume()
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler { handleSignaledExit(feature: feature, assertionIDs: capturedAssertions) }
        sigint.resume()

        // Keep dispatch sources alive across the run loop.
        withExtendedLifetime((primaryTimer, beltTimer, sentinelWatchdog, lidPollTimer, batteryWatchdog, sigterm, sigint)) {
            RunLoop.main.run()
        }
        fatalError("RunLoop returned unexpectedly")
    }

    // MARK: - Exit paths

    private static func handleExpiry(feature: Feature, assertionIDs: [IOPMAssertionID]) {
        terminate(feature: feature, reason: .timerExpired, assertionIDs: assertionIDs)
    }

    private static func handleBatteryTrip(
        feature: Feature,
        assertionIDs: [IOPMAssertionID],
        floor: Int,
        observedPercent: Int
    ) {
        fputs("\(feature.displayName): battery floor tripped at \(observedPercent)% (floor \(floor)%); winding down.\n", stderr)
        terminate(feature: feature, reason: .batteryThreshold, assertionIDs: assertionIDs)
    }

    private static func terminate(
        feature: Feature,
        reason: StatsEvent.EndReason,
        assertionIDs: [IOPMAssertionID]
    ) {
        switch feature {
        case .lidAwake:
            terminateLidAwake(reason: reason, assertionIDs: assertionIDs)
        case .caffeinate:
            terminateCaffeinate(reason: reason, assertionIDs: assertionIDs)
        }
    }

    /// Single-phase Caffeinate teardown (unprivileged).
    private static func terminateCaffeinate(reason: StatsEvent.EndReason, assertionIDs: [IOPMAssertionID]) {
        guard beginTermination() else { return }
        FeatureSessionHelpers.emitSessionEnded(for: .caffeinate, reason: reason)
        releaseAssertions(assertionIDs)
        FeatureStateStore.shared.removeSentinel(for: .caffeinate)
        FeatureStateStore.shared.clear(.caffeinate)
        Foundation.exit(0)
    }

    /// Two-phase Lid-Awake teardown:
    ///   - Phase A (always-safe): emit event, release IOKit assertions, restore visuals.
    ///   - Phase B (privileged): restore saved `pmset` profile with bounded 2-attempt retry.
    private static func terminateLidAwake(reason: StatsEvent.EndReason, assertionIDs: [IOPMAssertionID]) {
        guard beginTermination() else { return }

        FeatureSessionHelpers.emitSessionEnded(for: .lidAwake, reason: reason)
        releaseAssertions(assertionIDs)
        try? LidAwakeController.restoreVisualState(removeSnapshot: true)
        LidTelemetry.remove()

        attemptPmsetRestore(reason: reason, attempt: 1, maxAttempts: 2)
    }

    private static func attemptPmsetRestore(reason: StatsEvent.EndReason, attempt: Int, maxAttempts: Int) {
        do {
            try LidAwakeController.restorePmsetSnapshot()
            FeatureStateStore.shared.removeSentinel(for: .lidAwake)
            FeatureStateStore.shared.clear(.lidAwake)
            Foundation.exit(0)
        } catch {
            fputs("""
            Lid-awake teardown (reason=\(reason.rawValue)): pmset restore attempt \(attempt)/\(maxAttempts) failed: \(error)
            Sentinel + session record left in place so `vigil status` reflects the degraded state.

            """, stderr)

            if attempt >= maxAttempts {
                fputs("""
                Lid-awake teardown: retry cap reached; exiting with sleep still disabled.
                Run `vigil doctor` for details, then `vigil lid-awake off` to restore power settings interactively.

                """, stderr)
                // Sentinel removal MUST precede exit(1) so launchd's
                // KeepAlive.PathState does not re-spawn us in a loop.
                FeatureStateStore.shared.removeSentinel(for: .lidAwake)
                FeatureStateStore.shared.clear(.lidAwake)
                Foundation.exit(1)
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                attemptPmsetRestore(reason: reason, attempt: attempt + 1, maxAttempts: maxAttempts)
            }
        }
    }

    private static func handleSignaledExit(feature: Feature, assertionIDs: [IOPMAssertionID]) {
        if isTerminating.withLock({ $0 }) {
            releaseAssertions(assertionIDs)
            Foundation.exit(0)
        }

        if FeatureStateStore.shared.read(feature) != nil {
            FeatureSessionHelpers.emitSessionEnded(for: feature, reason: .interrupted)
        }
        try? LidAwakeController.restoreVisualState(removeSnapshot: false)
        releaseAssertions(assertionIDs)
        Foundation.exit(0)
    }

    private static func releaseAssertions(_ ids: [IOPMAssertionID]) {
        for id in ids where id != 0 {
            IOPMAssertionRelease(id)
        }
    }

    // MARK: - Lid telemetry (lid-awake only)

    private static func markLidClosed() {
        var t = LidTelemetry.load() ?? LidTelemetry(
            enabledAt: Date(),
            lidClosedAt: nil,
            accumulatedLidClosedSeconds: 0,
            lastClosedSeconds: nil
        )
        if t.lidClosedAt == nil {
            t.lidClosedAt = Date()
            try? t.write()
        }
    }

    private static func markLidOpened() {
        guard var t = LidTelemetry.load(), let closedAt = t.lidClosedAt else { return }
        let closedDuration = Date().timeIntervalSince(closedAt)
        t.accumulatedLidClosedSeconds += closedDuration
        t.lastClosedSeconds = closedDuration
        t.lidClosedAt = nil
        try? t.write()
    }

    private static func dimVisualsForClosedLid(options: VisualOptions) throws {
        try LidAwakeController.saveVisualStateIfNeeded()
        if options.dimDisplay {
            DisplayBrightness.setAllOnlineDisplays(to: 0.0)
        }
        if options.dimKeyboard {
            KeyboardBacklight.set(0.0)
        }
    }
}
