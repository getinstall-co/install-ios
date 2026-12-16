import Foundation

/// Client-side copy of the server rules, so obviously broken events are reported in debug and never block the queue.
public enum EventRules {
    public static let maxBatch = 50
    public static let maxQueued = 1000

    public static func problem(name: String, revenue: Double?, currency: String?) -> String? {
        if name.range(of: "^[a-z][a-z0-9_]{0,39}$", options: .regularExpression) == nil {
            return "Event names use 1-40 lowercase letters, numbers, and underscores, starting with a letter: \(name)"
        }
        if let revenue, !revenue.isFinite { return "revenue must be a finite number" }
        if let currency, currency.uppercased().range(of: "^[A-Z]{3}$", options: .regularExpression) == nil {
            return "currency must be a three-letter ISO 4217 code, such as USD"
        }
        if revenue != nil && currency == nil { return "revenue needs a currency, such as USD" }
        return nil
    }

    public static func newEventId() -> String {
        "evt_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
}

/// What to do with a batch after the server answers.
public enum FlushOutcome: Equatable {
    /// The server processed every event (accepted, duplicate, or rejected). Remove them.
    case remove
    /// Network trouble, a server error, rate limiting, or an auth problem. Keep the events and try later.
    case keep
    /// The batch itself is malformed and will never succeed. Remove it so it cannot block newer events.
    case drop

    public static func from(status: Int?) -> FlushOutcome {
        guard let status else { return .keep }
        switch status {
        case 200..<300: return .remove
        case 400, 413, 422: return .drop
        default: return .keep
        }
    }
}

/// A crash-safe event queue backed by one JSON file. Every mutation is written before it returns.
public final class EventStore {
    private let file: URL
    private let limit: Int
    private let lock = NSLock()
    private var events: [[String: Any]]

    public init(file: URL, limit: Int = EventRules.maxQueued) {
        self.file = file
        self.limit = limit
        if let data = try? Data(contentsOf: file),
           let json = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            events = json
        } else {
            events = []
        }
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return events.count
    }

    /// Adds an event. When the queue is full the oldest event is dropped.
    public func append(_ event: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(event) else { return }
        lock.lock(); defer { lock.unlock() }
        events.append(event)
        if events.count > limit { events.removeFirst(events.count - limit) }
        persist()
    }

    public func batch(max: Int = EventRules.maxBatch) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return Array(events.prefix(max))
    }

    /// Removes only the given IDs, so events queued while a request was in flight are kept.
    public func remove(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        events.removeAll { ids.contains($0["eventId"] as? String ?? "") }
        persist()
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        events = []
        persist()
    }

    private func persist() {
        if let data = try? JSONSerialization.data(withJSONObject: events) {
            try? data.write(to: file, options: .atomic)
        }
    }
}

public enum EventPayload {
    /// Builds a queued event. Properties that JSON cannot represent are dropped.
    public static func make(name: String, props: [String: Any], revenue: Double?, currency: String?, now: Date = Date()) -> [String: Any] {
        var event: [String: Any] = ["eventId": EventRules.newEventId(), "name": name, "ts": Int(now.timeIntervalSince1970 * 1000)]
        let clean = props.filter { _, value in
            value is String || value is Bool || value is NSNull || (value as? NSNumber).map { $0.doubleValue.isFinite } == true
        }
        if !clean.isEmpty { event["props"] = clean }
        if let revenue { event["revenue"] = revenue }
        if let currency { event["currency"] = currency.uppercased() }
        return event
    }
}
