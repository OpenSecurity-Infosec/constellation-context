import AppKit
import Testing

/// With the display asleep, window animations never end and use up the
/// system's threads, which once stopped a whole test run. See QuietWindows.m.
@Test func windowAnimationsAreOffWhileTesting() {
    #expect(UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["NSAutomaticWindowAnimationsEnabled"] as? Bool == false)
}

/// The tests run on a desktop someone is using: no window may show on it, take
/// a click or take the keyboard.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["CONTEXT_SHOW_TEST_WINDOWS"] != "1"))
func windowsStayOffTheDesktopWhileTesting() {
    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.alphaValue = 1
    window.makeKeyAndOrderFront(nil)
    #expect(window.isVisible)
    #expect(window.alphaValue == 0)
    #expect(window.ignoresMouseEvents)
    #expect(window.isKeyWindow)
    #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier)
}
