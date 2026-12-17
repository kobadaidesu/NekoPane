import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Testing
@testable import NekoCore

@Test func followsTheInvokingDisplayAndExpandsDown() {
    for display in [
        CGRect(x: 0, y: 27, width: 1440, height: 873),
        CGRect(x: -1680, y: 200, width: 1680, height: 1000),
        CGRect(x: 100, y: -900, width: 1024, height: 768),
        CGRect(x: 1920, y: 0, width: 600, height: 540)
    ] {
        let placement = PanelPlacement(screen: display, width: 652, prior: nil, petHeight: 64)
        let input = placement.rect(height: 64)
        let answer = placement.rect(height: placement.heightLimit)
        #expect(display.contains(input))
        #expect(display.contains(answer))
        #expect(abs(input.midX - display.midX) <= 1)
        #expect(input.maxY == answer.maxY)
        #expect(answer.maxY + 64 <= display.maxY)
    }
}

@Test func staleWindowPositionsCannotStrandThePanelOnAnUnpluggedScreen() {
    let screen = CGRect(x: 0, y: 38, width: 1024, height: 702)
    let lost = CGRect(x: 3000, y: -900, width: 1700, height: 600)
    let placement = PanelPlacement(screen: screen, width: lost.width, prior: lost, petHeight: 72)
    #expect(screen.contains(placement.rect(height: placement.heightLimit)))
}

@Test func shortDisplaysLeaveRoomForTheEntireCatAfterADrag() {
    let visible = CGRect(x: -1024, y: -420, width: 1024, height: 400)
    let prior = CGRect(x: -940, y: -500, width: 652, height: 180)
    let placement = PanelPlacement(screen: visible, width: prior.width, prior: prior, petHeight: 80)
    for target in [placement.heightLimit, 1_000] {
        let frame = placement.rect(height: target)
        #expect(placement.area.contains(frame))
        #expect(frame.maxY + 80 <= placement.area.maxY)
    }
}
