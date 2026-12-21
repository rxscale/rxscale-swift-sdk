#if os(iOS)
import UIKit
import XCTest
@testable import RxScaleStorefront

/// The app's foreground state, as the reads follow it: the app's own notifications, through a
/// notification center of the test's own.
final class StorefrontForegroundTests: XCTestCase {
    @MainActor
    func testTheAppsStateAndItsNotificationsAreFollowedOnceStarted() {
        let center = NotificationCenter()
        let foreground = StorefrontForeground(
            isForeground: true,
            following: StorefrontForeground.AppSource(center: center, inForeground: { false })
        )
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertTrue(foreground.isForeground, "nothing is followed before start()")
        XCTAssertEqual(foreground.observerCount, 0)

        foreground.start()
        XCTAssertFalse(foreground.isForeground, "the app's state when it starts")
        XCTAssertEqual(foreground.observerCount, 2)
        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertTrue(foreground.isForeground)
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertFalse(foreground.isForeground)

        foreground.start()
        XCTAssertEqual(foreground.observerCount, 2, "started once")
        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertTrue(foreground.isForeground)
    }

    @MainActor
    func testAnInstanceThatFollowsNoAppChangesOnlyWhenSet() {
        let foreground = StorefrontForeground(isForeground: true)
        foreground.start()
        XCTAssertEqual(foreground.observerCount, 0, "it observes nothing")
        XCTAssertTrue(foreground.isForeground)
        foreground.set(false)
        XCTAssertFalse(foreground.isForeground)
    }
}
#endif
