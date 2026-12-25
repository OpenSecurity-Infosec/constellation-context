import Foundation

/// A struct of settings that never loses what it cannot read.
///
/// Conforming types list each stored property once in `fields` and get this
/// `Codable` behaviour:
/// - a missing or null field takes its default;
/// - an unreadable field (wrong type, unknown choice, out of range) takes its
///   default and leaves its neighbours alone. The original JSON is written
///   back on save until someone changes that setting;
/// - a key this version does not know is written back unchanged;
/// - a field still at its default is left out of the file unless the file
///   already had it, so a default can change later for people who never chose.
public protocol SettingsGroup: Codable, Equatable, Sendable {
    init()
    static var fields: [SettingsField<Self>] { get }
    var leftovers: SettingsLeftovers { get set }
}

/// What a load found and could not use. Opaque to callers.
public struct SettingsLeftovers: Equatable, Sendable {
    struct Unread: Equatable, Sendable {
        var original: JSONValue
        /// What was used in its place; nil when nothing would be written.
        var standIn: JSONValue?
    }

    var unknown: [String: JSONValue] = [:]
    var unread: [String: Unread] = [:]
    /// Known keys that were in the file. Bookkeeping, so not part of equality.
    var present: Set<String> = []
    /// Keys whose value was lost with a damaged file, where a default would do
    /// harm. Saved as `lostMark`, which is unreadable on purpose, until the
    /// person chooses again. Not part of equality either.
    var lost: Set<String> = []
    static let lostMark = "lost"

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.unknown == b.unknown && a.unread == b.unread
    }
}

struct SettingsKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// One stored property of a settings group and how it reads and writes.
public struct SettingsField<Root: Sendable>: Sendable {
    typealias Reader = KeyedDecodingContainer<SettingsKey>
    typealias Writer = KeyedEncodingContainer<SettingsKey>

    let key: String
    /// Ids below this one when the property is itself a group.
    let children: [String]
    /// Returns false when the value was unreadable and a stand-in is in use.
    let read: @Sendable (inout Root, Reader) -> Bool
    let write: @Sendable (Root, inout Writer) throws -> Void
    let json: @Sendable (Root) -> JSONValue?
    let isDefault: @Sendable (Root) -> Bool

    /// Every setting id this field stands for: its key, or `key.child`.
    var ids: [String] { children.isEmpty ? [key] : children.map { "\(key).\($0)" } }
}

extension SettingsField where Root: SettingsGroup {
    /// `repair` can rescue part of a value that did not decode.
    static func value<V: Codable & Equatable & Sendable>(
        _ key: String,
        _ path: WritableKeyPath<Root, V> & Sendable,
        children: [String] = [],
        valid: @escaping @Sendable (V) -> Bool = { _ in true },
        repair: @escaping @Sendable (JSONValue) -> V? = { _ in nil }
    ) -> Self {
        let name = SettingsKey(key)
        return SettingsField(
            key: key,
            children: children,
            read: { root, c in
                do {
                    guard let found = try c.decodeIfPresent(V.self, forKey: name) else { return true }
                    guard valid(found) else { return false }
                    root[keyPath: path] = found
                    return true
                } catch {
                    if let raw = try? c.decode(JSONValue.self, forKey: name), let fixed = repair(raw) {
                        root[keyPath: path] = fixed
                    }
                    return false
                }
            },
            write: { root, c in try c.encode(root[keyPath: path], forKey: name) },
            json: { JSONValue.of($0[keyPath: path]) },
            isDefault: { $0[keyPath: path] == Root()[keyPath: path] }
        )
    }

    /// A setting that may be unset. Nil is never written.
    static func optional<V: Codable & Equatable & Sendable>(
        _ key: String,
        _ path: WritableKeyPath<Root, V?> & Sendable,
        valid: @escaping @Sendable (V) -> Bool = { _ in true }
    ) -> Self {
        let name = SettingsKey(key)
        return SettingsField(
            key: key,
            children: [],
            read: { root, c in
                do {
                    guard let found = try c.decodeIfPresent(V.self, forKey: name) else { return true }
                    guard valid(found) else { return false }
                    root[keyPath: path] = found
                    return true
                } catch {
                    return false
                }
            },
            write: { root, c in try c.encodeIfPresent(root[keyPath: path], forKey: name) },
            json: { root in root[keyPath: path].flatMap { JSONValue.of($0) } },
            isDefault: { $0[keyPath: path] == nil }
        )
    }

    /// A setting that is a whole group.
    static func group<G: SettingsGroup>(_ key: String, _ path: WritableKeyPath<Root, G> & Sendable) -> Self {
        value(key, path, children: G.fieldIDs)
    }
}

extension SettingsGroup {
    /// The id of every setting in this group, such as `waitMS`.
    static var fieldIDs: [String] { fields.flatMap(\.ids) }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: SettingsKey.self)
        let fields = Self.fields
        let known = Set(fields.map(\.key))
        for key in c.allKeys where !known.contains(key.stringValue) {
            // Only a number too large for any type fails here.
            leftovers.unknown[key.stringValue] = try? c.decode(JSONValue.self, forKey: key)
        }
        for field in fields {
            let key = SettingsKey(field.key)
            guard c.contains(key) else { continue }
            leftovers.present.insert(field.key)
            if !field.read(&self, c), let original = try? c.decode(JSONValue.self, forKey: key) {
                leftovers.unread[field.key] = .init(original: original, standIn: field.json(self))
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: SettingsKey.self)
        for (key, value) in leftovers.unknown {
            try c.encode(value, forKey: SettingsKey(key))
        }
        for field in Self.fields {
            if leftovers.lost.contains(field.key) {
                try c.encode(SettingsLeftovers.lostMark, forKey: SettingsKey(field.key))
            } else if let unread = leftovers.unread[field.key], unread.standIn == field.json(self) {
                try c.encode(unread.original, forKey: SettingsKey(field.key))
            } else if leftovers.present.contains(field.key) || !field.isDefault(self) {
                try field.write(self, &c)
            }
        }
    }
}

/// Settings looked up by a name that is data, such as a job or an AI.
/// One unreadable entry is set aside and written back; the rest still load.
public struct SettingsMap<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    private var values: [String: Value] = [:]
    private var unread: [String: JSONValue] = [:]

    public init(_ values: [String: Value] = [:]) { self.values = values }

    public var names: [String] { values.keys.sorted() }

    /// Setting an entry, or removing it with nil, also drops anything
    /// unreadable that was stored under the name.
    public subscript(name: String) -> Value? {
        get { values[name] }
        set {
            values[name] = newValue
            unread[name] = nil
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: SettingsKey.self)
        for key in c.allKeys {
            if let value = try? c.decode(Value.self, forKey: key) {
                values[key.stringValue] = value
            } else {
                unread[key.stringValue] = try? c.decode(JSONValue.self, forKey: key)
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: SettingsKey.self)
        for (key, value) in unread { try c.encode(value, forKey: SettingsKey(key)) }
        for (key, value) in values { try c.encode(value, forKey: SettingsKey(key)) }
    }
}
