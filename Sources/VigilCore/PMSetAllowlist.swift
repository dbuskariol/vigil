import Foundation

/// Defence-in-depth argument allowlist for privileged `pmset` batches.
///
/// Any change to the allowed options, settings, or value ranges requires
/// bumping `VigilIdentifiers.IPCContractVersion`.
public enum PMSetAllowlist {
    private static let allowedOptions: Set<String> = ["-a", "-b", "-c"]
    private static let allowedSettings: Set<String> = [
        "disablesleep", "sleep", "disksleep", "ttyskeepawake", "tcpkeepalive"
    ]

    public static func isAllowed(_ arguments: [String]) -> Bool {
        guard !arguments.isEmpty else { return false }

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if allowedOptions.contains(argument) {
                index += 1
                continue
            }
            guard allowedSettings.contains(argument),
                  index + 1 < arguments.count,
                  valueIsAllowed(arguments[index + 1], for: argument) else {
                return false
            }
            index += 2
        }
        return true
    }

    public static func valueIsAllowed(_ value: String, for setting: String) -> Bool {
        guard let integer = Int(value), integer >= 0 else { return false }
        switch setting {
        case "disablesleep", "ttyskeepawake", "tcpkeepalive":
            return integer == 0 || integer == 1
        case "sleep", "disksleep":
            return integer <= 86400
        default:
            return false
        }
    }
}
