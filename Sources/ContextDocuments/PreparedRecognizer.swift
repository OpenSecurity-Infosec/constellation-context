import CoreGraphics
import CoreText
import CryptoKit
import Darwin
import Foundation

/// Vision in the helper, but only once macOS has its models ready. Otherwise
/// the time limit would stop the preparing half way, every time. See
/// `ReaderHelper.prepare`.
///
/// A reader can't write, so it can't get a model that is missing. If Vision
/// fails, or finds nothing, this tries pictures of its own to tell a missing
/// model (`visionNotReady`) from a picture Vision can't do (`visionFailed`)
/// and from one without words.
struct PreparedRecognizer: TextRecognizing {
    /// The caller has just had them prepared. Then it is worth a try even if
    /// that couldn't be noted down.
    let isSure: Bool

    func recognizeText(in image: CGImage) throws -> [RecognizedBlock] {
        guard isSure || Self.note != nil else { throw VisualDocumentError.visionNotReady }
        let blocks = Result { try VisionTextRecognizer().recognizeText(in: image) }
        if case .success(let blocks) = blocks, !blocks.isEmpty { return blocks }
        guard Self.stillWorks else { throw VisualDocumentError.visionNotReady }
        return try blocks.get()
    }

    /// Everything that worked when it was prepared. Asked once at most.
    private static let stillWorks = (note?.scripts ?? [0]).allSatisfy(works)
    private static let note = Note.current()

    // MARK: - Samples

    /// One for each writing Vision knows. Several have models of their own,
    /// which macOS only prepares once it meets such words.
    ///
    /// Inside the jail, Chinese, Japanese, Korean and Thai don't work today:
    /// Vision then has to ask macOS where its cache folder is. Such a picture
    /// ends as `visionFailed`.
    static let samples = [
        "Harbour lantern", "港口的灯笼指引渡轮", "港のランタンが船を導く", "항구의 등불이 배를 이끈다",
        "Маяк светит в гавани", "فوانيس الميناء", "โคมไฟที่ท่าเรือ", "बंदरगाह की लालटेन",
    ]

    /// Finding nothing means it doesn't work, however it ended.
    private static func works(_ sample: Int) -> Bool {
        guard samples.indices.contains(sample), let sheet = try? PagePicture.sheet(width: 800, height: 400) else { return false }
        sheet.textPosition = CGPoint(x: 80, y: 180)
        let font = CTFontCreateUIFontForLanguage(.system, 60, nil)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
            string: samples[sample], attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font as Any])), sheet)
        guard let image = sheet.makeImage() else { return false }
        return (try? VisionTextRecognizer().recognizeText(in: image).isEmpty) == false
    }

    // MARK: - Preparing

    /// Closes the jail itself, once the housekeeping is done.
    static func prepare(waits: Bool) throws {
        guard let folder, let program = ReaderJail.program else { throw VisualDocumentError.visionNotReady }
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try alone(in: shared, waits: waits) {
            tidy(shared)
            // Another macOS can't use what this one had here.
            let before = Note.current()
            let programs = programs(in: folder) ?? []
            if before == nil { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(Set(programs + [program]).sorted().joined(separator: "\n").utf8).write(to: folder.appendingPathComponent(owners))
            guard ReaderJail.close(canWrite: true) else { throw VisualDocumentError.helperFailed }

            var working = samples.indices.filter(works)
            if let before, !Set(before.scripts).isSubset(of: working) {
                // It worked before, so something in there may be broken.
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("Library"))
                working = samples.indices.filter(works)
            }
            guard working.first == 0 else { throw VisualDocumentError.helperFailed }
            try Note(scripts: working).save()
        }
    }

    /// One at a time on this Mac. `contextctl` may be started again for each
    /// request, and many at once keep each other from ever finishing. The
    /// lock goes with its process, however that ends. Whoever waits in line
    /// leaves with its caller, or tools that are long gone would fill it.
    static func alone(in folder: URL, waits: Bool, _ work: () throws -> Void) throws {
        let lock = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw VisualDocumentError.visionNotReady }
        defer { close(lock) }
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard waits, getppid() != 1 else { throw VisualDocumentError.visionNotReady }
            usleep(100_000)
        }
        try work()
    }

    // MARK: - Where the models are

    /// Vision keeps one set of models for each folder, and only the program
    /// that prepared a set can use it. Two versions of this helper in one
    /// folder, such as the installed one and one being tested, would take it
    /// from each other every time. So each version has a folder of its own,
    /// named after the program's bytes.
    static let shared = URL(fileURLWithPath: getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? "/var/empty")
        .appendingPathComponent("Library/Caches/context-reader")
    static let folder = ReaderJail.program.flatMap(name).map(shared.appendingPathComponent)
    /// Where the programs are that prepared here, a line for each.
    static let owners = "programs"

    /// Nil if the program can't be read.
    static func name(ofFolderFor program: String) -> String? {
        guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: program), options: .mappedIfSafe) else { return nil }
        return SHA256.hash(data: bytes).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func programs(in folder: URL) -> [String]? {
        (try? String(contentsOf: folder.appendingPathComponent(owners), encoding: .utf8))?.split(separator: "\n").map(String.init)
    }

    /// Vision asks for the person's cache folder. Must come before any other
    /// call that might ask where that is.
    static func moveIn() {
        if let folder { setenv("CFFIXED_USER_HOME", folder.path, 1) }
    }

    /// Only while nobody prepares: folders of versions that are gone, parts
    /// macOS left when it was stopped, and what versions that shared one
    /// folder left. Those may still be in use on this Mac for a while.
    static func tidy(_ shared: URL) {
        let files = FileManager.default
        for folder in (try? files.contentsOfDirectory(at: shared, includingPropertiesForKeys: nil)) ?? [] {
            guard let programs = programs(in: folder) else { continue }
            if !programs.contains(where: { name(ofFolderFor: $0) == folder.lastPathComponent }) {
                try? files.removeItem(at: folder)
            } else if let all = files.enumerator(at: folder, includingPropertiesForKeys: nil) {
                for case let item as URL in all where item.lastPathComponent.contains(".tmp.") && item.pathExtension == "bundle" {
                    all.skipDescendants()
                    try? files.removeItem(at: item)
                }
            }
        }
        let old = shared.appendingPathComponent("ready")
        if let date = try? files.attributesOfItem(atPath: old.path)[.modificationDate] as? Date, date.timeIntervalSinceNow < -7 * 86_400 {
            try? files.removeItem(at: shared.appendingPathComponent("com.apple.e5rt.e5bundlecache"))
            try? files.removeItem(at: old)
        }
    }

    /// What was prepared, and on which macOS: it starts over after an update.
    private struct Note: Codable {
        var system = Note.system
        /// Places in `samples`.
        var scripts: [Int]

        private static let file = PreparedRecognizer.folder?.appendingPathComponent("ready")

        static func current() -> Note? {
            guard let file, let data = try? Data(contentsOf: file), let note = try? JSONDecoder().decode(Note.self, from: data),
                  note.system == system else { return nil }
            return note
        }

        /// Without it every picture would ask for this again, which is slow
        /// but not wrong.
        func save() throws {
            guard let file = Self.file else { return }
            try? JSONEncoder().encode(self).write(to: file)
        }

        private static let system: String = {
            var size = 0
            sysctlbyname("kern.osversion", nil, &size, nil, 0)
            var build = [CChar](repeating: 0, count: size + 1)
            sysctlbyname("kern.osversion", &build, &size, nil, 0)
            return String(decoding: build.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        }()
    }
}
