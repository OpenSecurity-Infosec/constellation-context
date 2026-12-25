#import <AppKit/AppKit.h>
#import <objc/runtime.h>

/// Keeps the tests off the desktop of whoever runs them, for this test process
/// only and before any test runs. Nothing is written to disk.
///
/// - No window animations. While the display sleeps they never end, and each
///   keeps one of the 64 threads the system shares out. After about 60 windows
///   nothing else gets one, and a test that needs one (reading words in a
///   picture) waits for ever.
/// - Every window is fully transparent and lets clicks through. It is still a
///   real window: it lays out, draws and takes the events a test sends it.
/// - The keyboard stays with the app in use. Which window is the key window is
///   kept here, inside the process, so the tests can still ask.
///
/// `CONTEXT_SHOW_TEST_WINDOWS=1` shows the windows, to watch a test at work.
/// `CONTEXT_REPORT_OPEN_WINDOWS=<file>` writes down, at the end, each window a
/// test left open and where it was opened.

static __weak NSWindow *keptKey;

static void resign(void) {
    NSWindow *old = keptKey;
    keptKey = nil;
    [old resignKeyWindow];
}

static void makeKey(NSWindow *window) {
    if (window == keptKey || !window.canBecomeKeyWindow) return;
    resign();
    keptKey = window;
    [window becomeKeyWindow];
}

/// AppKit gives the keyboard to the next window in front. Here that would be
/// some other test's, so nobody has it until a window asks.
static void gone(NSWindow *window) {
    if (window == keptKey) resign();
}

static NSMapTable<NSWindow *, NSArray<NSString *> *> *opened;
static const char *reportPath;

static void reportOpenWindows(void) {
    FILE *file = fopen(reportPath, "w");
    if (!file) return;
    for (NSWindow *window in opened) {
        if (!window.isVisible) continue;
        fprintf(file, "OPEN %s \"%s\"\n", object_getClassName(window), window.title.UTF8String);
        for (NSString *frame in [opened objectForKey:window]) {
            if ([frame containsString:@"ContextApp"] || [frame containsString:@"Tests"]) fprintf(file, "    %s\n", frame.UTF8String);
        }
    }
    fclose(file);
}

static IMP replace(Class type, SEL name, id block) {
    Method method = class_getInstanceMethod(type, name);
    if (!method) { NSLog(@"QuietWindows: no %@", NSStringFromSelector(name)); abort(); }
    return method_setImplementation(method, imp_implementationWithBlock(block));
}

static void hideWindows(void) {
    Class window = NSWindow.class;

    static void (*setAlpha)(id, SEL, CGFloat);
    setAlpha = (void *)replace(window, @selector(setAlphaValue:), ^(NSWindow *w, CGFloat _) {
        setAlpha(w, @selector(setAlphaValue:), 0);
    });
    static id (*init)(id, SEL, NSRect, NSWindowStyleMask, NSBackingStoreType, BOOL);
    SEL initName = @selector(initWithContentRect:styleMask:backing:defer:);
    init = (void *)replace(window, initName, ^id(__unsafe_unretained NSWindow *w, NSRect r, NSWindowStyleMask s, NSBackingStoreType b, BOOL d) {
        NSWindow *made = init(w, initName, r, s, b, d);
        made.alphaValue = 0;
        made.ignoresMouseEvents = YES;
        if (opened) [opened setObject:NSThread.callStackSymbols forKey:made];
        return made;
    });

    replace(window, @selector(makeKeyWindow), ^(NSWindow *w) { makeKey(w); });
    replace(window, @selector(makeKeyAndOrderFront:), ^(NSWindow *w, id sender) {
        [w orderFront:sender];
        makeKey(w);
    });
    replace(window, @selector(isKeyWindow), ^BOOL(NSWindow *w) { return w == keptKey; });
    static void (*orderOut)(id, SEL, id);
    orderOut = (void *)replace(window, @selector(orderOut:), ^(NSWindow *w, id sender) {
        orderOut(w, @selector(orderOut:), sender);
        gone(w);
    });
    static void (*close)(id, SEL);
    close = (void *)replace(window, @selector(close), ^(NSWindow *w) {
        NSWindow *kept = w;
        close(kept, @selector(close));
        gone(kept);
    });

    replace(NSApplication.class, @selector(keyWindow), ^NSWindow *(id _) { return keptKey; });
    replace(NSApplication.class, @selector(activateIgnoringOtherApps:), ^(id _, BOOL __) {});
    replace(NSApplication.class, @selector(activate), ^(id _) {});
    // A panel that does not activate its app takes the keyboard another way:
    // becomeKeyWindow asks the window server for it, and the app in use stays in
    // front but gets no keys. A private name, so `replace` stops the run if a
    // later macOS drops it, rather than let the tests take the keyboard again.
    replace(NSApplication.class, NSSelectorFromString(@"_stealKeyFocusWithOptions:"), ^int(id _, unsigned int __) { return 0; });
}

__attribute__((constructor)) static void quietWindows(void) {
    @autoreleasepool {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSMutableDictionary *values = [([defaults volatileDomainForName:NSArgumentDomain] ?: @{}) mutableCopy];
        values[@"NSAutomaticWindowAnimationsEnabled"] = @NO;
        [defaults setVolatileDomain:values forName:NSArgumentDomain];
        reportPath = getenv("CONTEXT_REPORT_OPEN_WINDOWS");
        if (reportPath) {
            opened = [NSMapTable weakToStrongObjectsMapTable];
            atexit(reportOpenWindows);
        }
        if (![NSProcessInfo.processInfo.environment[@"CONTEXT_SHOW_TEST_WINDOWS"] isEqual:@"1"]) hideWindows();
    }
}
