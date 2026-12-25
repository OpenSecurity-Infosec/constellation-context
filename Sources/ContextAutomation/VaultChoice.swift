import Foundation

/// Which vault `contextctl` operates on, in order: `--vault`, then
/// `baseVaultPath` in the app's settings file, then `~/Context`.
///
/// The settings file is parsed as raw JSON and only read: never written,
/// moved or repaired, whatever it contains. A chosen vault that does
/// not exist (an unmounted disk, say) is an error — never a silent fall
/// back to `~/Context`, and the folder is never created here.
public enum VaultChoice {
    /// The app's settings file: `~/Library/Application Support/ConstellationContext/settings.json`.
    public static var settingsURL: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("ConstellationContext", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    /// Resolves the vault. `explicit` is the `--vault` value, if any.
    /// Throws `ToolError` when the resolved folder is missing or is not
    /// a directory.
    public static func resolve(
        explicit: String?,
        settingsURL: URL,
        defaultRoot: URL
    ) throws -> URL {
        let chosen: String?
        if let explicit, !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chosen = explicit
        } else {
            chosen = settingsVaultPath(at: settingsURL)
        }
        let root = chosen.map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
        } ?? defaultRoot
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw ToolError.message(
                "Vault folder does not exist: \(truncatedForMessage(root.lastPathComponent)). "
                + "Mount the disk or pass --vault with a folder that exists.")
        }
        return root
    }

    /// `baseVaultPath` from the settings file, or nil when the file is
    /// missing, unreadable, is not a JSON object, or holds no usable
    /// string there. Reading only; the file is never modified.
    public static func settingsVaultPath(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any],
              let raw = dictionary["baseVaultPath"] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
