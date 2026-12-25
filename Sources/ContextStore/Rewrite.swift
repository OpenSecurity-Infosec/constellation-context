import ContextVault
import CryptoKit
import Foundation

/// Puts a note's text in its file's place without losing what another program
/// saved a moment before.
///
/// The new text is written whole to a hidden file beside the note, and the two
/// change places in one step. What comes out is looked at: if it isn't the
/// version the text was made from, another program saved in between. Its text
/// is joined in, and round again. Then the note's place is looked at too: a
/// program that saves a whole new file right after us put its text over ours,
/// so the two are joined, and round again. Nothing that came out is deleted
/// until its words are in the note or in a copy.
///
/// After a crash in between, the hidden file is still there. No listing shows
/// it as a note, and the next store that opens the folder takes it up
/// (`NoteStore.takeUpDrafts`).
///
/// Nothing here relies on a lock, because other programs know of none. Between
/// two swaps the file can hold a text that lacks another program's last words:
/// whoever took those out is about to put them back, joined in. So a version
/// that turns up here says nothing about what it lacks. Only what it has or
/// changed counts, and a line of ours that it hasn't stays
/// (`NoteMerge.common`). That is the price, too: a line that another program
/// took out in the very moment of a save comes back.
///
/// What remains: a program that saves a whole new file after that last look and
/// never saw our text puts it over ours, as with any two programs; a note that
/// is open still has its text and the next look at the file finds the change.
/// A program that writes into the file itself, and not a new one
/// that it renames, and that opened it before the swap and writes after we
/// looked, writes into a file that is gone. On a volume that can't swap (some
/// network and USB disks) the new file simply replaces the old one, and a save
/// in the moment since the last look is written over.
struct Rewrite {
    enum Outcome {
        /// The file holds this text now, and these bytes. Its stamp is nil when
        /// it has changed again.
        case done(String, Data, FileStamp?)
        /// The file is gone.
        case missing
        /// Nothing was changed, or what was is safe in a copy; try again later.
        case failed
    }

    let url: URL
    /// The file as the text was made from it, and its text.
    let old: Data, base: String
    /// The person's tags that hide a note from AIs, for the joins.
    var hidden = HiddenFromAIs.onlyPrivate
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
        /// Joins a version of the file into the text, which is `text` as it
        /// was in the file by then. False when its lost words can't be kept.
        func join(_ theirs: String, _ data: Data) -> Bool {
            // It was made from the latest of those that it has all of.
            let start = Set(NoteMerge.split(base))
            let from = history.last { NoteMerge.holds(theirs, NoteMerge.split($0).filter { !start.contains($0) }) } ?? base
            // Or from before all of those, and then it never had what it lacks.
            let joined = NoteMerge.join(base: NoteMerge.common(from, with: theirs), mine: text, theirs: theirs, hidden: hidden, body: LineMerge.join)
            if !joined.lost.isEmpty, !keep(data, joined.lost) { return false }
            text = joined.text
            return true
        }
        for _ in 0..<50 {
            let full = Data(((old.starts(with: NoteStore.byteOrderMark) ? "\u{FEFF}" : "") + text).utf8)
            guard let draft = try? VaultFile.draft(
                full, for: url.deletingPathExtension().lastPathComponent, in: url.deletingLastPathComponent(),
                like: url, version: NoteStore.version(expected)
            ) else { return giveUp(.failed) }
            let written = FileStamp(of: draft), put = text
            func stamp() -> FileStamp? {
                FileStamp(of: url).flatMap { now in written.map(now.isSameText) == true ? now : nil }
            }
            var error = swap(draft, url)
            let isSwapped = error == 0
            if error == ENOTSUP || error == EINVAL { error = rename(draft.path, url.path) == 0 ? 0 : errno }
            guard error == 0 else {
                unlink(draft.path)
                return giveUp(error == ENOENT ? .missing : .failed)
            }
            if isSwapped {
                // Unreadable: it stays where it is, for the next start.
                guard let found = try? Data(contentsOf: draft) else { return giveUp(.done(text, full, stamp())) }
                if found == expected {
                    unlink(draft.path)
                } else {
                    guard let theirs = NoteStore.decode(found), !theirs.isEmpty else {
                        // Being written this moment: it goes back to where its writer
                        // has it.
                        Self.putBack(draft, found, over: full, at: url, swap: swap, keep: keep)
                        return giveUp(.failed)
                    }
                    out.append((draft, found))
                    guard join(theirs, found) else { return giveUp(.failed) }
                }
            }
            history.append(put)
            expected = full
            guard text.isSame(as: put) else { continue }
            func done(_ data: Data, _ stamp: FileStamp?) -> Outcome {
                out.forEach { unlink($0.draft.path) }
                return .done(text, data, stamp)
            }
            let now = FileStamp(of: url)
            if let stamp = stamp() { return done(full, stamp) }
            // Not our file any more: what is there?
            let data: Data
            do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return giveUp(.missing) } catch { return giveUp(.failed) }
            if data == full { return done(full, now) }
            guard let theirs = NoteStore.decode(data), !theirs.isEmpty, join(theirs, data) else { return giveUp(.failed) }
            if text.isSame(as: theirs) { return done(data, now) }
            expected = data
        }
        return giveUp(.failed)
    }

    /// Undoes a swap that took out a version nobody expected: `found`, which is
    /// in `draft` now, goes back to the place where `ours` is.
    ///
    /// In between another program may have put its text over ours. That is the
    /// latest then and has to be there in the end. What we hold becomes a copy,
    /// even if the latest has all its words: its writer may be about to take
    /// it back, as we are.
    static func putBack(
        _ draft: URL, _ found: Data, over ours: Data, at url: URL,
        swap: (URL, URL) -> Int32, keep: (_ other: Data, _ lost: [String]?) -> Bool
    ) {
        func isKept(_ data: Data) -> Bool {
            data.isEmpty || keep(data, NoteStore.decode(data).map { NoteMerge.split(LineEndings.plain($0)) })
        }
        var before = ours, back = found
        for _ in 0..<50 {
            guard swap(draft, url) == 0 else { break }
            // Unreadable: it stays where it is, for the next start.
            guard let out = try? Data(contentsOf: draft) else { return }
            if out == before {
                unlink(draft.path)
                return
            }
            guard isKept(back) else { return }
            (before, back) = (back, out)
        }
        // The file is gone, or never rests.
        if isKept(back) { unlink(draft.path) }
    }
}
