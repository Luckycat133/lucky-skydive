import Foundation
import os

/// Thread-safe RAII wrapper for `NotificationCenter` observer tokens.
///
/// Automatically deregisters the underlying observer when `invalidate()` is
/// called or when the token is deallocated, eliminating manual `deinit`
/// boilerplate and `nonisolated(unsafe)` storage on `@MainActor` classes.
public final class NotificationObserverToken: Sendable {
    private let teardown: OSAllocatedUnfairLock<(@Sendable () -> Void)?>

    public init(
        center: NotificationCenter = .default,
        forName name: Notification.Name,
        object: AnyObject? = nil,
        queue: OperationQueue? = nil,
        using block: @escaping @Sendable (Notification) -> Void
    ) {
        // Box the non-Sendable NSObjectProtocol inside a Sendable teardown closure
        // protected by OSAllocatedUnfairLock so removal executes at most once.
        final class TokenBox: @unchecked Sendable {
            let center: NotificationCenter
            let rawToken: NSObjectProtocol
            init(center: NotificationCenter, rawToken: NSObjectProtocol) {
                self.center = center
                self.rawToken = rawToken
            }
            func remove() {
                center.removeObserver(rawToken)
            }
        }

        let raw = center.addObserver(forName: name, object: object, queue: queue, using: block)
        let box = TokenBox(center: center, rawToken: raw)
        self.teardown = OSAllocatedUnfairLock(initialState: { box.remove() })
    }

    public func invalidate() {
        let action = teardown.withLock { current -> (@Sendable () -> Void)? in
            let fn = current
            current = nil
            return fn
        }
        action?()
    }

    deinit {
        invalidate()
    }
}

/// Thread-safe collection of `NotificationObserverToken` instances with atomic reset.
public final class NotificationObserverBag: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [NotificationObserverToken]())

    public init() {}

    public var isEmpty: Bool {
        storage.withLock { $0.isEmpty }
    }

    public func insert(_ token: NotificationObserverToken) {
        storage.withLock { $0.append(token) }
    }

    @discardableResult
    public func observe(
        center: NotificationCenter = .default,
        forName name: Notification.Name,
        object: AnyObject? = nil,
        queue: OperationQueue? = nil,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> NotificationObserverToken {
        let token = NotificationObserverToken(
            center: center,
            forName: name,
            object: object,
            queue: queue,
            using: block
        )
        insert(token)
        return token
    }

    public func removeAll() {
        let tokens = storage.withLock { list -> [NotificationObserverToken] in
            let old = list
            list.removeAll()
            return old
        }
        for token in tokens {
            token.invalidate()
        }
    }

    deinit {
        removeAll()
    }
}
