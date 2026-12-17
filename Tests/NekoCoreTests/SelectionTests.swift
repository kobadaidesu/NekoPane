import Testing
import NekoCore

@Test func noAccessWithoutTrustOrDuringSecureInput() throws {
    #expect(throws: SelectionError.denied) {
        try SelectionPolicy.checkAccess(trusted: false, secureInput: false)
    }
    #expect(throws: SelectionError.protected) {
        try SelectionPolicy.checkAccess(trusted: true, secureInput: true)
    }
    try SelectionPolicy.checkAccess(trusted: true, secureInput: false)
}

@Test func protectedAndUnknownTargetsAreRejectedBeforeReadingText() {
    for (role, subrole, protected, error) in [
        ("AXTextField", "AXSecureTextField", false, SelectionError.protected),
        ("AXSecureTextField", nil, false, .protected),
        ("AXTextArea", "AXPasswordField", false, .protected),
        ("AXTextArea", nil, true, .protected),
        ("AXUnknown", nil, false, .unavailable),
        ("AXButton", nil, false, .unavailable)
    ] {
        var read = false
        #expect(throws: error) {
            try SelectionPolicy.read(role: role, subrole: subrole, protectedContent: protected) {
                read = true
                return "hidden"
            }
        }
        #expect(!read)
    }
}

@Test func readingASelectionPreservesWhitespaceAndUnicode() throws {
    let code = "  defer fmt.Println(\"ねこ\")\n"
    for role in ["AXTextArea", "AXWebArea", "AXTextField", "AXStaticText"] {
        let selected = try SelectionPolicy.read(role: role, subrole: nil, protectedContent: false) { code }
        #expect(selected == code)
    }
}

@Test func unsupportedSelectionDiffersFromAnEmptySelection() {
    #expect(throws: SelectionError.empty) {
        try SelectionPolicy.read(role: "AXWebArea", subrole: nil, protectedContent: false) { "" }
    }
    #expect(throws: SelectionError.unavailable) {
        try SelectionPolicy.read(role: "AXWebArea", subrole: nil, protectedContent: false) { nil }
    }
}
