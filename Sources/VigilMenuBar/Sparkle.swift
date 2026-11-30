import Foundation
import Observation
import Sparkle
import VigilIdentifiers

@MainActor
@Observable
final class UpdateController {
    var canCheckForUpdates = false

    @ObservationIgnored private let updaterController: SPUStandardUpdaterController?
    @ObservationIgnored private let sparkleDelegate: SparkleDelegate?
    @ObservationIgnored private var observation: NSKeyValueObservation?

    init() {
        guard Self.configurationIsPresent else {
            updaterController = nil
            sparkleDelegate = nil
            return
        }

        let delegate = SparkleDelegate()
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: delegate,
            userDriverDelegate: nil
        )
        sparkleDelegate = delegate
        updaterController = controller
        canCheckForUpdates = controller.updater.canCheckForUpdates
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, change in
            guard let canCheck = change.newValue else { return }
            Task { @MainActor [weak self] in
                self?.canCheckForUpdates = canCheck
            }
        }
    }

    isolated deinit {
        observation?.invalidate()
    }

    var isConfigured: Bool {
        updaterController != nil
    }

    func checkForUpdates() {
        updaterController?.checkForUpdates(nil)
    }

    private static var configurationIsPresent: Bool {
        guard let feedURL = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let publicKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String else {
            return false
        }
        return URL(string: feedURL)?.scheme == "https"
            && !publicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Boots out every Vigil-owned LaunchAgent before Sparkle replaces the
/// bundled CLI binary, and classifies failure outcomes for the App
/// Management permission heuristic.
final class SparkleDelegate: NSObject, SPUUpdaterDelegate {

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        let labels = [
            VigilIdentifiers.lidAwakeAgentLabel,
            VigilIdentifiers.caffeinateAgentLabel,
        ]
        let domain = "gui/\(getuid())"
        for label in labels {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            task.arguments = ["bootout", "\(domain)/\(label)"]
            try? task.run()
            task.waitUntilExit()
        }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        Task { @MainActor in
            SparkleUpdatePermissionTracker.shared.recordFailure(error)
        }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if error == nil {
            Task { @MainActor in
                SparkleUpdatePermissionTracker.shared.recordSuccess()
            }
        }
    }
}
