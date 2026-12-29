#!/usr/bin/env python3
"""The part of verify-show-note.sh that runs on the test Mac.

Makes the copied sources into another app (own bundle id, link scheme, vault,
settings, clipboard, no hotkeys, no Keychain), adds a probe that writes down
what the window shows, and then drives the real `contextctl mcp`.

Every change to the copy must match, or nothing is built: a source that moved
on can't quietly leave the test using the person's own data.
"""
import base64
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

if len(sys.argv) < 2 or not re.fullmatch(r"[0-9a-f]{8}", sys.argv[1]):
    sys.exit("Use Scripts/verify-show-note.sh")
ID = sys.argv[1]
HOME = Path.home()
BASE = HOME / f"t3-offload/verify-show-note-{ID}"
if Path.cwd().resolve() != BASE.resolve():
    sys.exit("Use Scripts/verify-show-note.sh")
SRC, RUN = BASE / "src", BASE / "run"
VAULT, SUPPORT, FAKE_HOME = RUN / "vault", RUN / "support", RUN / "home"
SCHEME = f"context-c3-{ID}"
BUNDLE = f"app.constellation.ContextC3Test.{ID}"
EXE = "ContextC3Test"  # never "Context": run-app.sh and the CI look for that name
APP = RUN / f"{EXE}.app"
CTL = APP / "Contents/Helpers/contextctl"
STATE, ORDER = RUN / "state.json", RUN / "order.json"
LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/"
              "LaunchServices.framework/Support/lsregister")
REAL = [HOME / "Context", HOME / "Library/Application Support/ConstellationContext"]

PROBE = r'''
import AppKit
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault

@_silgen_name("sandbox_init")
private func sandboxInit(_ profile: UnsafePointer<CChar>, _ flags: UInt64, _ error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32

/// Only in the copy that verify-show-note.py builds.
@MainActor enum ShowNoteProbe {
    static let run = "@RUN@"
    static var urls: [String] = []
    static var done = 0
    static var activity: NSObjectProtocol?
    static var received = 0
    static var finished = 0
    static var uptime: Int { Int(ProcessInfo.processInfo.systemUptime * 1000) }
    static var undoWasAvailable = false
    static var buttons: [Int: CGRect] = [:]
    static var clicked = 0
    static var handled = 0
    static var simulatedPane: Int?
    static var samples = [0, 0]
    static var lastSample: Int?
    static var largestGap = 0

    // Drive the actual control in this panel only. The panel's hosting
    // view is flipped; AppKit expects mouse locations in window space.
    static func click(_ index: Int, on panel: NSPanel?) {
        guard let panel, panel.isVisible, let view = panel.contentView,
              let rect = buttons[index], !rect.isEmpty else { return }
        let point = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        for kind in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return }
            panel.sendEvent(event)
        }
        clicked = done
    }

    /// Before anything else: the person's own files, the clipboard and the
    /// network are out of reach, or the app ends here.
    static func lockDown() {
        let profile = """
        (version 1)
        (allow default)
        (deny network* (remote ip))
        (deny mach-lookup (global-name "com.apple.pasteboard.1"))
        (deny file-read* file-write* (subpath "@HOME@/Context")
          (subpath "@HOME@/Library/Application Support/ConstellationContext")
          (subpath "@HOME@/.config/opencode"))
        """
        guard sandboxInit(profile, 0, nil) == 0 else { exit(90) }
        let places = [ContextSettings.fileURL, BaseVault.defaultRoot, IndexStore.defaultDatabaseURL(),
                      URL(fileURLWithPath: ContextSettings.shared.baseVaultPath ?? "/")]
        guard places.allSatisfy({ $0.path.hasPrefix(run + "/") }),
              LinkedVaultRegistry.standard != nil,
              Bundle.main.bundleIdentifier == "@BUNDLE@", URLScheme.scheme == "@SCHEME@",
              !ContextSettings.shared.clipboardHistory else { exit(91) }
    }

    static func start(_ app: ContextAppDelegate) {
        // A locked desktop may put the disposable app's polling timer to
        // sleep. Keep the probe responsive without preventing system sleep.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                          reason: "Receive isolated editor test commands")
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { obey(app); write(app) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func obey(_ app: ContextAppDelegate) {
        guard let main = app.main,
              let data = try? Data(contentsOf: URL(fileURLWithPath: run + "/order.json")),
              let order = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let number = order["number"] as? Int, number > done else { return }
        done = number
        received = uptime
        defer { finished = uptime }
        switch order["do"] as? String {
        case "simulatePane": simulatedPane = order["pane"] as? Int
        case "hide": main.window.orderOut(nil)
        case "flush": main.flushNow()
        case "prompt": main.prompt.open()
        case "closePrompt": main.prompt.close()
        case "undoSaved":
            let held = main.editor.view?.heldPage
            undoWasAvailable = held?.savedBy != nil
            held?.undoSaved()
        case "open": click(0, on: main.pageRequests.panel)
        case "answer": click(order["choice"] as? Int ?? -1, on: main.pageRequests.panel)
        case "select":
            if let page = main.editor.view, let words = order["text"] as? String {
                let range = (page.string as NSString).range(of: words, options: .backwards)
                if range.location != NSNotFound { page.setSelectedRange(range) }
            }
        case "hand", "plan", "drafts":
            let id = switch order["do"] as? String {
            case "plan": "note.handPlan"
            case "drafts": "note.handDrafts"
            default: "note.handLine"
            }
            if let item = main.noteMenuItems(for: .menuBar).first(where: { $0.accessibilityIdentifier() == id }),
               let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        case "escape", "next":
            let escape = order["do"] as? String == "escape"
            if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: main.window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: escape ? 53 : 124) {
                _ = main.walkthrough?.takes(key)
            }
        case "caret": ContextTextView.active?.setSelectedRange(NSRange(location: order["at"] as? Int ?? 0, length: 0))
        case "type":
            // To this window only, by the way a key press takes in it.
            for letter in (order["text"] as? String ?? "").map(String.init) {
                guard let key = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: main.window.windowNumber, context: nil, characters: letter,
                    charactersIgnoringModifiers: letter, isARepeat: false, keyCode: 7) else { continue }
                main.window.sendEvent(key)
            }
        case "quit": DispatchQueue.main.async { NSApp.terminate(nil) }
        default: break
        }
    }

    private static func write(_ app: ContextAppDelegate) {
        var state: [String: Any] = [
            "received": received, "finished": finished, "uptime": uptime,
            "pid": Int(ProcessInfo.processInfo.processIdentifier), "urls": urls, "done": done, "clicked": clicked, "handled": handled,
            "active": NSApp.isActive, "ready": app.main != nil, "dialog": NSApp.modalWindow != nil,
        ]
        if let main = app.main {
            func path(_ id: UUID?) -> String {
                id.flatMap { main.workspace.store(for: main.pad).fileURL(id: $0) }
                    .flatMap { main.workspace.vault.relativePath(of: $0) } ?? ""
            }
            state["note"] = path(main.noteID)
            state["newest"] = path(main.workspace.store(for: main.pad).newestNote?.id)
            state["visible"] = main.window.isVisible
            state["key"] = main.window.isKeyWindow
            state["handoff"] = main.handoffNotice
            state["offered"] = main.pageRequests.panel?.isVisible == true
            state["panelKey"] = main.pageRequests.panel?.isKeyWindow == true
            state["promptFocus"] = main.window.firstResponder === main.prompt.field
            if let root = main.hosting?.rootView {
                state["maker"] = root.maker
                state["opener"] = root.opener
                state["request"] = root.request
            }
            if let model = main.walkthrough?.model {
                state["step"] = model.progress
                state["samples"] = samples
                state["largestGap"] = largestGap
                state["lastSample"] = lastSample
                state["matches"] = model.references.count
                state["badges"] = model.contents.indices.map { model.badges(for: $0) }
                state["speech"] = model.speechStatus
                state["measured"] = model.layout.panes.count == model.contents.count && !model.layout.controls.isEmpty
                state["loaded"] = model.isReady && model.contents.allSatisfy { if case .words? = $0 { true } else { false } }
            }
            if let page = main.editor.view {
                state["pending"] = page.heldPage?.waiting?.changes ?? 0
                state["savedBy"] = page.heldPage?.savedBy
                state["undoWasAvailable"] = undoWasAvailable
                state["said"] = page.heldPage?.said
                state["hidden"] = page.collapsedHeader
                state["links"] = page.sourcesRow?.buttons.filter { $0.isEnabled && $0.window === main.window }.compactMap { $0.link.path } ?? []
                state["scroll"] = page.enclosingScrollView?.contentView.bounds.origin.y
                state["text"] = page.string
                state["focus"] = page.window === main.window && main.window.firstResponder === page
                state["caret"] = [page.selectedRange().location, page.selectedRange().length]
                state["length"] = (page.string as NSString).length
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: state) else { return }
        try? data.write(to: URL(fileURLWithPath: run + "/state.json"), options: .atomic)
    }
}
'''


