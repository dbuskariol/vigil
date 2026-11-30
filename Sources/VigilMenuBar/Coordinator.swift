import AppKit
import Foundation
import Observation
import UserNotifications
import VigilCore
import VigilIdentifiers

/// Per-feature observable model. Persists the picker's remembered duration
/// and low-battery floor settings in `UserDefaults`, and exposes the latest
/// `FeatureSnapshot` decoded from `vigil status --json`.
@MainActor
@Observable
final class FeatureViewModel {
    let feature: Feature
    var snapshot: StatusReport.FeatureSnapshot?

    @ObservationIgnored private let durationKey: String
    @ObservationIgnored private let batteryFloorEnabledKey: String
    @ObservationIgnored private let batteryFloorPercentKey: String

    var duration: Duration {
        didSet { UserDefaults.standard.set(duration.rawValue, forKey: durationKey) }
    }

    /// Default-enabled at 20% for Lid-Awake (unattended safety net);
    /// default-disabled for Caffeinate (user-present opt-in).
    var batteryFloorEnabled: Bool {
        didSet { UserDefaults.standard.set(batteryFloorEnabled, forKey: batteryFloorEnabledKey) }
    }

    var batteryFloorPercent: Int {
        didSet { UserDefaults.standard.set(batteryFloorPercent, forKey: batteryFloorPercentKey) }
    }

    init(feature: Feature) {
        self.feature = feature
        let defaults = UserDefaults.standard
        let dKey = "duration-\(feature.rawValue)"
        let bfEnabledKey = "batteryFloor.\(feature.rawValue).enabled"
        let bfPercentKey = "batteryFloor.\(feature.rawValue).percent"
        self.durationKey = dKey
        self.batteryFloorEnabledKey = bfEnabledKey
        self.batteryFloorPercentKey = bfPercentKey

        self.duration = defaults.string(forKey: dKey).flatMap(Duration.init(rawValue:)) ?? .indefinite
        if defaults.object(forKey: bfEnabledKey) != nil {
            self.batteryFloorEnabled = defaults.bool(forKey: bfEnabledKey)
        } else {
            self.batteryFloorEnabled = (feature == .lidAwake)
        }
        let savedPercent = defaults.integer(forKey: bfPercentKey)
        self.batteryFloorPercent = (1...99).contains(savedPercent) ? savedPercent : 20
    }

    var effectiveBatteryFloor: Int? {
        batteryFloorEnabled ? batteryFloorPercent : nil
    }

    var isActive: Bool { snapshot?.active ?? false }
    var agentRunning: Bool { snapshot?.agentRunning ?? false }
    var session: FeatureSession? { snapshot?.session }

    var subtitle: String {
        switch feature {
        case .caffeinate:
            "Prevents display + system idle sleep. Manual Sleep and lid close still send the Mac to sleep."
        case .lidAwake:
            "Keeps the Mac fully awake with the lid closed. Manual Sleep is also blocked."
        }
    }
}

/// Top-level `@MainActor` observable owned by the menu app. Decodes
/// `StatusReport` from `vigil status --json`, drives periodic background
/// refresh, exposes per-feature view-models, and dispatches CLI actions.
@MainActor
@Observable
final class AppCoordinator {
    var statusReport: StatusReport?
    var isBusy = false
    var lastMessage = "Ready"
    var helperApproved = false
    var helperContractMismatch = false
    var pendingBatteryConfirmation: Feature?

    private(set) var isTranslocated = AppLocation.isTranslocated

    private enum Keys {
        static let notifyCaffeinate = "notifyOnExpiry.caffeinate"
        static let notifyLidAwake = "notifyOnExpiry.lidAwake"
        static let dimDisplayOnClose = "dimDisplayOnClose"
        static let dimKeyboardOnClose = "dimKeyboardOnClose"
    }

    /// Opt-in per-feature expiry notifications. Never requests authorization
    /// unless explicitly enabled by the user.
    var notifyOnExpiryCaffeinate: Bool {
        didSet { UserDefaults.standard.set(notifyOnExpiryCaffeinate, forKey: Keys.notifyCaffeinate) }
    }
    var notifyOnExpiryLidAwake: Bool {
        didSet { UserDefaults.standard.set(notifyOnExpiryLidAwake, forKey: Keys.notifyLidAwake) }
    }

