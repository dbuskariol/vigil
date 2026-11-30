import AppKit
import Foundation
import Observation
import ServiceManagement
import UserNotifications
import VigilCore
import VigilIdentifiers

/// Wraps `SMAppService.mainApp` for the Open-at-Login toggle.
///
/// Hard-guards `setEnabled(true)` on the bundle being installed at
/// `/Applications/Vigil.app` and not translocated.
@MainActor
@Observable
final class LoginItemController {
    private(set) var status: SMAppService.Status = .notRegistered

    init() { refresh() }

    var isEnabled: Bool { status == .enabled }

    var statusDescription: String {
        switch status {
        case .notRegistered:    "Not enabled"
        case .enabled:          "Enabled"
        case .requiresApproval: "Requires approval in System Settings"
        case .notFound:         "App not registered with launchd"
        @unknown default:       "Unknown"
        }
    }

    var canRegisterFromHere: Bool {
        AppLocation.isInstalledInApplications
    }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    enum SetEnabledResult { case ok, requiresMove, requiresApproval, failed(Error) }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> SetEnabledResult {
        if enabled && !canRegisterFromHere {
            return .requiresMove
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refresh()
            return status == .requiresApproval ? .requiresApproval : .ok
        } catch {
            refresh()
            return .failed(error)
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Post-hoc, heuristic detection of "App Management permission likely missing."
/// Observes Sparkle's install-time POSIX EPERM/EACCES failures over a 30-day window.
@MainActor
@Observable
final class SparkleUpdatePermissionTracker {
    static let shared = SparkleUpdatePermissionTracker()

    private enum Keys {
        static let lastFailureKind = "sparkle.lastFailureKind"
        static let lastFailureAt = "sparkle.lastFailureAt"
    }

    private var lastFailureKind: String {
        didSet { UserDefaults.standard.set(lastFailureKind, forKey: Keys.lastFailureKind) }
    }

    private var lastFailureAtRaw: Double {
        didSet { UserDefaults.standard.set(lastFailureAtRaw, forKey: Keys.lastFailureAt) }
    }

    private init() {
        self.lastFailureKind = UserDefaults.standard.string(forKey: Keys.lastFailureKind) ?? ""
        self.lastFailureAtRaw = UserDefaults.standard.double(forKey: Keys.lastFailureAt)
    }

    var appManagementLikelyMissing: Bool {
        guard lastFailureKind == FailureKind.installPermissionDenied.rawValue else {
            return false
        }
        let age = Date().timeIntervalSince1970 - lastFailureAtRaw
        return age > 0 && age < 30 * 24 * 60 * 60
    }

    func recordFailure(_ error: Error) {
        lastFailureKind = Self.classify(error as NSError).rawValue
        lastFailureAtRaw = Date().timeIntervalSince1970
    }

    func recordSuccess() {
        lastFailureKind = ""
        lastFailureAtRaw = 0
    }

    enum FailureKind: String {
        case installPermissionDenied
        case other
    }

    private static func classify(_ err: NSError) -> FailureKind {
        var current: NSError? = err
        while let e = current {
            if e.domain == NSPOSIXErrorDomain
                && (e.code == Int(EPERM) || e.code == Int(EACCES)) {
                return .installPermissionDenied
            }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .other
    }
}

/// Observable model of every permission Vigil tracks.
/// Drives the menu-bar warning dot (`.missingRequired` only) and the Setup window.
@MainActor
@Observable
final class PermissionState {

    enum Value: Equatable {
        case ok, missingRequired, missingSkipped, unknown

        var accessibilityLabel: String {
            switch self {
            case .ok: "Configured"
            case .missingRequired: "Attention needed"
            case .missingSkipped: "Skipped"
            case .unknown: "Checking"
            }
        }
    }

    private enum Keys {
        static let notificationsSkipped = "permission.notifications.skipped"
        static let loginItemSkipped = "permission.loginItem.skipped"
        static let appManagementSkipped = "permission.appManagement.skipped"
    }

    var location: Value = .unknown
    var helperContract: Value = .unknown
    var notifications: Value = .unknown
    var loginItem: Value = .unknown
    var appManagement: Value = .unknown

    var notificationsSkipped: Bool {
        didSet { UserDefaults.standard.set(notificationsSkipped, forKey: Keys.notificationsSkipped) }
    }
    var loginItemSkipped: Bool {
        didSet { UserDefaults.standard.set(loginItemSkipped, forKey: Keys.loginItemSkipped) }
    }
    var appManagementSkipped: Bool {
        didSet { UserDefaults.standard.set(appManagementSkipped, forKey: Keys.appManagementSkipped) }
    }

    init() {
        let defaults = UserDefaults.standard
        self.notificationsSkipped = defaults.bool(forKey: Keys.notificationsSkipped)
        self.loginItemSkipped = defaults.bool(forKey: Keys.loginItemSkipped)
        self.appManagementSkipped = defaults.bool(forKey: Keys.appManagementSkipped)
    }

    var hasRequiredMissing: Bool {
        [location, helperContract, notifications, loginItem, appManagement].contains(.missingRequired)
    }

    func refresh(loginItemController: LoginItemController) async {
        location = AppLocation.isInstalledInApplications ? .ok : .missingRequired

        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            notifications = .ok
        case .denied, .notDetermined:
            notifications = notificationsSkipped ? .missingSkipped : .missingRequired
        @unknown default:
            notifications = .unknown
        }

        loginItemController.refresh()
        loginItem = loginItemController.isEnabled
            ? .ok
            : (loginItemSkipped ? .missingSkipped : .missingRequired)

        appManagement = SparkleUpdatePermissionTracker.shared.appManagementLikelyMissing
            ? (appManagementSkipped ? .missingSkipped : .missingRequired)
            : .ok
    }

    func apply(report: StatusReport) {
        let contractOK = report.helper.approved && report.helper.contractMatches
        helperContract = contractOK ? .ok : .missingRequired
    }

    func markSkipped(_ step: OnboardingStep) {
        switch step {
        case .notifications:    notificationsSkipped = true
        case .openAtLogin:      loginItemSkipped = true
        case .allowAutoUpdates: appManagementSkipped = true
        default: break
        }
    }

    func unmarkSkipped(_ step: OnboardingStep) {
        switch step {
        case .notifications:    notificationsSkipped = false
        case .openAtLogin:      loginItemSkipped = false
        case .allowAutoUpdates: appManagementSkipped = false
        default: break
        }
    }
}