def sh(*args, **more):
    return subprocess.run([str(a) for a in args], capture_output=True, text=True, **more)


def swap(name, old, new, count=1):
    file = SRC / name
    text = file.read_text()
    if text.count(old) != count:
        sys.exit(f"{name} has changed: {old!r} is there {text.count(old)} times, not {count}. Nothing was built.")
    file.write_text(text.replace(old, new))


def set_apart():
    """Turns the copied sources into the test app."""
    swap("Sources/ContextDomain/URLScheme.swift", 'scheme = "context"', f'scheme = "{SCHEME}"')
    swap("Apps/Context/ContextHotKeys.swift", "        action = onFire\n        uninstall()",
         "        if signature != 0 { return }\n        action = onFire\n        uninstall()")
    swap("Sources/ContextVault/LinkedVaults.swift",
         "    public func secret(for account: String) -> String? {\n        let query",
         "    public func secret(for account: String) -> String? {\n        if service != \"\" { return nil }\n        let query")
    swap("Sources/ContextVault/LinkedVaults.swift",
         "    public func setSecret(_ value: String?, for account: String) throws {\n        let base",
         "    public func setSecret(_ value: String?, for account: String) throws {\n"
         "        if service != \"\" { throw VaultError.unavailable(\"test\") }\n        let base")
    main = "Apps/Context/ContextAppMain.swift"
    # A locked desktop has no key app. Only for the simulated test, use
    # synthetic pane hits and never read the system pointer or microphone.
    tour = "Apps/Context/Walkthrough/WalkthroughPresenter.swift"
    presenter = (SRC / tour).read_text()
    start = presenter.index("        guard model.isPointing(during: id) else { return }")
    end = presenter.index("\n    }", start)
    swap(tour, presenter[start:end],
         "        guard model.isPointing(during: id) else { return }\n"
         "        guard let pane = ShowNoteProbe.simulatedPane, ShowNoteProbe.samples.indices.contains(pane) else { return }\n"
         "        let now = Int(ProcessInfo.processInfo.systemUptime * 1000)\n"
         "        ShowNoteProbe.samples[pane] += 1\n"
         "        if let last = ShowNoteProbe.lastSample { ShowNoteProbe.largestGap = max(ShowNoteProbe.largestGap, now - last) }\n"
         "        ShowNoteProbe.lastSample = now\n"
         "        model.observe(pane: pane, at: now, during: id)")
    swap(tour, "window.isVisible && window.isKeyWindow &&\n            NSApp.isActive && window.attachedSheet",
         "window.isVisible && (ShowNoteProbe.simulatedPane != nil || (window.isKeyWindow && NSApp.isActive)) && window.attachedSheet")
    swap(main, "    private var main: ContextWindowController?", "    var main: ContextWindowController?")
    # Measure SwiftUI's laid-out button frames. Leave the actions untouched.
    for identifier, index in [("page.dismiss", "-1"), (r"page.choice.\(i)", "i")]:
        marker = f'.accessibilityIdentifier("{identifier}")'
        measure = '.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ShowNoteProbe.buttons[' + index + '] = $0 }'
        swap("Apps/Context/PageRequests.swift", marker, marker + measure)
    swap("Apps/Context/PageRequests.swift", "            self.panel = nil\n",
         "            self.panel = nil\n            ShowNoteProbe.handled = ShowNoteProbe.done\n            ShowNoteProbe.buttons.removeAll()\n")
    swap("Apps/Context/ContextWindowController.swift", "private var hosting: NSHostingView<ContextEditorRoot>?", "var hosting: NSHostingView<ContextEditorRoot>?")
    swap(main, "    static func main() {\n", "    static func main() {\n        ShowNoteProbe.lockDown()\n")
    swap(main, "        app.delegate = delegate\n", "        app.delegate = delegate\n        ShowNoteProbe.start(delegate)\n")
    swap(main, "        guard URLScheme.parse(url) != nil else { return }\n",
         "        guard URLScheme.parse(url) != nil else { return }\n        ShowNoteProbe.urls.append(url.absoluteString)\n")
    swap(main, "        ReaderWarmUp.start()\n", "")
    probe = PROBE.replace("@RUN@", str(RUN)).replace("@HOME@", str(HOME)).replace("@BUNDLE@", BUNDLE).replace("@SCHEME@", SCHEME)
    (SRC / "Apps/Context/ShowNoteProbe.swift").write_text(probe)

    # Everywhere the app looks for the person's folders or clipboard.
    support = f'URL(fileURLWithPath: "{SUPPORT}", isDirectory: true)'
    swaps = [
        (r"\b(?:FileManager\.default|files)\s*\.urls\(for: \.applicationSupportDirectory, in: \.userDomainMask\)", f"[{support}]"),
        (r"\bURL\.applicationSupportDirectory\b", support),
        (r"\bFileManager\.default\.homeDirectoryForCurrentUser\b", f'URL(fileURLWithPath: "{FAKE_HOME}", isDirectory: true)'),
        (r"\bNSPasteboard\.general\b", f'NSPasteboard(name: NSPasteboard.Name("{BUNDLE}"))'),
    ]
    left = re.compile(r"applicationSupportDirectory|homeDirectoryForCurrentUser|NSHomeDirectory|homeDirectory\(|NSPasteboard\.general"
                      r"|SecItem(?!CopyMatching\(query|Delete\(base|Add\(add)|NSSearchPathForDirectories")
    for file in [*SRC.glob("Sources/**/*.swift"), *SRC.glob("Apps/**/*.swift")]:
        old = new = file.read_text()
        for pattern, value in swaps:
            new = re.sub(pattern, lambda _: value, new)
        if new != old:
            file.write_text(new)
        for line in new.splitlines():
            if left.search(line.split("//")[0]):
                sys.exit(f"{file.relative_to(SRC)} still reaches the person's own data: {line.strip()}. Nothing was built.")


