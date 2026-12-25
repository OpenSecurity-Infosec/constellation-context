import ContextDomain
import ContextStore
import Foundation

/// Reads what each AI may do from the app's settings file. Never writes it:
/// no tool can change a level.
///
/// An AI's name is what it calls itself, and any program the person runs could
/// use another's, or write the files directly. So this guards against
/// mistakes and is not a wall.
public struct AILevels: Sendable {
    private let settings: @Sendable () -> AIsSettings

    /// The file is read again for every question, so a change in Settings
    /// counts from the next call. Missing or damaged, it lets every AI read.
    public init(settingsURL: URL) {
        settings = {
            guard let data = try? Data(contentsOf: settingsURL), Self.hasEachKeyOnce(data),
                  let all = try? JSONDecoder().decode(ContextSettings.self, from: data) else { return AIsSettings() }
            return all.ais
        }
    }

    private init() { settings = { AIsSettings() } }

    /// Foundation keeps one of two equal keys and says nothing, so
    /// `{"may": "writes", "may": "reads"}` would be a level nobody chose.
    ///
    /// Counts instead of parsing: every key and every text has two quotes, and
    /// a key that was dropped leaves two too many in the file. The file is
    /// known to be valid JSON by then, where backslashes stand only in texts.
    static func hasEachKeyOnce(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data), let text = String(data: data, encoding: .utf8) else { return false }
        func strings(in value: Any) -> Int {
            switch value {
            case is NSString: 1
            case let list as NSArray: list.reduce(0) { $0 + strings(in: $1) }
            // As Swift compares them: two spellings of "é" are one key.
            case let object as NSDictionary:
                Set(object.allKeys.compactMap { $0 as? String }).count + object.allValues.reduce(0) { $0 + strings(in: $1) }
            default: 0
            }
        }
        let plain = text.replacingOccurrences(of: "\\\\", with: "", options: .literal).replacingOccurrences(of: "\\\"", with: "", options: .literal)
        return plain.utf8.count { $0 == UInt8(ascii: "\"") } == 2 * strings(in: json)
    }

    /// Looks at no file.
    public static let readsOnly = AILevels()

    func grant(for agent: String?) -> AIGrant { settings().grant(for: agent) }
}
