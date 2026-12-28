import Foundation

/// Every choice about how Context behaves, saved as plain JSON in Application
/// Support. `SettingsRegistry` describes each one.
///
/// Never put a secret here. API keys and passwords live in the Keychain only
/// (`SecretStore`): this file is readable text, and an AI may read settings.
///
/// Loading is tolerant and saving is lossless; see `SettingsGroup`.
public struct ContextSettings: SettingsGroup {
    public var fontSize: CGFloat = 18
    public var showMenuBarExtra: Bool = true
    public var pinOnTop: Bool = false
    public var hotKeyCode: UInt32 = 0 // ANSI A
    public var hotKeyModifiers: UInt32 = 0x0800 // optionKey
    public var obsidianVaultPath: String? = nil
    public var themeMode: ThemeMode { get { .system } set {} }
    /// Base vault folder; nil means `~/Context` (ADR-0002).
    public var baseVaultPath: String? = nil
    /// Keep copies as editable notes in the Clipboard pad.
    public var clipboardHistory: Bool = true
    /// OpenAI-compatible endpoint and model for AI actions; nil = defaults.
    public var aiBaseURL: String? = nil
    public var aiModel: String? = nil
    public var extensionsAllowNetwork: Bool { get { false } set {} }
    public var showInDock: Bool = true
    /// The look. Saved as `general.theme`; the old top-level "colorTheme" key
    /// is not read and stays in the file as it was.
    public var colorTheme: ColorTheme {
        get { general.theme }
        set { general.theme = newValue }
    }
    public var translucentWindow: Bool { get { false } set {} }
    public var lastExportDirectory: String? = nil

    public var general = GeneralSettings()
    public var writing = WritingSettings()
    public var models = ModelsSettings()
    public var refresh = RefreshSettings()
    public var usage = UsageRules()
    public var ais = AIsSettings()
    public var leftovers = SettingsLeftovers()

    public nonisolated(unsafe) static var shared = ContextSettings.load()

    public init() {}

    public init(
        fontSize: CGFloat = 18,
        showMenuBarExtra: Bool = true,
        pinOnTop: Bool = false,
        hotKeyCode: UInt32 = 0,
        hotKeyModifiers: UInt32 = 0x0800,
        obsidianVaultPath: String? = nil,
        themeMode: ThemeMode = .system,
        baseVaultPath: String? = nil,
        extensionsAllowNetwork: Bool = false,
        showInDock: Bool = true,
        colorTheme: ColorTheme = .navy,
        translucentWindow: Bool = false,
        lastExportDirectory: String? = nil
    ) {
        self.fontSize = fontSize
        self.showMenuBarExtra = showMenuBarExtra
        self.pinOnTop = pinOnTop
        self.hotKeyCode = hotKeyCode
        self.hotKeyModifiers = hotKeyModifiers
        self.obsidianVaultPath = obsidianVaultPath
        self.themeMode = themeMode
        self.baseVaultPath = baseVaultPath
        self.extensionsAllowNetwork = extensionsAllowNetwork
        self.showInDock = showInDock
        self.colorTheme = colorTheme
        self.translucentWindow = translucentWindow
        self.lastExportDirectory = lastExportDirectory
    }

    /// The retired appearance and network keys are not listed, so whatever an
    /// old file holds for them is kept as an unknown key and stays inert.
    public static let fields: [SettingsField<Self>] = [
        .value("fontSize", \.fontSize, valid: { $0 > 0 }),
        .value("showMenuBarExtra", \.showMenuBarExtra),
        .value("pinOnTop", \.pinOnTop),
        .value("hotKeyCode", \.hotKeyCode),
        .value("hotKeyModifiers", \.hotKeyModifiers),
        .optional("obsidianVaultPath", \.obsidianVaultPath),
        .optional("baseVaultPath", \.baseVaultPath),
        .value("clipboardHistory", \.clipboardHistory),
        .optional("aiBaseURL", \.aiBaseURL),
        .optional("aiModel", \.aiModel),
        .value("showInDock", \.showInDock),
        .optional("lastExportDirectory", \.lastExportDirectory),
        .group("general", \.general),
        .group("writing", \.writing),
        .group("models", \.models),
        .group("refresh", \.refresh),
        .group("usage", \.usage),
        .value("ais", \.ais, children: AIsSettings.fieldIDs, repair: { _ in .afterDamage }),
    ]