def build():
    for product in ("Context", "contextctl", "context-reader"):
        print(f"building {product}", flush=True)
        done = sh("swift", "build", "-j", "4", "--product", product, cwd=SRC)
        if done.returncode:
            print((done.stdout + done.stderr)[-6000:])
            sys.exit("The test app did not build.")
    binary = SRC / ".build/debug"
    for folder in ("MacOS", "Helpers", "Resources"):
        (APP / "Contents" / folder).mkdir(parents=True)
    shutil.copy(binary / "Context", APP / "Contents/MacOS" / EXE)
    shutil.copy(binary / "contextctl", CTL)
    reader = CTL.with_name("context-reader")
    shutil.copy(binary / "context-reader", reader)
    registration = json.loads((SRC / "Apps/Context/Resources/ServitorTools.json").read_text())
    if registration["command"] != "/Applications/Context.app/Contents/Helpers/contextctl" or registration["args"] != ["mcp"]:
        sys.exit("Unexpected helper registration. Nothing was launched.")
    registration.update(command=str(CTL), args=["--vault", str(VAULT), "mcp"])
    (APP / "Contents/Resources/ServitorTools.json").write_text(json.dumps(registration))
    info = plistlib.loads((SRC / "Apps/Context/Info.plist").read_bytes())
    info |= dict.fromkeys(("CFBundleExecutable", "CFBundleName", "CFBundleDisplayName"), EXE)
    info |= {"CFBundleIdentifier": BUNDLE, "CFBundleURLTypes": [{"CFBundleURLName": EXE, "CFBundleURLSchemes": [SCHEME]}]}
    (APP / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    for part in (CTL, reader, APP):
        subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(part)], check=True, capture_output=True)


def handler(scheme):
    """The app macOS opens a scheme with. Only asks."""
    return sh("osascript", "-l", "JavaScript", "-e",
              'ObjC.import("AppKit"); const u = $.NSWorkspace.sharedWorkspace.URLForApplicationToOpenURL('
              f'$.NSURL.URLWithString("{scheme}://open")); u.isNil() ? "" : ObjC.unwrap(u.path)').stdout.strip()


def pids():
    """The test app's processes, by the full path of its program."""
    out = sh("ps", "-axo", "pid=,comm=").stdout
    want = str(APP / "Contents/MacOS" / EXE)
    return [int(line.split(None, 1)[0]) for line in out.splitlines() if line.split(None, 1)[1:] == [want]]


def stamp():
    """Names, sizes and times in the person's own folders. Never what is in the files."""
    return sorted((str(p), p.lstat().st_size, p.lstat().st_mtime_ns)
                  for root in REAL if root.exists() for p in [root, *root.rglob("*")])


def locked():
    return bool(re.search(r"CGSSessionScreenIsLocked</key>\s*<true/>", sh("ioreg", "-n", "Root", "-d1", "-a").stdout))


def ci_busy():
    try:
        os.kill(int((HOME / "Library/Caches/context-ci/run.lock").read_text()), 0)
        return True
    except (OSError, ValueError):
        return False


def tool(name, *, client="show-note-check", **arguments):
    """One call in a new `contextctl mcp`, as an AI's app makes it."""
    lines = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": client, "version": "1"}}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": name, "arguments": arguments}},
    ]
    done = sh(CTL, "--vault", VAULT, "mcp", input="".join(json.dumps(line) + "\n" for line in lines), timeout=120)
    for line in done.stdout.splitlines():
        reply = json.loads(line)
        if reply.get("id") == 2:
            return reply.get("result") or {"isError": True, "content": reply.get("error")}
    return {"isError": True, "content": f"no answer ({done.returncode}) {done.stderr[-400:]}"}


def state():
    try:
        return json.loads(STATE.read_text())
    except (OSError, ValueError):
        return {}


def wait(test, seconds=60):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        now = state()
        if now and test(now):
            time.sleep(0.5)  # whatever would still move the caret has done so
            return state()
        time.sleep(0.1)
    return state()


orders = 0
unacknowledged = False


