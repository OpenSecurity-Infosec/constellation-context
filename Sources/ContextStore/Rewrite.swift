import ContextVault
import CryptoKit
import Foundation

/// Puts a note's text in its file's place without losing what another program
/// saved a moment before.
///
/// The new text is written whole to a hidden file beside the note, and the two
/// change places in one step. What comes out is looked at: if it isn't the
/// version the text was made from, another program saved in between. Its text
/// is joined in, and round again. Nothing that came out is deleted until its
/// words are in the note or in a copy.
///
/// After a crash in between, the hidden file is still there. No listing shows
/// it as a note, and the next store that opens the folder takes it up
/// (`NoteStore.takeUpDrafts`).
///
/// What remains: a program that writes into the file itself, and not a new one
/// that it renames, and that opened it before the swap and writes after we
/// looked, writes into a file that is gone. On a volume that can't swap (some
/// network and USB disks) the new file simply replaces the old one, and a save
/// in the moment since the last look is written over.
struct Rewrite {
    enum Outcome {
        /// The file holds this text now. Its stamp is nil when it has changed again.
        case done(String, FileStamp?)
        /// The file is gone.
        case missing
        /// Nothing was changed, or what was is safe in a copy; try again later.
        case failed
    }

    let url: URL
    /// The file as the text was made from it, and its text.
    let old: Data, base: String
    var swap: @Sendable (URL, URL) -> Int32 = VaultFile.swap
    /// Keeps a version beside the note, given the words that would get lost.
    /// False when it couldn't.
    let keep: (_ other: Data, _ lost: [String]?) -> Bool

    func put(_ first: String) -> Outcome {
        var text = first, expected = old
        /// Versions that came out and aren't all in the file yet.
        var out: [(draft: URL, data: Data)] = []
        /// What the file held in turn, as far as we put it there.
        var history = [base]
        func giveUp(_ outcome: Outcome) -> Outcome {
            for one in out where keep(one.data, nil) { unlink(one.draft.path) }
            return outcome
        }
        for _ in 0..<50 {
            let full = Data(((old.starts(with: NoteStore.byteOrderMark) ? "\u{FEFF}" : "") + text).utf8)
            guard let draft = try? VaultFile.draft(
                full, for: url.deletingPathExtension().lastPathComponent, in: url.deletingLastPathComponent(),
                like: url, version: NoteStore.version(expected)
            ) else { return giveUp(.failed) }
            let written = FileStamp(of: draft)
            func stamp() -> FileStamp? {
                FileStamp(of: url).flatMap { now in written.map(now.isSameText) == true ? now : nil }
            }
            var error = swap(draft, url)
            if error == ENOTSUP || error == EINVAL {
                error = rename(draft.path, url.path) == 0 ? 0 : errno
                if error == 0 { return .done(text, stamp()) }
            }
            guard error == 0 else {
                unlink(draft.path)
                return giveUp(error == ENOENT ? .missing : .failed)
            }
            // Unreadable: it stays where it is, for the next start.
            guard let found = try? Data(contentsOf: draft) else { return giveUp(.done(text, stamp())) }
            if found == expected {
                ([draft] + out.map(\.draft)).forEach { unlink($0.path) }
                return .done(text, stamp())
            }
            guard let theirs = NoteStore.decode(found), !theirs.isEmpty else {
                // Being written this moment: it goes back to where its writer
                // has it. If that takes out yet another version, that is kept.
                if swap(draft, url) != 0 || (try? Data(contentsOf: draft)) == full || keep(found, nil) { unlink(draft.path) }
                return giveUp(.failed)
            }
            out.append((draft, found))
            // It was made from the latest of those that it has all of.
            let start = Set(NoteMerge.split(base))
            let from = history.last { NoteMerge.holds(theirs, NoteMerge.split($0).filter { !start.contains($0) }) } ?? base
            let joined = NoteMerge.join(base: from, mine: text, theirs: theirs, body: LineMerge.join)
            history.append(text)
            if !joined.lost.isEmpty, !keep(found, joined.lost) { return giveUp(.failed) }
            if joined.text.utf8.elementsEqual(text.utf8) {
                out.forEach { unlink($0.draft.path) }
                return .done(text, stamp())
            }
            (text, expected) = (joined.text, full)
        }
        return giveUp(.failed)
    }
}
