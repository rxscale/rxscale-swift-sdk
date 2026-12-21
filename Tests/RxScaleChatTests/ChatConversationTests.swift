import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleChat

/// `ChatConversation` hands its snapshots to the subscribers without holding its lock: a subscriber
/// yields into an `AsyncStream`, and a consumer that is cancelled meanwhile runs `detach` inside the
/// Swift runtime's lock of its task. Holding the lock across the yield deadlocked those two.
final class ChatConversationTests: ChatTestCase {
    private func conversation() -> ChatConversation {
        ChatConversation(uid: chatConversation, sessions: RxTokenCache(provider: { sessionToken }))
    }

    private func start(_ generation: Int) -> Task<Void, Never> {
        Task {}
    }

    func testADetachFinishesWhileASubscriberIsBeingHandedASnapshot() {
        let conversation = conversation()
        let inSubscriber = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let calls = Shared(0)
        _ = conversation.attach(restart: true, start: start) { _ in
            calls.value += 1
            // The first call is the snapshot at attach; the read below is the second.
            if calls.value == 2 {
                inSubscriber.signal()
                _ = release.wait(timeout: .now() + 5)
            }
        }
        let other = conversation.attach(restart: true, start: start) { _ in }

        Thread.detachNewThread {
            conversation.apply(.window([message(1)]), generation: 1)
        }
        XCTAssertEqual(inSubscriber.wait(timeout: .now() + 5), .success, "the read reached the subscriber")

        let detached = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            conversation.detach(other)
            detached.signal()
        }
        XCTAssertEqual(detached.wait(timeout: .now() + 2), .success, "detach did not wait for the subscriber")
        release.signal()
    }

    func testEachSubscriberGetsTheSnapshotsInTheOrderTheyHappened() {
        let conversation = conversation()
        let seen = Recorded<Int>()
        _ = conversation.attach(restart: true, start: start) { snapshot in
            seen.append(snapshot.messages?.count ?? 0)
        }
        let group = DispatchGroup()
        for number in 1...50 {
            group.enter()
            DispatchQueue.global().async {
                conversation.apply(.after([message(number)]), generation: 1)
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        let counts = seen.values
        XCTAssertEqual(counts.first, 0, "the snapshot at attach comes first")
        XCTAssertEqual(counts.last, 50, "the last snapshot holds every message")
        XCTAssertEqual(counts, counts.sorted(), "a snapshot never follows a newer one")
    }
}