    // MARK: - Load and save

    public static var fileURL: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("ConstellationContext", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    public static func load() -> ContextSettings { load(from: fileURL) }

    /// Defaults when the file is missing or is not a JSON object. Never writes.
    ///
    /// Of a file that is there and can't be read, one thing is remembered:
    /// that nobody knows any more what the person kept from AIs.
    public static func load(from url: URL) -> ContextSettings {
        do {
            let data = try Data(contentsOf: url)
            var settings = try JSONDecoder().decode(ContextSettings.self, from: data)
            if let listed = noAIListInDoubt(data) {
                settings.ais.holdNoAIListInDoubt(adding: listed)
                // Or a group that is otherwise at its defaults is not saved.
                settings.leftovers.present.insert("ais")
            }
            return settings
        } catch {
            var settings = ContextSettings(), info = stat()
            if lstat(url.path, &info) == 0 || errno != ENOENT { settings.loseNoAIList() }
            return settings
        }
    }

    private mutating func loseNoAIList() {
        ais.leftovers.lost.insert("noAIEverSees")
        // Or a group that is otherwise at its defaults is not saved.
        leftovers.present.insert("ais")
    }

    /// Nil when nothing in the file puts the list "No AI ever sees" in doubt.
    /// A key that stands twice does when it is the AIs' own, or when nobody can
    /// say where it is; twice in another group it says nothing about the list.
    /// Else every line that any copy of the list holds, so that none is lost.
    private static func noAIListInDoubt(_ data: Data) -> [String]? {
        guard !hasEachKeyOnce(data) else { return nil }
        let walk = JSONKeyWalk(data, wanted: ["ais", "noAIEverSees"])
        if walk.isComplete, !walk.repeated.isEmpty, !walk.repeated.contains(where: { $0.first == "ais" }) { return nil }
        return walk.found.flatMap { keepingReadableTags($0, and: []) ?? [] }
    }

    /// The list "No AI ever sees" in the bytes of a settings file. Throws when
    /// the file or the list is damaged in any way, where `load` would go on
    /// with a default.
    public static func noAIEverSees(in data: Data) throws -> [String] {
        let settings = try JSONDecoder().decode(ContextSettings.self, from: data)
        guard noAIListInDoubt(data) == nil, settings.leftovers.unread["ais"] == nil, settings.ais.knowsWhatNoAISees else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return settings.ais.noAIEverSees
    }

    /// Foundation keeps one of two equal keys and says nothing, so
    /// `{"may": "writes", "may": "reads"}` would be a level nobody chose.
    ///
    /// Counts instead of parsing: every key and every text has two quotes, and
    /// a key that was dropped leaves two too many in the file. The file is
    /// known to be valid JSON by then, where backslashes stand only in texts.
    public static func hasEachKeyOnce(_ data: Data) -> Bool {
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

    public func save() { try? save(to: Self.fileURL) }

    /// A file already there that cannot be read, or that holds a key twice (one
    /// of the two is lost here), is copied beside itself first. If that copy
    /// fails, this throws and leaves the file alone.
    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if files.fileExists(atPath: url.path), !Self.readsWhole(url) {
            try Self.setAside(url)
        }
        try data.write(to: url, options: .atomic)
    }

    private static func readsWhole(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        return (try? JSONDecoder().decode(ContextSettings.self, from: data)) != nil && hasEachKeyOnce(data)
    }

    /// Copies to `settings.json.unreadable-1`, or the next free number.
    private static func setAside(_ url: URL) throws {
        let files = FileManager.default
        var number = 1
        var copy: URL
        repeat {
            copy = url.appendingPathExtension("unreadable-\(number)")
            number += 1
        } while files.fileExists(atPath: copy.path)
        do {
            try files.copyItem(at: url, to: copy)
        } catch {
            // A file we may not open can still be renamed.
            try? files.removeItem(at: copy)
            try files.moveItem(at: url, to: copy)
        }
    }
}
