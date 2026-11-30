import AppKit
import Foundation
import Security
import VigilCore
import VigilIdentifiers

/// `SecTranslocateCreateOriginalPathForURL` exists in `Security.framework`
/// but isn't auto-bridged into Swift through `import Security`. Returns the
/// user-visible source URL for a translocated bundle; passes the input through
/// unchanged when not translocated.
@_silgen_name("SecTranslocateCreateOriginalPathForURL")
private func _SecTranslocateCreateOriginalPathForURL(
    _ translocatedURL: CFURL,
    _ error: UnsafeMutablePointer<Unmanaged<CFError>?>?
) -> Unmanaged<CFURL>?

/// Detects translocation, copies the user-visible source bundle into
/// /Applications, strips the quarantine attribute, persists a resume marker,
/// relaunches from the new location, and terminates the current process.
enum AppRelocator {

    enum RelocationError: Error, CustomStringConvertible, Equatable {
        case alreadyExists
        case copyFailed(String)
        case sourceUnreadable

        var description: String {
            switch self {
            case .alreadyExists:
                return "Another copy of Vigil.app already exists at /Applications. Replace it to continue."
            case .copyFailed(let message):
                return "Move failed: \(message)"
            case .sourceUnreadable:
                return "Could not read the current Vigil.app bundle."
            }
        }
    }

    static var currentBundleURL: URL { Bundle.main.bundleURL }
    static var targetURL: URL { AppLocation.applicationsURL }
    static var isAlreadyInApplications: Bool { AppLocation.isInstalledInApplications }

    static func originalBundleURL() -> URL {
        var err: Unmanaged<CFError>?
        if let resolved = _SecTranslocateCreateOriginalPathForURL(
            currentBundleURL as CFURL, &err
        )?.takeRetainedValue() {
            return resolved as URL
        }
        return currentBundleURL
    }

    static func existingApplicationsCopyIsVigil() -> Bool {
        guard FileManager.default.fileExists(atPath: targetURL.path) else { return false }
        return Bundle(url: targetURL)?.bundleIdentifier == VigilIdentifiers.bundleID
    }

    /// Idempotent: returns immediately if already in /Applications.
    /// On success, launches the relocated app and terminates the current process.
    static func moveAndRelaunch(replaceExisting: Bool) async throws {
        if isAlreadyInApplications { return }

        let source = originalBundleURL()
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else {
            throw RelocationError.sourceUnreadable
        }

        if fm.fileExists(atPath: targetURL.path) {
            guard replaceExisting else { throw RelocationError.alreadyExists }
            do { try fm.removeItem(at: targetURL) }
            catch { try await runPrivileged("/bin/rm -rf \(ShellQuoting.shellQuote(targetURL.path))") }
        }

        do { try fm.copyItem(at: source, to: targetURL) }
        catch {
            try await runPrivileged(
                "/bin/cp -R \(ShellQuoting.shellQuote(source.path)) \(ShellQuoting.shellQuote(targetURL.path))"
            )
        }

        // Strip the quarantine xattr so Gatekeeper doesn't re-translocate
        // the moved copy. Safe because the codesigning signature is still
        // validated on launch.
        _ = await Helper.runExecutable(
            "/usr/bin/xattr",
            arguments: ["-d", "-r", "com.apple.quarantine", targetURL.path]
        )

        // Persist the resume step as a file (not UserDefaults — cfprefsd
        // writes can lag a deliberate terminate).
        try Paths.ensureAppSupportDirectoryExists()
        try OnboardingStep.approveAdmin.rawValue.write(
            to: Paths.onboardingResumeMarker,
            atomically: true,
            encoding: .utf8
        )

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: targetURL, configuration: config)

        try? await Task.sleep(for: .milliseconds(250))
        await MainActor.run { NSApp.terminate(nil) }
    }

    private static func runPrivileged(_ command: String) async throws {
        let result = await Helper.runPrivilegedShellScript("set -e\n\(command)", successMessage: "")
        if result.status != 0 {
            throw RelocationError.copyFailed(result.output)
        }
    }
}
