import ContextDomain

extension DocumentRegistry {
    /// Every reader Context has. The app, `contextctl` and the MCP server all
    /// use this one, so they read a file the same way.
    ///
    /// Add a reader as one line of its own: `.adding(PDFReader())`.
    public static let context = DocumentRegistry.standard
        .adding(ImageReader())
        .adding(PDFReader())
        .adding(WordReader())
        .adding(SQLiteReader())
        .adding(CSVReader())
}
