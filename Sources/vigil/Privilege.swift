import Foundation
import VigilCore
import VigilIdentifiers

/// Privileged `pmset` execution + scoped one-time-approval helper install.
///
/// The sudoers allowlist surface is intentionally narrow and gated on a
/// single set of verbs (see `VigilIdentifiers.sudoersVerbs`); the in-binary
/// `PMSetAllowlist.isAllowed` adds a second layer of validation on the pmset
/// arguments themselves. Caffeinate uses none of this surface.
enum Privilege {
    static let approvedHelperFlag = "--approved-helper"
    static let adminPromptFlag = "--admin-prompt"

    static var useAdminPrompt: Bool {
        CommandLine.arguments.contains(adminPromptFlag)
    }

    static var useApprovedHelper: Bool {
        CommandLine.arguments.contains(approvedHelperFlag) && approvedHelperIsUsable()
    }

    static func runPMSetBatch(_ commands: [[String]]) throws {
        guard !commands.isEmpty else { return }

        if getuid() == 0 {
            for arguments in commands {
                _ = try Shell.run("/usr/bin/pmset", arguments)
            }
        } else if useAdminPrompt {
            let script = (["set -e"] + commands.map { arguments in
                ShellQuoting.shellQuote("/usr/bin/pmset") + " " + arguments.map(ShellQuoting.shellQuote).joined(separator: " ")
            }).joined(separator: "\n")
            try runPrivilegedShellCommand(script)
        } else if useApprovedHelper {
            try runApprovedHelperPMSetBatch(commands)
        } else {
            _ = try Shell.run("/usr/bin/sudo", ["-v"])
            for arguments in commands {
                _ = try Shell.run("/usr/bin/sudo", ["/usr/bin/pmset"] + arguments)
            }
        }
    }

    static func runRootPMSetBatch(from encodedPayload: String?) throws {
        guard getuid() == 0 else {
            throw RuntimeError.commandFailed("privileged-pmset-batch", "This command must run as root.")
        }
        guard let encodedPayload,
              let data = Data(base64Encoded: encodedPayload),
              let commands = try JSONSerialization.jsonObject(with: data) as? [[String]] else {
            throw RuntimeError.commandFailed("privileged-pmset-batch", "Invalid command payload.")
        }

        for arguments in commands {
            guard PMSetAllowlist.isAllowed(arguments) else {
                throw RuntimeError.commandFailed(
                    "privileged-pmset-batch",
                    "Rejected pmset arguments: \(arguments.joined(separator: " "))"
                )
            }
            _ = try Shell.run("/usr/bin/pmset", arguments)
        }
    }

    static func runApprovedHelperPMSetBatch(_ commands: [[String]]) throws {
        let data = try JSONSerialization.data(withJSONObject: commands)
        let encoded = data.base64EncodedString()
        _ = try Shell.run("/usr/bin/sudo", ["-n", VigilIdentifiers.privilegedHelperPath, "privileged-pmset-batch", encoded])
    }

    static func approvedHelperIsUsable() -> Bool {
        FileManager.default.isExecutableFile(atPath: VigilIdentifiers.privilegedHelperPath)
            && (try? Shell.run("/usr/bin/sudo", ["-n", VigilIdentifiers.privilegedHelperPath, "approval-status"], requireSuccess: false).status) == 0
    }

    static func printApprovalStatus() {
        if getuid() == 0 {
            print("Approved helper can run as root.")
        } else if approvedHelperIsUsable() {
            print("Approved helper: installed")
        } else {
            print("Approved helper: not installed")
        }
    }

    static func installApprovedHelper() throws {
        guard getuid() != 0 else {
            throw RuntimeError.commandFailed("approve-all", "Run approval from the menu app or a normal user shell.")
        }

        if VigilIdentifiers.isTranslocated {
            throw RuntimeError.refused("""
            Refusing to install the privileged helper from a translocated bundle.
            macOS Gatekeeper has quarantined this launch under /private/var/folders/…/AppTranslocation/….
            Move Vigil.app to /Applications first, then re-run `vigil approve-all`.
            """)
        }

        let script = ShellQuoting.helperInstallScript(sourcePath: Utility.currentExecutablePath())
        try runPrivilegedShellCommand(script)
        print("Approved helper: installed")
    }

    static func printPrivilegedVersion() {
        print(VigilVersion.value)
    }

    static func printPrivilegedIPCContractVersion() {
        print(String(VigilIdentifiers.IPCContractVersion))
    }

    static func runPrivilegedShellCommand(_ command: String) throws {
        let script = "do shell script \(ShellQuoting.appleScriptString(command)) with administrator privileges"
        _ = try Shell.run("/usr/bin/osascript", ["-e", script])
    }
}
