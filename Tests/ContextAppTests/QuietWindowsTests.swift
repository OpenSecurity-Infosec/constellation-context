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
func windowsStayOffTheDesktopWhileTesting() throws {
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
    // A panel can hold the keyboard while another app stays in front.
    #expect(try !thisProcessHasTheKeyboard())
}

/// Asks the window server, which is the only one that knows: AppKit says the
/// same whether or not the keyboard was really taken. Calls by name because
/// neither function is public to Swift.
private func thisProcessHasTheKeyboard() throws -> Bool {
    typealias KeyFocus = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<Int32>) -> Int32
    typealias Current = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>) -> Int32
    let skyLight = try #require(dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY))
    let services = try #require(dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY))
    let keyFocus = unsafeBitCast(try #require(dlsym(skyLight, "SLPSGetKeyFocusProcess")), to: KeyFocus.self)
    let current = unsafeBitCast(try #require(dlsym(services, "GetCurrentProcess")), to: Current.self)
    var holder = ProcessSerialNumber(), me = ProcessSerialNumber()
    var extra: Int32 = 0
    try #require(keyFocus(&holder, &extra) == 0)
    try #require(current(&me) == 0)
    return holder.highLongOfPSN == me.highLongOfPSN && holder.lowLongOfPSN == me.lowLongOfPSN
}
