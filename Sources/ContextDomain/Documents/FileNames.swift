import Foundation

/// The name a file goes by where it is a title or a row: in the Library's
/// header and list, in the finder and in a pack.
public enum FileNames {
    /// With its ending, as for a PDF, a table or code, but for a whiteboard:
    /// Context draws it as a page, and `.excalidraw` or Obsidian's
    /// `.excalidraw.md` is only how it is kept.
    public static func shown(_ name: String) -> String {
        guard let ending = boardEnding(of: name) else { return name }
        return String(name.dropLast(ending.count))
    }

    public static func isBoard(_ name: String) -> Bool { boardEnding(of: name) != nil }

    /// Nil for a file that is called nothing but the ending.
    private static func boardEnding(of name: String) -> String? {
        let lower = name.lowercased()
        return [".excalidraw.md", ".excalidraw"].first { lower.hasSuffix($0) && name.count > $0.count }
    }
}
