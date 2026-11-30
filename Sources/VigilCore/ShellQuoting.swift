import Foundation
import VigilIdentifiers

/// POSIX-shell and AppleScript string quoting shared by the CLI and menu app.
public enum ShellQuoting {
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func appleScriptString(_ value: String) -> String {
        "\"" + value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Single-source-of-truth shell script that installs the privileged helper
    /// binary and its narrowly-scoped sudoers rule (validated via `visudo -cf`).
    /// Shared by `vigil approve-all` and the menu app's `ApprovedHelperInstaller`.
    public static func helperInstallScript(sourcePath: String, user: String = NSUserName()) -> String {
        let sudoersLine = VigilIdentifiers.sudoersLine(for: user)
        let helperPath = VigilIdentifiers.privilegedHelperPath
        let sudoersPath = VigilIdentifiers.sudoersPath
        return """
        set -e
        install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
        install -o root -g wheel -m 755 \(shellQuote(sourcePath)) \(shellQuote(helperPath))
        umask 022
        printf '%s\\n' \(shellQuote(sudoersLine)) > \(shellQuote(sudoersPath))
        chown root:wheel \(shellQuote(sudoersPath))
        chmod 0440 \(shellQuote(sudoersPath))
        /usr/sbin/visudo -cf \(shellQuote(sudoersPath))
        """
    }
}
