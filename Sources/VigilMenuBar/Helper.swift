import AppKit
import Foundation
import VigilCore
import VigilIdentifiers

/// Result of invoking an external executable from the menu app.
struct HelperResult: Sendable {
    var status: Int32
    var output: String
}

/// Resolves and invokes the bundled `vigil` CLI (or another system binary)
/// off the cooperative thread pool so `Process.waitUntilExit()` never stalls
/// Swift concurrency workers.
enum Helper {
    static let approvedHelperFlag = "--approved-helper"
    static let adminPromptFlag = "--admin-prompt"

    static var executablePath: String {
        if let resourceURL = Bundle.main.resourceURL?.appendingPathComponent("vigil"),
           FileManager.default.isExecutableFile(atPath: resourceURL.path) {
            return resourceURL.path
        }

        let localBuild = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/release/vigil")
        if FileManager.default.isExecutableFile(atPath: localBuild.path) {
            return localBuild.path
        }

        return "/usr/local/bin/vigil"
    }

    static func run(_ arguments: [String]) async -> HelperResult {
        await runExecutable(executablePath, arguments: arguments)
    }

    static func runExecutable(_ path: String, arguments: [String]) async -> HelperResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments

                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe

                do {
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    let output = String(data: data, encoding: .utf8) ?? ""
                    continuation.resume(returning: HelperResult(
                        status: process.terminationStatus,
                        output: output.trimmingCharacters(in: .whitespacesAndNewlines)
                    ))
                } catch {
                    continuation.resume(returning: HelperResult(status: 1, output: error.localizedDescription))
                }
            }
        }
    }

    /// Runs a shell script with macOS administrator privileges via `NSAppleScript`
    /// off the cooperative thread pool.
    static func runPrivilegedShellScript(_ script: String, successMessage: String) async -> HelperResult {
        let encoded = Data(script.utf8).base64EncodedString()
        let command = "/bin/sh -c \(ShellQuoting.shellQuote("printf %s \(ShellQuoting.shellQuote(encoded)) | /usr/bin/base64 -D | /bin/sh"))"
        let source = "do shell script \(ShellQuoting.appleScriptString(command)) with administrator privileges"

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                if let error {
                    let message = error[NSAppleScript.errorMessage] as? String ?? "\(error)"
                    continuation.resume(returning: HelperResult(status: 1, output: message))
                } else {
                    continuation.resume(returning: HelperResult(
                        status: 0,
                        output: result?.stringValue ?? successMessage
                    ))
                }
            }
        }
    }
}

/// Installs and revokes the privileged helper / sudoers entry. Uses the shared
/// `ShellQuoting.helperInstallScript` so CLI and menu app stay byte-identical.
enum ApprovedHelperInstaller {
    static func install(helperPath: String) async -> HelperResult {
        await Helper.runPrivilegedShellScript(
            ShellQuoting.helperInstallScript(sourcePath: helperPath),
            successMessage: "Approved helper: installed"
        )
    }

    static func revoke() async -> HelperResult {
        let script = """
        set -e
        rm -f \(ShellQuoting.shellQuote(VigilIdentifiers.privilegedHelperPath)) \(ShellQuoting.shellQuote(VigilIdentifiers.sudoersPath))
        """
        return await Helper.runPrivilegedShellScript(
            script,
            successMessage: "Approved helper: removed"
        )
    }
}

/// Bundle location & Gatekeeper App Translocation checks shared across the menu app.
enum AppLocation {
    static let applicationsURL = URL(fileURLWithPath: "/Applications/Vigil.app")

    static var isTranslocated: Bool {
        VigilIdentifiers.isTranslocated
    }

    static var isInstalledInApplications: Bool {
        !isTranslocated
            && Bundle.main.bundleURL.standardizedFileURL.path == applicationsURL.standardizedFileURL.path
    }

    static var translocationMessage: String {
        "Vigil is running from a quarantined location. Move Vigil.app to /Applications before enabling."
    }
}