def order(what, **more):
    global orders, unacknowledged
    before = state().get("uptime")
    started = time.monotonic()
    orders += 1
    part = RUN / "order.part"
    part.write_text(json.dumps({"number": orders, "do": what, **more}))
    part.rename(ORDER)
    now = wait(lambda s: s.get("done", 0) >= orders and s.get("finished", 0) >= s.get("received", 0), 20)
    elapsed = round(time.monotonic() - started, 2)
    acknowledged = now.get("done") == orders and now.get("finished", 0) >= now.get("received", 0)
    if what in ("type", "undoSaved") or not acknowledged or elapsed > 2:
        print("order timing:", {"command": what, "expected": orders, "acknowledged": now.get("done"),
                                "seconds": elapsed, "previousMs": before,
                                **{k: now.get(k) for k in ("received", "finished", "uptime")}}, flush=True)
    if not acknowledged and what != "quit":
        unacknowledged = True
        sys.exit(f"The editor did not acknowledge order {orders} ({what}).")
    if what in ("open", "answer"):
        # A subsequent request may already have its own panel.
        handled = now.get("clicked") == orders and now.get("handled") == orders
        check(f"{what}: the panel handled the mouse click", handled, now)
        if not handled:
            sys.exit("The panel did not handle the click.")
    return now


failed = []
unknown = []


def check(name, ok, seen=""):
    print(("ok    " if ok else "FAIL  ") + name + ("" if ok else f"   saw: {seen}"), flush=True)
    if not ok:
        failed.append(name)


def keyboard(name, now, is_locked):
    """Which app has the keyboard. A locked screen gives it to nobody."""
    ok = now.get("active") is True and now.get("key") is True
    if is_locked and not ok:
        print(f"?     {name}: screen locked (active {now.get('active')}, key window {now.get('key')})", flush=True)
        unknown.append(name)
    else:
        check(name, ok, {k: now.get(k) for k in ("active", "key")})


