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
        .group("ais", \.ais),
    ]

    // MARK: - Load and save

    private static var fileURL: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("ConstellationContext", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    public static func load() -> ContextSettings { load(from: fileURL) }

    /// Defaults when the file is missing or is not a JSON object. Never writes.
    public static func load(from url: URL) -> ContextSettings {
        (try? read(url)) ?? ContextSettings()
    }

    public func save() { try? save(to: Self.fileURL) }

    /// A file already there that cannot be read is copied beside itself first.
    /// If that copy fails, this throws and leaves the file alone.
    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if files.fileExists(atPath: url.path), (try? Self.read(url)) == nil {
            try Self.setAside(url)
        }
        try data.write(to: url, options: .atomic)
    }

    private static func read(_ url: URL) throws -> ContextSettings {
        try JSONDecoder().decode(ContextSettings.self, from: Data(contentsOf: url))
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
