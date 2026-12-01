# AGENTS.md

This file is the repository-wide operating guide for coding agents working on Vigil. Direct user instructions always take precedence.

## Product and engineering intent

Vigil is a native macOS 26 menu-bar-only app (`LSUIElement = true`) and bundled CLI (`vigil`) that keeps a Mac awake on demand across two independent modes: **Caffeinate** (idle sleep prevention) and **Lid-Awake** (full closed-lid awake via reversible `pmset` profile + IOKit assertions). It is built with Swift 6, SwiftUI, Observation, AppKit, IOKit, and ServiceManagement. The app deliberately supports macOS 26 only; do not add availability branches or compatibility UI for older macOS versions.

Treat these as non-negotiable product invariants:

- **Menu-bar-first:** Vigil lives strictly in the menu bar (`MenuBarExtra` popover + status icon) plus the Setup/onboarding `Window`. Do not turn it into a Dock app; flip activation policy to `.regular` only while Setup is visible and return to `.accessory` on close.
- **Local-first and privacy-preserving:** Zero telemetry or analytics. The only network activity is Sparkle's EdDSA-verified update check against the GitHub release feed.
- **Two independent LaunchAgent-backed modes:** `com.vigil.app.caffeinate` (unprivileged IOKit idle-sleep assertions; manual Sleep and lid close still sleep) and `com.vigil.app.lid-awake` (IOKit system-sleep assertions + reversible `pmset` profile + optional closed-lid visual dimming). Active sessions must survive menu-app quit and Sparkle updates (via bootout + `--rearm`).
- **Sentinel vs. session separation:** `Paths.sentinelFile(for:)` is watched by launchd's `KeepAlive.PathState` and is only touched on enable / removed on disable. Never rewrite the sentinel atomically or share its inode with mutable JSON (`state-<feature>.json`, `lid-telemetry.json`).
- **Battery safety:** Lid-Awake refuses battery power without `--force-battery` (CLI) or explicit two-click confirmation (menu bar). Low-battery floor (`1...99%`, default ON at 20% for Lid-Awake, OFF for Caffeinate) is a one-way auto-disable on battery — plugging AC back in must never silently re-arm a tripped session.
- **Privileged IPC security contract:** `VigilIdentifiers.IPCContractVersion` (`1`), `VigilIdentifiers.sudoersVerbs`, `PMSetAllowlist.isAllowed`, and `ShellQuoting.helperInstallScript` are the single source of truth. Never bump `IPCContractVersion` unless the sudoers verbs, `PMSetAllowlist`, or `privileged-pmset-batch` wire format change. Always validate sudoers files with `visudo -cf` and refuse to install helpers or LaunchAgents from a translocated bundle (`VigilIdentifiers.isTranslocated`).
- **Persistence and forward/backward compatibility:** Preserve on-disk JSON schemas (`FeatureSession`, `StatusReport` `schemaVersion = 1`, `StateFile`, `VisualStateFile`, `LidTelemetry`, `stats-events.jsonl`). `StatsLog` appends single-line JSONL with `sessionEnded` deduplication by `sessionID`; `StatsEvent.EndReason` decodes unrecognized future values as `.unknown`. Keep `UserDefaults` preference keys stable.

## Native Mac quality bar

- Prefer current Apple frameworks: SwiftUI + `@Observable` (`Observation`), AppKit only where Mac-specific behavior is needed (`NSImage` menu-bar tinting, `NSApp` activation policy, `NSWorkspace`, `NSPasteboard`), `SMAppService`, `UNUserNotificationCenter`, and `Synchronization.Mutex`.
- Keep the popover compact, calm, and native: standard macOS typography, materials, SF Symbols, checkboxes/switches, and borderless inline-picker menus.
- Do not duplicate the same warning or action in one context; establish one authoritative status/action banner per card.
- Keyboard use and accessibility are part of the control contract: every icon-only button and unlabeled switch must have a stable `.accessibilityLabel`, disclosures expose expanded/collapsed state and respect `accessibilityReduceMotion`, and core actions have standard shortcuts (`⌘,` Setup, `⌘R` Refresh, `⌘Q` Quit).

## Performance and resource discipline

- Keep `vigil` subprocess and `NSAppleScript` execution off Swift's cooperative thread pool (do not block `Task.detached` on `Process.waitUntilExit()`).
- Isolate 1 Hz `TimelineView` countdowns and stats ticks to leaf views inside the popover so the menu-bar app idles cleanly when closed.
- Use event-driven observation (`NSApplication.didBecomeActiveNotification`, `NSKeyValueObservation`) alongside bounded periodic refresh; cancel structured tasks in `isolated deinit`.
- Keep Swift 6 strict concurrency clean with zero warnings and zero unnecessary `@unchecked Sendable`.

## Repository map

- `Sources/VigilIdentifiers`: bundle IDs, LaunchAgent labels, privileged helper/sudoers paths, `IPCContractVersion`, `sudoersVerbs`, and `VigilVersion`.
- `Sources/VigilCore`: shared domain models (`Feature`, `Duration`, `FeatureSession`, `StatusReport`, `SessionMetrics`), persistence (`Paths`, `FeatureStateStore`, `JSONCoding`), event-sourced stats (`StatsEvent`, `StatsLog`, `StatsAggregate`), `PMSetAllowlist`, and `ShellQuoting`.
- `Sources/KeyboardBacklightBridge`: small Objective-C bridge for CoreBrightness keyboard backlight dimming/restoration.
- `Sources/vigil`: CLI entry point, `FeatureControllers`, `HoldEngine`, `LaunchAgent`, `Power`, `Privilege`, `Shell`, `State`, `Status`.
- `Sources/VigilMenuBar`: menu-bar app (`VigilMenuBarApp`, `Coordinator`, `Helper`, `Sparkle`, `MenuBarLabel`, `FeatureCardView`, `MenuContentView`, `Onboarding/*`).
- `Tests/VigilTests`: Swift Testing coverage for IPC invariants, pmset allowlist, session persistence, stats folding/idempotency, metrics, and quoting.

## Verification

Run the unified verification target (XcodeGen + Debug unit tests + `git diff --check` + `plutil -lint App/Info.plist` + unsigned universal Release build) and SwiftPM tests before finishing:

```sh
make verify
swift test
```

For local Debug builds and launching the menu-bar app:

```sh
make build
make run
```

## Release safety

Releases are cut via tag-driven GitHub Actions (`dbuskariol/macos-release-kit`). Do not tag, push, publish GitHub releases, notarize, staple, or touch Developer ID / Sparkle signing credentials unless the user explicitly asks.
