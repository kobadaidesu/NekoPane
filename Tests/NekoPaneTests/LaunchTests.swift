import AppKit
import Testing
@testable import NekoPaneKit

@MainActor
@Test func savedCLIPathsMustNameExecutableFiles() throws {
    let name = "NekoPane.Startup." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    for invalid in ["/usr/bin", "/dev/null", "relative/path", ""] {
        defaults.set(invalid, forKey: "codexPath")
        #expect(NekoDelegate.locateCLI(defaults: defaults) == nil)
    }
    defaults.set("/usr/bin/true", forKey: "codexPath")
    #expect(NekoDelegate.locateCLI(defaults: defaults)?.path == "/usr/bin/true")
}
