import Foundation

/// One `Idempotency-Key` per intent (for example: hold this slot with this reason). The key is
/// reused for every attempt of the intent until it succeeds or the server answers `409`; after
/// that the same intent gets a new key. A replay after a lost answer therefore returns what the
/// first attempt created instead of creating it twice.
final class IntentKeys<Intent: Hashable>: @unchecked Sendable {
    /// Intents remembered at most; the oldest is forgotten first.
    static var maxIntents: Int {
        16
    }

    private let lock = NSLock()
    private let newKey: () -> String
    private var keys: [Intent: String] = [:]
    private var order: [Intent] = []

    /// `newKey` makes a key; a lower-case UUID v4 by default.
    init(newKey: @escaping () -> String = { UUID().uuidString.lowercased() }) {
        self.newKey = newKey
    }

    /// The key of `intent`: the remembered one, or a new one.
    func key(for intent: Intent) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let key = keys[intent] {
            return key
        }
        let key = newKey()
        keys[intent] = key
        order.append(intent)
        while order.count > Self.maxIntents {
            let oldest = order.removeFirst()
            keys[oldest] = nil
        }
        return key
    }

    /// Drops `key` of `intent`, unless a concurrent attempt already replaced it.
    func finish(_ intent: Intent, key: String) {
        lock.lock()
        defer { lock.unlock() }
        if keys[intent] == key {
            keys[intent] = nil
            order.removeAll { $0 == intent }
        }
    }
}
