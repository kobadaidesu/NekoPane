public enum SelectionError: Error, Equatable {
    case denied, protected, unavailable, empty
}

public enum SelectionPolicy {
    public static func checkAccess(trusted: Bool, secureInput: Bool) throws {
        guard trusted else { throw SelectionError.denied }
        guard !secureInput else { throw SelectionError.protected }
    }

    public static func read(
        role: String, subrole: String?, protectedContent: Bool,
        selectedText: () throws -> String?
    ) throws -> String {
        let kind = (role + (subrole ?? "")).lowercased()
        guard !protectedContent, !kind.contains("secure"), !kind.contains("password") else {
            throw SelectionError.protected
        }
        switch role {
        case "AXTextField", "AXTextArea", "AXWebArea", "AXStaticText", "AXComboBox", "AXDocument":
            break
        default:
            throw SelectionError.unavailable
        }
        guard let selection = try selectedText() else { throw SelectionError.unavailable }
        guard !selection.isEmpty else { throw SelectionError.empty }
        return selection
    }
}
