import Foundation

/// Where settings are kept. The app backs this with UserDefaults; tests keep it in memory.
public protocol KeyValueStore: AnyObject {
    func string(_ key: String) -> String?
    func setString(_ value: String?, _ key: String)
}

extension KeyValueStore {
    func int(_ key: String) -> Int? { string(key).flatMap { Int($0) } }
    func setInt(_ value: Int, _ key: String) { setString(String(value), key) }
    func int64(_ key: String) -> Int64? { string(key).flatMap { Int64($0) } }
    func setInt64(_ value: Int64, _ key: String) { setString(String(value), key) }
    func bool(_ key: String) -> Bool? { string(key).map { $0 == "1" } }
    func setBool(_ value: Bool, _ key: String) { setString(value ? "1" : "0", key) }
    func remove(_ key: String) { setString(nil, key) }
}

public final class MemoryStore: KeyValueStore {
    private var values: [String: String] = [:]
    private let lock = NSLock()

    public init() {}

    public func string(_ key: String) -> String? {
        lock.withLock { values[key] }
    }

    public func setString(_ value: String?, _ key: String) {
        lock.withLock { values[key] = value }
    }
}

public final class DefaultsStore: KeyValueStore {
    private let defaults: UserDefaults
    private let prefix: String

    public init(_ defaults: UserDefaults = .standard, prefix: String = "tempo.") {
        self.defaults = defaults
        self.prefix = prefix
    }

    public func string(_ key: String) -> String? {
        defaults.string(forKey: prefix + key)
    }

    public func setString(_ value: String?, _ key: String) {
        if let value {
            defaults.set(value, forKey: prefix + key)
        } else {
            defaults.removeObject(forKey: prefix + key)
        }
    }
}
