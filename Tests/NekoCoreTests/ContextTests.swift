import Foundation
import Testing
@testable import NekoCore

@Test func onlyExplicitlyGlobalChatsShareAContext() {
    let editor = ChatMode.perApp.resolve(bundleID: "com.microsoft.VSCode")
    let browser = ChatMode.perApp.resolve(bundleID: "com.apple.Safari")
    #expect(editor != browser)
    #expect(editor == ChatMode.perApp.resolve(bundleID: "com.microsoft.VSCode"))
    #expect(editor != .saved(.global))
    #expect(ChatMode.global.resolve(bundleID: nil) == .saved(.global))
    #expect(ChatMode.global.resolve(bundleID: "com.apple.Safari") == .saved(.global))
}

@Test func unidentifiedAppsFailClosed() {
    for bundle in [nil, "", "  "] as [String?] {
        let first = ChatMode.perApp.resolve(bundleID: bundle)
        let second = ChatMode.perApp.resolve(bundleID: bundle)
        #expect(first.savedScope == nil)
        #expect(first != second)
    }
}

@Test func temporaryContextsHaveNoStorageKey() {
    let first = ChatMode.temporary.resolve(bundleID: "com.apple.Safari")
    let second = ChatMode.temporary.resolve(bundleID: "com.apple.Safari")
    #expect(first.savedScope == nil)
    #expect(first != second)
}
