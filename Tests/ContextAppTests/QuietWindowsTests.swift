import Foundation
import Testing

/// With the display asleep, window animations never end and use up the
/// system's threads, which once stopped a whole test run. See QuietWindows.m.
@Test func windowAnimationsAreOffWhileTesting() {
    #expect(UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["NSAutomaticWindowAnimationsEnabled"] as? Bool == false)
}