def on_note(when, now, path, body, count):
    check(f"{when}: the note asked for is on the page", now.get("note") == path and now.get("text") == body, now)
    check(f"{when}: the window is there, with no dialog", now.get("visible") is True and now.get("dialog") is False, now)
    check(f"{when}: the text has the cursor", now.get("focus") is True, now)
    check(f"{when}: the insertion point is at the end", now.get("caret") == [len(body.encode("utf-16-le")) // 2, 0], now.get("caret"))
    check(f"{when}: the link arrived once", len(now.get("urls", [])) == count, now.get("urls"))


def notes():
    return {str(p.relative_to(VAULT)): p.read_bytes() for p in VAULT.glob("Scratch/*.md")}


def make(text, key):
    reply = tool("create_note", text=text, key=key)
    if reply.get("isError"):
        sys.exit(f"create_note failed: {reply}")
    return reply["structuredContent"]


def shown(reply):
    return reply.get("isError") is not True and reply.get("structuredContent") == {"shown": True}


def confirmed(reply, is_locked):
    if is_locked and reply.get("isError") and "could not confirm" in str(reply.get("content")):
        print("?     the locked Mac could not confirm the key window")
        unknown.append("confirmed editor focus")
        return
    check("show_note confirms editor focus", shown(reply), reply)


def verify():
    is_locked = locked()
    print(f"screen locked: {is_locked}")
    check("the test link opens only the test app", handler(SCHEME) == str(APP), handler(SCHEME))

    print("\n-- Context closed")
    first_text = "# Closed target\n\nMade while Context was closed. Größe 🧭"
    first = make(first_text, "closed-1")
    time.sleep(1.1)
    make("# Decoy\n\nNewer than the target.", "decoy-1")
    check("create_note made the note", first["created"] is True and first["path"] in notes(), first)
    check("its link is the test app's", first["open_url"].startswith(SCHEME + "://show?path="), first["open_url"])
    again = make(first_text, "closed-1")
    check("the same key gives the same note", again == {**first, "created": False}, again)
    check("create_note did not open the app", pids() == [])
    missing = tool("show_note", path="Scratch/never made.md")
    check("a note that isn't there is refused, and opens nothing", missing.get("isError") is True and pids() == [], missing)
    before = notes()
    reply = tool("show_note", path=first["path"], confirm=True)
    confirmed(reply, is_locked)
    now = wait(lambda s: s.get("note") == first["path"] and s.get("focus"))
    pid = now.get("pid")
    check("show_note started one app", pids() == [pid], pids())
    check("a newer note was there to be shown by mistake", now.get("newest") not in ("", first["path"]), now.get("newest"))
    on_note("closed", now, first["path"], page(first["path"]), 1)
    keyboard("closed: Context has the keyboard", now, is_locked)
    reply = tool("show_note", path=first["path"])
    now = wait(lambda s: len(s["urls"]) == 2)
    check("closed, again: shown", shown(reply), reply)
    on_note("closed, again", now, first["path"], page(first["path"]), 2)
    check("closed, again: the same app, and no note made or changed", pids() == [pid] and notes() == before, pids())

    print("\n-- Context running")
    second_text = "# Running target\n\nMade while Context was open."
    second = make(second_text, "running-1")
    again = make(second_text, "running-1")
    check("the same key gives the same note", second["created"] is True and again == {**second, "created": False}, again)
    time.sleep(1)
    check("create_note left the page alone", state().get("note") == first["path"], state())
    before = notes()
    reply = tool("show_note", path=second["path"], confirm=True)
    confirmed(reply, is_locked)
    now = wait(lambda s: s.get("note") == second["path"] and s.get("focus") and len(s["urls"]) == 3)
    on_note("running", now, second["path"], page(second["path"]), 3)
    keyboard("running: Context has the keyboard", now, is_locked)
    check("running: still the same app", pids() == [pid] and now.get("pid") == pid, pids())
    now = order("hide")
    check("the window was put away", now.get("visible") is False, now)
    reply = tool("show_note", path=second["path"])
    now = wait(lambda s: s["visible"] and len(s["urls"]) == 4)
    check("hidden, again: shown", shown(reply), reply)
    on_note("hidden, again", now, second["path"], page(second["path"]), 4)
    keyboard("hidden, again: Context has the keyboard", now, is_locked)
    check("hidden, again: the same app, and no note made or changed", pids() == [pid] and notes() == before, pids())

    print("\n-- Typing after it")
    page_text = page(second["path"])
    order("type", text="xyz")
    now = wait(lambda s: s.get("text") == page_text + "xyz", 10)
    check("keys go in at the end of the note", now.get("text") == page_text + "xyz", now)
    reply = tool("show_note", path=second["path"])
    now = wait(lambda s: len(s["urls"]) == 5)
    if now.get("offered"):
        check("recent input: waiting for a click with focus intact", now.get("focus") and not now.get("panelKey"), now)
        now = order("open")
    on_note("after typing, again", now, second["path"], page_text + "xyz", 5)
    saved = notes()
    check("what was typed is saved in that note only",
          saved == {**before, second["path"]: before[second["path"]] + b"xyz"}, sorted(saved))
    previous = order("caret", at=now.get("hidden", 0) + 3)
    tool("show_note", path=second["path"])
    now = wait(lambda s: len(s["urls"]) == 6)
    print(f"note  showing the open note again leaves a moved cursor at {now.get('caret')}")
    check("a moved cursor: still the note, with nothing changed", now.get("note") == second["path"] and notes() == saved, now)
    check("a moved cursor stays where it was", previous.get("caret") == now.get("caret"), now.get("caret"))
    reply = tool("show", title="Example", steps=[{"caption": "First", "panes": [{"path": first["path"]}]},
                                                  {"caption": "Second", "panes": [{"path": second["path"]}]}])
    check("walkthrough sent", reply.get("structuredContent", {}).get("sent") is True, reply)
    now = wait(lambda s: s.get("offered"), 8)
    check("walkthrough waits for Open with editor unchanged", now.get("offered") and "step" not in now and
          now.get("focus") and now.get("caret") == previous.get("caret"), now)
    order("open")
    now = wait(lambda s: s.get("step") == "1 of 2" and s.get("loaded"), 12)
    check("walkthrough first note loaded", now.get("step") == "1 of 2" and now.get("loaded"), now)
    order("next")
    now = wait(lambda s: s.get("step") == "2 of 2" and s.get("loaded"), 12)
    check("walkthrough second note loaded", now.get("step") == "2 of 2" and now.get("loaded"), now)
    now = order("escape")
    check("Escape restored note, scroll, selection and editor focus", "step" not in now and now.get("focus") and
          all(now.get(k) == previous.get(k) for k in ("note", "text", "scroll", "caret")) and notes() == saved, now)
    verify_delayed_access()
    if "--servitor" in sys.argv:
        verify_servitor(sys.argv[3])
    else:
        verify_page_exchange(second["path"], "xyz")


def verify_delayed_access():
    """Revoke permission in a separate saved note while Open is on screen."""
    print("\n-- Delayed note delivery")
    for confirm in (False, True):
        label = "confirmed delivery" if confirm else "named link"
        path = f"Scratch/Offer-{int(confirm)}.md"
        target = VAULT / path
        pack = "---\ntype: pack\nclient_data: true\nallowed_ais: [show-note-check]\n---\nExample\n"
        target.write_text(pack)
        before = order("prompt")
        reply = tool("show_note", path=path, confirm=confirm)
        now = wait(lambda s: s.get("offered"), 8)
        requested = reply.get("structuredContent", {}).get("waiting") if confirm else shown(reply)
        check(f"{label}: offered while the prompt keeps focus", requested and now.get("offered") and
              now.get("promptFocus") and not now.get("panelKey"), reply)
        if not now.get("offered"):
            order("closePrompt")
            return
        target.write_text(pack.replace("[show-note-check]", "[other]"))
        now = order("open")
        check(f"{label}: Open respects revoked access and leaves the prompt alone",
              not now.get("offered") and now.get("promptFocus") and not now.get("dialog") and
              all(now.get(k) == before.get(k) for k in ("note", "text", "scroll", "caret")), now)
        order("closePrompt")


def verify_servitor(checkout):
    """Replay the same voice turn through the actual tool desk in two processes."""
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]+", checkout):
        sys.exit("Use the name of a test checkout on cortex02.")
    project = HOME / "t3-offload" / checkout
    if project.resolve().parent != BASE.parent.resolve() or handler(SCHEME) != str(APP):
        sys.exit("The test checkout or URL handler is outside the test area.")
    print("\n-- Servitor voice turn through MCP")
    source = make("# Example network\n\nThe gateway for this test is in the lab.", "network-source")
    before = notes()
    quit_app()
    if pids():
        sys.exit("The test app is still running.")
    STATE.unlink(missing_ok=True)
    ORDER.unlink(missing_ok=True)
    env = dict(os.environ, TEST_DISPLAY_HOME=str(RUN), TEST_DISPLAY_SOURCE=source["path"],
               TEST_DISPLAY_TIME=str(time.time()))
    for count, label in enumerate(("cold", "running replay"), start=1):
        is_locked = locked()
        done = sh("swift", "test", "--skip-build", "--filter", "isolatedContextDisplay", cwd=project,
                  env=dict(env, TEST_DISPLAY_LOCKED=str(int(is_locked))), timeout=100)
        if done.returncode or "isolatedContextDisplay() passed" not in done.stdout + done.stderr:
            check(f"{label}: Servitor bridge test", False, (done.stdout + done.stderr)[-1800:])
            return
        after = notes()
        created = set(after) - set(before)
        check(f"{label}: exactly one saved write-up", len(created) == 1 and before.items() <= after.items())
        if len(created) != 1:
            return
        path = created.pop()
        now = wait(lambda s: len(s.get("urls", [])) == count and s.get("note") == path, 12)
        on_note(label, now, path, page(path), count)
        check(f"{label}: creator and original request on the page", now.get("maker") == "Servitor" and
              now.get("opener") == "Servitor" and now.get("request") == "Write up the Larkspur VPN and open it.", now)
        check(f"{label}: metadata collapsed, source button enabled", now.get("hidden", 0) > 0 and now.get("links") == [source["path"]], now)
        keyboard(f"{label}: Servitor opened the editor", now, is_locked)
        if count == 1:
            order("type", text="abc")
            wait(lambda s: s.get("text", "").endswith("abc"), 5)
            original = after[path]
        else:
            check("replay preserves the edit in the original file", after[path] == original + b"abc")

    verify_page_exchange(path, "gateway")
    verify_servitor_exchange(project, env, path)
    verify_pointing_exchange(project, env, path)
    print("\n-- Hand a checkbox to Servitor")
    task = make("# List\n\n- [ ] Find a venue", "task")["path"]
    tool("show_note", path=task)
    now = wait(lambda s: s.get("note") == task and s.get("focus"), 12)
    check("checkbox page is ready", now.get("note") == task, now)
    if now.get("note") != task:
        return
    order("caret", at=now["text"].index("venue"))
    order("hand")
    original = page(task)
    plan = make("# Review\n\n- [ ] Plan: Venue\n  - [ ] Capacity\n  - [ ] Price\n  - [ ] Access\n", "venue-plan")["path"]
    tool("show_note", path=plan)
    now = wait(lambda s: s.get("note") == plan and s.get("focus"), 12)
    check("plan page is ready", now.get("note") == plan, now)
    if now.get("note") != plan:
        return
    order("caret", at=now["text"].index("Venue"))
    order("plan")
    # Keep a real edit unsaved across the process launch, without changing
    # the production autosave interval or depending on a timing race.
    target = VAULT / plan
    original_mode = target.stat().st_mode & 0o777
    try:
        target.chmod(0o444)
        order("select", text="Price")
        order("type", text="Cost")
        edited = order("flush")
        blocked = tool("take", client="servitor", plan=True, key="unsaved-check")
        check("plan: separate client waits through a failed save",
              "[ ] Cost" in edited.get("text", "") and "[ ] Price" in page(plan) and
              blocked.get("isError") and "busy" in str(blocked.get("content")) and
              "stepText" not in blocked.get("structuredContent", {}))
    finally:
        target.chmod(original_mode)
    order("select", text="Cost")
    order("type", text="Price")
    settled = order("flush")
    check("plan: resumed saving without a claim", "[ ] Price" in page(plan) and page(plan) == settled.get("text"))
    quit_app()
    # A different voice turn, with the same identity on all four retries.
    env["TEST_DISPLAY_TIME"] = str(time.time())
    for level, result in [("reads", "refused"), ("suggests", "waiting"), ("writes", "saved"), ("writes", "finished")]:
        config = json.loads(settings.read_text())
        config["ais"] = {"known": {"servitor": {"may": level}}, "trustedEditsSaveRightAway": True}
        settings.write_text(json.dumps(config))
        if result == "saved":
            # Start watching before the final answer replaces the suggestion.
            STATE.unlink(missing_ok=True)
            ORDER.unlink(missing_ok=True)
            tool("show_note", path=task)
            now = wait(lambda s: s.get("note") == task and s.get("pending") == 1, 15)
            check("handoff: one suggestion on the unchanged page", now.get("pending") == 1 and
                  now.get("text") == original and now.get("focus"), now)
            if now.get("note") != task:
                return
            cursor = order("caret", at=now["text"].index("venue"))
        done = sh("swift", "test", "--skip-build", "--filter", "isolatedContextDisplay", cwd=project,
                  env=dict(env, TEST_HANDOFF_RESULT=result), timeout=100)
        check(f"handoff: {result}", done.returncode == 0 and "isolatedContextDisplay() passed" in done.stdout + done.stderr,
              (done.stdout + done.stderr)[-1400:])
        if result in ("refused", "waiting"):
            check(f"{result}: no saved edit", page(task) == original)
        else:
            check(f"{result}: one answer under the unchecked line", page(task).rstrip() == original.rstrip() + "\n  - Servitor: The old mill")
        if result == "saved":
            now = wait(lambda s: s.get("savedBy") and s.get("pending") == 0 and s.get("text") == page(task), 12)
            check("handoff: the saved answer replaces the suggestion without moving the cursor",
                  now.get("savedBy") == "Servitor" and now.get("pending") == 0 and now.get("text") == page(task) and
                  now.get("focus") and all(now.get(k) == cursor.get(k) for k in ("note", "caret", "scroll")), now)
    quit_app()

    print("\n-- Review the handed plan across fresh clients")
    STATE.unlink(missing_ok=True)
    ORDER.unlink(missing_ok=True)
    tool("show_note", path=plan)
    now = wait(lambda s: s.get("note") == plan and s.get("focus"), 20)
    check("plan: back in the editor", now.get("note") == plan and now.get("focus"), now)
    if now.get("note") != plan:
        return
    env["TEST_DISPLAY_TIME"] = str(time.time())
    first = "Servitor (working): Reviewed Capacity"
    with ThreadPoolExecutor(max_workers=1) as reviews:
        result = reviews.submit(sh, "swift", "test", "--skip-build", "--filter", "isolatedContextDisplay",
                                cwd=project, env=dict(env, TEST_PLAN_STEP="Capacity", TEST_EDIT_DURING_REVIEW="1"), timeout=100)
        taken = RUN / "capacity-taken"
        wait(lambda _: taken.exists() or result.done(), 30)
        in_progress = taken.exists() and not result.done() and first not in page(plan)
        check("plan: Capacity taken and awaiting its report", in_progress)
        if in_progress:
            order("select", text="Price")
            order("type", text="~~Price~~")
            edited = wait(lambda s: "[ ] ~~Price~~" in s.get("text", "") and s["text"] == page(plan), 10)
            saved = "[ ] ~~Price~~" in page(plan) and first not in page(plan) and not result.done()
            check("plan: crossed out and saved before Capacity finished", saved, edited)
            if saved:
                (RUN / "price-edited").touch(exist_ok=False)
        done = result.result(timeout=105)
        check("plan: same caller receives Access next", in_progress and done.returncode == 0 and
              "isolatedContextDisplay() passed" in done.stdout + done.stderr, (done.stdout + done.stderr)[-1400:])
    if not in_progress or done.returncode:
        return
    now = wait(lambda s: first in s.get("text", ""), 12)
    check("plan: incoming review preserves typing position", now.get("text", "").count(first) == 1 and
          now.get("focus") and all(now.get(k) == edited.get(k) for k in ("note", "caret", "scroll")), now)
    before = order("caret", at=now["text"].index("Venue"))
    now = order("plan")
    check("plan: menu resumed the review without moving the cursor",
          "Ready to continue" in now.get("handoff", "") and now.get("focus") and
          now.get("caret") == before.get("caret") and now.get("scroll") == before.get("scroll"), now)
    quit_app()
    env["TEST_DISPLAY_TIME"] = str(time.time())
    for step in ("Access", "end", "finished"):
        done = sh("swift", "test", "--skip-build", "--filter", "isolatedContextDisplay", cwd=project,
                  env=dict(env, TEST_PLAN_STEP=step), timeout=100)
        check(f"plan: {step}", done.returncode == 0 and "isolatedContextDisplay() passed" in done.stdout + done.stderr,
              (done.stdout + done.stderr)[-1400:])
    reviewed = page(plan)
    check("plan: crossed-out step skipped, exactly two reviews and one summary",
          "[ ] ~~Price~~" in reviewed and reviewed.count("Servitor (working):") == 2 and
          reviewed.count("Servitor: Review complete") == 1 and "[ ] Plan: Venue" in reviewed)
    verify_turn_undo(project, env)
    quit_app()
    verify_drafts(project, env)


def verify_drafts(project, env):
    print("\n-- Write a draft under a handed plan and pause before sending")
    task = make("# Party\n\n- [ ] Plan: Hall\n  - [ ] Draft: Welcome\n  - [ ] Send invitation\n", "draft-list")["path"]
    before = notes()
    STATE.unlink(missing_ok=True)
    ORDER.unlink(missing_ok=True)
    tool("show_note", path=task)
    now = wait(lambda s: s.get("note") == task and s.get("focus"), 20)
    check("drafts: open the plan", now.get("note") == task and now.get("focus"))
    if now.get("note") != task:
        return
    cursor = order("caret", at=now["text"].index("Hall"))
    offered = order("drafts")
    check("drafts: separate handoff", "Draft my handed plan" in offered.get("handoff", ""))
    for step in ("Welcome", "pause"):
        if step == "Welcome":
            env = dict(env, TEST_DISPLAY_TIME=str(time.time()))
        done = sh("swift", "test", "--skip-build", "--filter", "isolatedContextDisplay", cwd=project,
                  env=dict(env, TEST_DRAFT_STEP=step), timeout=100)
        check(f"drafts: {step}", done.returncode == 0 and "isolatedContextDisplay() passed" in done.stdout + done.stderr,
              (done.stdout + done.stderr)[-1400:])
    expected = before[task].decode().replace("Send invitation", "Send invitation\n  - Servitor (draft): Welcome to the hall.")
    now = wait(lambda s: s.get("text") == expected, 12)
    check("drafts: only one draft beneath the unchecked plan, including on disk",
          now.get("text") == expected and notes() == {**before, task: expected.encode()})
    check("drafts: editor preserved", now.get("focus") and all(now.get(k) == cursor.get(k) for k in ("note", "scroll", "caret")))


def verify_turn_undo(project, env):
    print("\n-- Undo a saved Servitor turn in the running editor")
    task = make("# Shared\n\n- [ ] Find a venue\nMy notes", "shared-task")["path"]
    original = page(task)
    STATE.unlink(missing_ok=True)
    ORDER.unlink(missing_ok=True)
    tool("show_note", path=task)
    now = wait(lambda s: s.get("note") == task and s.get("focus"), 20)
    check("undo: shared page open", now.get("note") == task and now.get("text") == original, now)
    if now.get("note") != task:
        return
    order("caret", at=original.index("venue"))
    order("hand")
    order("caret", at=len(original))
    done = sh("swift", "test", "--skip-build", "--filter", "isolatedContextDisplay", cwd=project,
              env=dict(env, TEST_DISPLAY_TIME=str(time.time()), TEST_HANDOFF_RESULT="saved"), timeout=100)
    check("undo: fresh saved turn", done.returncode == 0 and "isolatedContextDisplay() passed" in done.stdout + done.stderr,
          (done.stdout + done.stderr)[-1400:])
    answer = original.replace("\nMy notes", "\n  - Servitor: The old mill\nMy notes")
    now = wait(lambda s: s.get("savedBy") and s.get("text") == answer, 12)
    check("undo: answer arrived above the insertion point", now.get("savedBy") == "Servitor" and
          now.get("text") == answer and now.get("focus") and now.get("caret") == [len(answer), 0], now)
    if not now.get("savedBy"):
        return
    started = time.monotonic()
    later = " today"
    typed = order("type", text=later)
    check("undo: later typing kept Undo available", typed.get("text") == answer + later and
          typed.get("savedBy") == "Servitor" and typed.get("focus") and typed.get("caret") == [len(answer + later), 0],
          {k: typed.get(k) for k in ("done", "length", "savedBy", "focus", "caret")})
    now = order("undoSaved")
    print("undo timing:", {"seconds": round(time.monotonic() - started, 2),
                           "afterTypingMs": now["received"] - typed["finished"]})
    saved = page(task)
    check("undo: just the answer went away, including on disk", now.get("text") == saved == original + later and
          now.get("focus") and now.get("caret") == [len(original + later), 0] and now.get("undoWasAvailable") and
          not now.get("savedBy") and not now.get("said"),
          {**{k: now.get(k) for k in ("length", "focus", "caret", "undoWasAvailable", "savedBy", "said")},
           "diskMatchesEditor": now.get("text") == saved, "diskCorrect": saved == original + later,
           "seconds": round(time.monotonic() - started, 2)})


def verify_pointing_exchange(project, env, path):
    print("\n-- Preview one utterance with simulated hits and word intervals")
    previous, saved = state(), notes()
    with ThreadPoolExecutor(max_workers=1) as jobs:
        result = jobs.submit(sh, "swift", "test", "--skip-build", "--filter", "isolatedContextDisplay",
                             cwd=project, env=dict(env, TEST_POINT_PATH=path), timeout=100)
        now = wait(lambda s: s.get("offered") or result.done(), 20)
        check("pointing: Open offered before any sampling", now.get("offered") and not now.get("panelKey") and not now.get("speech"), now)
        if now.get("offered"):
            order("open")
            now = wait(lambda s: s.get("loaded") and s.get("measured"), 12)
            check("pointing: both panes ready", now.get("loaded") and now.get("measured"), now)
            order("simulatePane", pane=0)
            (RUN / "tour-open").touch(exist_ok=False)
            now = wait(lambda s: s.get("offered") or result.done(), 15)
            check("pointing: separate non-key consent", now.get("offered") and not now.get("panelKey") and
                  not now.get("speech") and now.get("badges") == [[], []], now)
            if now.get("offered"):
                order("answer", choice=0)
                now = wait(lambda s: s.get("speech") == "Listening…" or result.done(), 12)
                check("pointing: the approved stream began", now.get("speech") == "Listening…", now)
                if now.get("speech") == "Listening…":
                    started = time.monotonic()
                    (RUN / "first-hit").touch(exist_ok=False)
                    wait(lambda _: (RUN / "first-word").exists() or result.done(), 8)
                    first = time.monotonic()
                    order("simulatePane", pane=1)
                    (RUN / "second-hit").touch(exist_ok=False)
                    now = wait(lambda s: s.get("badges") == [["1"], ["2"]], 6)
                    evidence = {k: now.get(k) for k in ("speech", "samples", "largestGap", "lastSample", "uptime", "matches", "badges")}
                    evidence.update(firstWord=(RUN / "first-word").exists(), callerFinished=result.done(),
                                    firstSeconds=round(first - started, 2), seconds=round(time.monotonic() - started, 2))
                    print("pointing timing:", evidence)
                    check("pointing: numbered references in order", now.get("badges") == [["1"], ["2"]], evidence)
            order("escape")
            order("simulatePane")
        done = result.result(timeout=105)
        check("pointing: one-use caller", done.returncode == 0 and "isolatedContextDisplay() passed" in done.stdout + done.stderr,
              (done.stdout + done.stderr)[-1600:])
    now = state()
    check("pointing: unchanged editor after Escape", now.get("focus") and "step" not in now and notes() == saved and
          all(now.get(k) == previous.get(k) for k in ("note", "scroll", "caret", "text")), now)


def verify_servitor_exchange(project, env, path):
    """Drive the same choices through Servitor's desk and image decoder."""
    print("\n-- Page replies through Servitor")
    before, previous = notes(), state()
    is_locked = locked()
    keyboard("Servitor: keyboard before page exchange", previous, is_locked)
    with ThreadPoolExecutor(max_workers=1) as requests:
        result = requests.submit(sh, "swift", "test", "--skip-build", "--filter", "isolatedContextDisplay",
                                 cwd=project, env=dict(env, TEST_PAGE_PATH=path), timeout=100)
        for label, choice in [("answer", 1), ("share once", 0), ("decline", None)]:
            now = wait(lambda s: s.get("offered") or result.done(), 25)
            check(f"Servitor {label}: one non-key offer", now.get("offered") and not now.get("panelKey") and
                  not result.done() and now.get("focus") and now.get("caret") == previous.get("caret"))
            if not now.get("offered"):
                break
            keyboard(f"Servitor {label}: keyboard during offer", now, is_locked)
            keyboard(f"Servitor {label}: keyboard after choice", order("answer", choice=choice), is_locked)
        done = result.result(timeout=105)
        check("Servitor receives a choice, a picture with selected words, then no content on dismissal",
              done.returncode == 0 and "isolatedContextDisplay() passed" in done.stdout + done.stderr,
              (done.stdout + done.stderr)[-1600:])
    now = state()
    keyboard("Servitor: keyboard after page exchange", now, is_locked)
    check("Servitor exchange preserved the page", notes() == before and now.get("focus") and not now.get("offered") and
          all(now.get(k) == previous.get(k) for k in ("note", "scroll", "caret")))


def verify_page_exchange(path, selection):
    """The real named client waits for a choice in the disposable app."""
    print("\n-- One question and one view at a time")
    before = notes()
    previous = order("select", text=selection)
    is_locked = locked()
    keyboard("keyboard before page exchange", previous, is_locked)
    check("text selected for the page exchange", previous.get("caret", [0, 0])[1] == len(selection))
    with ThreadPoolExecutor(max_workers=1) as requests:
        def exchange(name, choice, **args):
            result = requests.submit(tool, name, **args)
            now = wait(lambda s: s.get("offered") or result.done(), 12)
            check(f"{name}: waits for a click and leaves the editor alone",
                  now.get("offered") and not now.get("panelKey") and not result.done() and now.get("focus") and
                  all(now.get(k) == previous.get(k) for k in ("note", "scroll", "caret")))
            if now.get("offered"):
                keyboard(f"{name}: keyboard during offer", now, is_locked)
                keyboard(f"{name}: keyboard after choice", order("answer", choice=choice), is_locked)
            return result.result(timeout=125)

        def no_page(reply):
            return (reply.get("isError") is True and not reply.get("structuredContent") and
                    reply.get("content") == [{"type": "text", "text": "No answer was shared."}])

        answer = exchange("ask", 1, path=path, question="Which source?", choices=["First", "Second"])
        check("ask: the named client receives the selected answer", answer.get("structuredContent") == {"choice": 1}
              and answer.get("content", [{}])[0].get("text") == "Second")
        denied = exchange("look", None)
        check("look: dismissing shares no selection, path or picture", no_page(denied))
        shared = exchange("look", 0)
        pictures = [block.get("data", "") for block in shared.get("content", []) if block.get("mimeType") == "image/png"]
        check("look: Share once returns the selected words and a PNG", shared.get("structuredContent") ==
              {"path": path, "selection": selection} and len(pictures) == 1 and
              base64.b64decode(pictures[0]).startswith(b"\x89PNG\r\n\x1a\n"))
        denied = exchange("look", None)
        check("look: the previous permission cannot be reused", no_page(denied))
    now = state()
    keyboard("keyboard after page exchange", now, is_locked)
    check("page exchange preserved note, selection, scroll and focus", notes() == before and now.get("focus") and
          not now.get("offered") and all(now.get(k) == previous.get(k) for k in ("note", "scroll", "caret")))


def page(path):
    """The editor retains file offsets, including any collapsed front matter."""
    return (VAULT / path).read_text()


def quit_app():
    if not unacknowledged and pids() and state():
        order("quit")
    end = time.monotonic() + 15
    while pids() and time.monotonic() < end:
        time.sleep(0.2)
    for pid in pids():
        os.kill(pid, signal.SIGKILL)


def put_away():
    """Everything macOS keeps for the test app goes, by its own bundle id."""
    quit_app()
    if APP.exists():
        sh(LSREGISTER, "-u", APP)
    sh("defaults", "delete", BUNDLE)
    shutil.rmtree(RUN, ignore_errors=True)
    for folder in ("Preferences", "Caches", "HTTPStorages", "Saved Application State", "WebKit"):
        for path in (HOME / "Library" / folder).glob(BUNDLE + "*"):
            shutil.rmtree(path) if path.is_dir() else path.unlink()


if "--clean" in sys.argv:
    put_away()
    shutil.rmtree(BASE)
    print(f"removed {BASE}")
    sys.exit(0)

put_away()
if ci_busy():
    print("The CI on this Mac is running. Try again when it is done.")
    sys.exit(75)
RUN.mkdir()
VAULT.mkdir()
FAKE_HOME.mkdir()
settings = SUPPORT / "ConstellationContext/settings.json"
settings.parent.mkdir(parents=True)
settings.write_text(json.dumps({"baseVaultPath": str(VAULT), "clipboardHistory": False, "showMenuBarExtra": False}))
set_apart()
build()
if ci_busy():
    print("The CI on this Mac has started. Try again when it is done.")
    put_away()
    sys.exit(75)
real, link = stamp(), handler("context")
try:
    subprocess.run([LSREGISTER, "-f", str(APP)], check=True)
    verify()
finally:
    put_away()
    check("the person's own Context folders are as they were", stamp() == real)
    check("context:// opens the same app as before", handler("context") == link, handler("context"))
    check("the test app is gone", pids() == [] and handler(SCHEME) == "", handler(SCHEME))
if failed:
    print(f"\n{len(failed)} failed")
    sys.exit(1)
if unknown:
    print(f"\nAll that could be checked passed; {len(unknown)} need an unlocked screen")
    sys.exit(2)
print("\nAll passed")
