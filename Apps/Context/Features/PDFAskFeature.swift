/// Asking about a PDF has nothing to install: the page goes along from "What
/// the AI reads" (`AIReadingPDF`), and a circled part of it with ⇧⌘A
/// (`circleAndAsk`).
enum PDFAskFeature: Feature {
    static func install(_ host: FeatureHost) {}
}
