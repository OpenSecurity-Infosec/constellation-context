import CoreGraphics

/// How the height of a window is shared out inside the card of an ask, so that
/// all of it stays in the window: the answer scrolls sooner, then the picture
/// of the part goes, then a long question scrolls sooner. Pure arithmetic.
struct AskRooms: Equatable {
    /// The most the question and the answer take before they scroll.
    var field = PromptTextView.lineHeight * CGFloat(PromptTextView.maxLines)
    var answer: CGFloat = 220
    /// The picture of the part and what is said beside it.
    var showsPart = true

    static let line = PromptTextView.lineHeight
    /// Three lines. For more than so much of an answer nothing else gives way.
    static let leastAnswer: CGFloat = 72

    /// The card without the question and the part: the space round them, the
    /// line between them, and the row with Ask.
    static let frame: CGFloat = 13 + 21 + 1 + 23 + CtxMetrics.button.height + 21
    /// Over the part, and the least that it takes itself.
    static let overPart: CGFloat = 11, leastPart: CGFloat = 46
    /// The buttons under an answer, with the space over them.
    static let buttons: CGFloat = 12 + CtxMetrics.button.height
    /// What a reply adds without the part: the space round it, its buttons,
    /// and a line. With the part there is one more line.
    static let reply: CGFloat = 20 + 20 + 1 + 20 - 23 + buttons, partLine: CGFloat = 20 + 1
    /// "Drawn on the board."
    static let drawn: CGFloat = 12 + 16

    /// - Parameters:
    ///   - height: the most the card may take.
    ///   - part: what the part takes, with what was covered said in it.
    ///   - field: what the question would like.
    static func fitted(in height: CGFloat, part: CGFloat, field: CGFloat, hasReply: Bool, isDrawn: Bool = false) -> AskRooms {
        var rooms = AskRooms()
        /// Whole lines of a question, at least one.
        func lines(_ room: CGFloat) -> CGFloat { min(rooms.field, max(1, (room / line).rounded(.down)) * line) }
        guard hasReply else {
            rooms.field = lines(height - frame - overPart - part)
            return rooms
        }
        let spare = height - frame - reply - (isDrawn ? drawn : 0)
        let beside = spare - overPart - part - partLine - field
        if beside >= leastAnswer {
            rooms.answer = min(rooms.answer, beside)
            return rooms
        }
        rooms.showsPart = false
        rooms.field = lines(spare - leastAnswer)
        rooms.answer = min(rooms.answer, max(line, spare - min(field, rooms.field)))
        return rooms
    }
}