    /// Lid-Awake visual dimming preferences (default ON). Passed to the CLI
    /// as `--no-dim-display` / `--no-dim-keyboard` when disabled.
    var dimDisplayOnClose: Bool {
        didSet { UserDefaults.standard.set(dimDisplayOnClose, forKey: Keys.dimDisplayOnClose) }
    }
    var dimKeyboardOnClose: Bool {
        didSet { UserDefaults.standard.set(dimKeyboardOnClose, forKey: Keys.dimKeyboardOnClose) }
    }

    let caffeinate = FeatureViewModel(feature: .caffeinate)
    let lidAwake = FeatureViewModel(feature: .lidAwake)
    let permissions = PermissionState()
    let loginItem = LoginItemController()
    let onboarding = OnboardingModel()

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var activeObserverTask: Task<Void, Never>?
    @ObservationIgnored private var previousActive: [Feature: Bool] = [:]

    init() {
        let defaults = UserDefaults.standard
        self.notifyOnExpiryCaffeinate = defaults.bool(forKey: Keys.notifyCaffeinate)
        self.notifyOnExpiryLidAwake = defaults.bool(forKey: Keys.notifyLidAwake)
        self.dimDisplayOnClose = defaults.object(forKey: Keys.dimDisplayOnClose) == nil
            ? true : defaults.bool(forKey: Keys.dimDisplayOnClose)
        self.dimKeyboardOnClose = defaults.object(forKey: Keys.dimKeyboardOnClose) == nil
            ? true : defaults.bool(forKey: Keys.dimKeyboardOnClose)

        if isTranslocated {
            lastMessage = AppLocation.translocationMessage
        }

        // Single structured loop: initial refresh (with Sparkle re-arm), then
        // every 10s while the menu-bar app is alive.
        refreshTask = Task { [weak self] in
            guard let self else { return }
            await self.refresh(showMessage: true, reArmIfNeeded: true)
            await self.permissions.refresh(loginItemController: self.loginItem)

            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                await self.refresh(showMessage: false, reArmIfNeeded: false)
                await self.permissions.refresh(loginItemController: self.loginItem)
            }
        }

