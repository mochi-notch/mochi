/// A dictionary that forgets the entry used longest ago once it holds more than `capacity`.
/// Finding that entry looks at all of them, so keep the capacity in the hundreds.
nonisolated struct BoundedCache<Key: Hashable, Value> {
    let capacity: Int
    private var entries: [Key: (value: Value, lastUse: Int)] = [:]
    private var useCount = 0

    init(capacity: Int) {
        self.capacity = capacity
    }

    var count: Int { entries.count }

    subscript(key: Key) -> Value? {
        mutating get {
            guard let value = entries[key]?.value else { return nil }
            useCount += 1
            entries[key]?.lastUse = useCount
            return value
        }
        set {
            useCount += 1
            entries[key] = newValue.map { ($0, useCount) }
            if entries.count > capacity, let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
                entries[oldest] = nil
            }
        }
    }
}
