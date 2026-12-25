import Foundation
import os
import SkydiveSupport
import XCTest

final class NotificationObserverTokenTests: XCTestCase {
    func testTokenDeregistersAutomaticallyOnDeallocation() {
        let center = NotificationCenter()
        let name = Notification.Name("skydive.test.observer.deinit")
        let counter = OSAllocatedUnfairLock(initialState: 0)

        do {
            let token = NotificationObserverToken(center: center, forName: name) { _ in
                counter.withLock { $0 += 1 }
            }
            withExtendedLifetime(token) {
                center.post(name: name, object: nil)
            }
        }
        XCTAssertEqual(counter.withLock { $0 }, 1)

        // After token leaves scope, posting must not invoke the observer.
        center.post(name: name, object: nil)
        XCTAssertEqual(counter.withLock { $0 }, 1)
    }

    func testBagRemoveAllInvalidatesAllRegisteredTokensIdempotently() {
        let center = NotificationCenter()
        let first = Notification.Name("skydive.test.bag.first")
        let second = Notification.Name("skydive.test.bag.second")
        let counter = OSAllocatedUnfairLock(initialState: 0)
        let bag = NotificationObserverBag()

        bag.observe(center: center, forName: first) { _ in
            counter.withLock { $0 += 1 }
        }
        bag.observe(center: center, forName: second) { _ in
            counter.withLock { $0 += 10 }
        }
        XCTAssertFalse(bag.isEmpty)

        center.post(name: first, object: nil)
        center.post(name: second, object: nil)
        XCTAssertEqual(counter.withLock { $0 }, 11)

        bag.removeAll()
        XCTAssertTrue(bag.isEmpty)
        bag.removeAll() // idempotent second call

        center.post(name: first, object: nil)
        center.post(name: second, object: nil)
        XCTAssertEqual(counter.withLock { $0 }, 11)
    }
}