        // Event-driven refresh when the user returns from System Settings.
        activeObserverTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                guard let self else { return }
                self.loginItem.refresh()
                await self.permissions.refresh(loginItemController: self.loginItem)
            }
        }
    }

    isolated deinit {
        refreshTask?.cancel()
        activeObserverTask?.cancel()
    }

    // MARK: - Public actions

    var anyFeatureActive: Bool {
        caffeinate.isActive || lidAwake.isActive
    }

    var hasInternalBattery: Bool {
        statusReport?.battery.percent != nil
    }

    func notifyOnExpiry(for feature: Feature) -> Bool {
        switch feature {
        case .caffeinate: notifyOnExpiryCaffeinate
        case .lidAwake:   notifyOnExpiryLidAwake
        }
    }

    func setNotifyOnExpiry(_ enabled: Bool, for feature: Feature) {
        switch feature {
        case .caffeinate: notifyOnExpiryCaffeinate = enabled
        case .lidAwake:   notifyOnExpiryLidAwake = enabled
        }
        guard enabled else { return }
        Task {
            let granted = await ExpiryNotifier.requestAuthorizationIfNeeded()
            if !granted {
                switch feature {
                case .caffeinate: notifyOnExpiryCaffeinate = false
                case .lidAwake:   notifyOnExpiryLidAwake = false
                }
                lastMessage = "Notifications denied in System Settings"
            }
        }
    }

    func refresh() {
        Task { await refresh(showMessage: true, reArmIfNeeded: false) }
    }

    func toggle(_ feature: Feature) {
        if vm(for: feature).isActive {
            turnOff(feature)
        } else {
            turnOn(feature)
        }
    }

    func turnOn(_ feature: Feature) {
        guard !isBusy else { return }
        if isTranslocated {
            lastMessage = AppLocation.translocationMessage
            return
        }

        let viewModel = vm(for: feature)
        let onBattery = statusReport?.battery.isBatteryPower ?? false

        if feature == .lidAwake && onBattery && pendingBatteryConfirmation != feature {
            pendingBatteryConfirmation = feature
            if let floor = viewModel.effectiveBatteryFloor {
                lastMessage = "On battery — Lid-Awake will auto-disable below \(floor)%. Click Turn On again to confirm."
            } else {
                lastMessage = "On battery — no battery floor configured. Lid-Awake will run until you stop it. Click Turn On again to confirm."
            }
            return
        }

        if feature == .lidAwake
            && (viewModel.duration != .indefinite || viewModel.effectiveBatteryFloor != nil)
            && !helperApproved {
            if viewModel.effectiveBatteryFloor != nil && viewModel.duration == .indefinite {
                lastMessage = "Battery floor requires Approve All so the agent can restore power settings non-interactively."
            } else {
                lastMessage = "Time-limited lid-awake requires Approve All so the timer can restore power settings non-interactively."
            }
            return
        }

        pendingBatteryConfirmation = nil
        let extraFlags: [String]
        if feature == .lidAwake {
            var flags: [String] = []
            if !dimDisplayOnClose { flags.append("--no-dim-display") }
            if !dimKeyboardOnClose { flags.append("--no-dim-keyboard") }
            extraFlags = flags
        } else {
            extraFlags = []
        }

        runAction(feature: feature) { args in
            args
                + Self.enableArguments(duration: viewModel.duration, batteryFloor: viewModel.effectiveBatteryFloor)
                + extraFlags
        }
    }

    func turnOff(_ feature: Feature) {
        guard !isBusy else { return }
        pendingBatteryConfirmation = nil
        runAction(feature: feature) { args in args + ["off"] }
    }

    func turnOffAll() {
        guard !isBusy else { return }
        Task {
            isBusy = true
            lastMessage = "Turning off all features"
            _ = await Helper.run(["caffeinate", "off"])
            _ = await Helper.run(["lid-awake", "off", privilegeFlag])
            isBusy = false
            await refresh(showMessage: false, reArmIfNeeded: false)
        }
    }

    func openSetup(focusOn step: OnboardingStep = .welcome) {
        onboarding.requestOpen(mode: .setup, focusOn: step)
    }

    var firstMissingStep: OnboardingStep {
        if permissions.location == .missingRequired { return .moveToApplications }
        if permissions.helperContract == .missingRequired { return .approveAdmin }
        if permissions.appManagement == .missingRequired { return .allowAutoUpdates }
        if permissions.notifications == .missingRequired { return .notifications }
        if permissions.loginItem == .missingRequired { return .openAtLogin }
        return .welcome
    }

    func quit() {
        NSApp.terminate(nil)
    }

    func doctor() {
        guard !isBusy else { return }
        Task {
            isBusy = true
            let result = await Helper.run(["doctor"])
            lastMessage = result.status == 0 ? "Doctor output copied to clipboard" : "Doctor failed"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(result.output, forType: .string)
            isBusy = false
            await refresh(showMessage: false, reArmIfNeeded: false)
        }
    }

    func approveAllActions() {
        guard !isBusy else { return }
        Task {
            isBusy = true
            lastMessage = "Installing approved helper"
            let result = await ApprovedHelperInstaller.install(helperPath: Helper.executablePath)
            lastMessage = result.status == 0 ? "Actions approved" : result.output
            isBusy = false
            await refresh(showMessage: false, reArmIfNeeded: false)
        }
    }

    func revokeApproval() {
        guard !isBusy else { return }
        Task {
            isBusy = true
            lastMessage = "Revoking approved helper"
            let result = await ApprovedHelperInstaller.revoke()
            lastMessage = result.status == 0 ? "Approval revoked" : result.output
            isBusy = false
            await refresh(showMessage: false, reArmIfNeeded: false)
        }
    }

    // MARK: - Refresh + re-arm

    private func refresh(showMessage: Bool, reArmIfNeeded: Bool) async {
        let result = await Helper.run(["status", "--json"])

        var decoded: StatusReport?
        if result.status == 0,
           let data = result.output.data(using: .utf8),
           let report = try? StatusReport.decoder.decode(StatusReport.self, from: data) {
            decoded = report
            self.statusReport = report
            self.caffeinate.snapshot = report.features.first(where: { $0.feature == .caffeinate })
            self.lidAwake.snapshot = report.features.first(where: { $0.feature == .lidAwake })

            let approved = report.helper.approved
            let contractMatches = report.helper.contractMatches
            helperApproved = approved && contractMatches
            helperContractMismatch = approved && !contractMatches
            permissions.apply(report: report)

            if showMessage {
                if isTranslocated {
                    lastMessage = AppLocation.translocationMessage
                } else if helperContractMismatch {
                    lastMessage = "Privileged helper sudoers rule is out of date. Re-approve from Setup."
                } else {
                    lastMessage = "Updated"
                }
            }

            for feature in Feature.allCases {
                let nowActive = vm(for: feature).isActive
                if previousActive[feature] == true && !nowActive && notifyOnExpiry(for: feature) {
                    let snapshot = report.features.first(where: { $0.feature == feature })
                    await ExpiryNotifier.notify(
                        feature: feature,
                        lastEndReason: snapshot?.stats.lastEndReason,
                        sleepStillDisabled: report.power.sleepDisabled ?? false
                    )
                }
                previousActive[feature] = nowActive
            }
        } else if showMessage {
            lastMessage = result.output
        }

        if reArmIfNeeded, let report = decoded {
            await reArmAgentsIfNeeded(from: report)
        }
    }

    /// After a Sparkle update, re-bootstrap per-feature LaunchAgents whose
    /// persisted session is still within its window.
    private func reArmAgentsIfNeeded(from report: StatusReport) async {
        for snapshot in report.features {
            guard let session = snapshot.session, !session.isExpired(), !snapshot.agentRunning else {
                continue
            }

            let args = Self.enableArguments(
                duration: session.duration,
                batteryFloor: session.batteryFloorPercent
            )
            switch snapshot.feature {
            case .caffeinate:
                _ = await Helper.run(["caffeinate"] + args + ["--rearm"])
            case .lidAwake:
                _ = await Helper.run(["lid-awake"] + args + ["--rearm", privilegeFlag])
            }
        }
    }

    // MARK: - Helpers

    private var privilegeFlag: String {
        helperApproved ? Helper.approvedHelperFlag : Helper.adminPromptFlag
    }

    private func vm(for feature: Feature) -> FeatureViewModel {
        switch feature {
        case .caffeinate: caffeinate
        case .lidAwake:   lidAwake
        }
    }

    private func runAction(feature: Feature, build: @escaping ([String]) -> [String]) {
        Task {
            isBusy = true
            let baseArgs = [feature.rawValue]
            let withVerb = build(baseArgs)
            let finalArgs = feature == .lidAwake ? (withVerb + [privilegeFlag]) : withVerb

            lastMessage = (feature == .lidAwake && !helperApproved)
                ? "Waiting for administrator approval"
                : "Applying changes"

            let result = await Helper.run(finalArgs)
            lastMessage = result.status == 0 ? "Updated" : result.output
            isBusy = false
            await refresh(showMessage: false, reArmIfNeeded: false)
        }
    }

    private static func enableArguments(duration: Duration, batteryFloor: Int? = nil) -> [String] {
        var args = ["on", "--duration", duration.rawValue, "--force-battery"]
        if let batteryFloor {
            args.append(contentsOf: ["--battery-floor", "\(batteryFloor)"])
        }
        return args
    }
}

/// Per-feature opt-in expiry & battery-trip notifications.
enum ExpiryNotifier {
    static func notify(
        feature: Feature,
        lastEndReason: StatsEvent.EndReason? = nil,
        sleepStillDisabled: Bool = false
    ) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized else { return }

        let content = UNMutableNotificationContent()
        content.title = "Vigil"
        content.body = body(for: feature, reason: lastEndReason, sleepStillDisabled: sleepStillDisabled)
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "vigil.expiry.\(feature.rawValue)",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    static func body(
        for feature: Feature,
        reason: StatsEvent.EndReason?,
        sleepStillDisabled: Bool
    ) -> String {
        switch (feature, reason) {
        case (.lidAwake, .batteryThreshold) where sleepStillDisabled:
            "Lid-Awake ended — power settings could not be restored. Run `vigil doctor`."
        case (.lidAwake, .batteryThreshold):
            "Lid-Awake disabled — battery low."
        case (.caffeinate, .batteryThreshold):
            "Caffeinate disabled — battery low."
        default:
            "\(feature.displayName) ended."
        }
    }

    static func requestAuthorizationIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                return false
            }
        @unknown default:
            return false
        }
    }
}
