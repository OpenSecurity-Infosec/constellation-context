#import <Foundation/Foundation.h>

/// Turns off the opening and closing animation of windows, for this test
/// process only and before any test runs. Nothing is written to disk.
///
/// While the display sleeps those animations never end, and each keeps one of
/// the 64 threads the system shares out. After about 60 windows nothing else
/// gets one, and a test that needs one (reading words in a picture) waits for ever.
__attribute__((constructor)) static void quietWindows(void) {
    @autoreleasepool {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSMutableDictionary *values = [([defaults volatileDomainForName:NSArgumentDomain] ?: @{}) mutableCopy];
        values[@"NSAutomaticWindowAnimationsEnabled"] = @NO;
        [defaults setVolatileDomain:values forName:NSArgumentDomain];
    }
}
