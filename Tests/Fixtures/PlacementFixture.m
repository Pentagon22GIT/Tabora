#import <AppKit/AppKit.h>

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSRect screen = NSScreen.mainScreen.visibleFrame;
        CGFloat leftWidth = floor(screen.size.width * 0.58);
        NSRect left = NSMakeRect(NSMinX(screen), NSMinY(screen), leftWidth, NSHeight(screen));
        NSRect right = NSMakeRect(NSMaxX(left), NSMinY(screen), NSWidth(screen) - leftWidth, NSHeight(screen));
        NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
        NSUInteger frameOption = [arguments indexOfObject:@"--initial-left-frame"];
        if (frameOption != NSNotFound && frameOption + 1 < arguments.count) {
            left = NSRectFromString(arguments[frameOption + 1]);
        }
        if ([NSProcessInfo.processInfo.arguments containsObject:@"three"]) {
            CGFloat bottomHeight = floor(NSHeight(screen) / 2);
            right.origin.y += bottomHeight;
            right.size.height -= bottomHeight;
        }
        NSRect loose = NSMakeRect(NSMinX(screen) + 32, NSMinY(screen) + 32, 320, 310);
        NSArray<NSValue *> *frames = @[[NSValue valueWithRect:left], [NSValue valueWithRect:right],
                                       [NSValue valueWithRect:loose]];
        if ([NSProcessInfo.processInfo.arguments containsObject:@"four"]) {
            frames = [frames arrayByAddingObject:[NSValue valueWithRect:NSOffsetRect(loose, 60, 60)]];
        }
        BOOL candidateOnly = [NSProcessInfo.processInfo.arguments containsObject:@"candidate-only"];
        BOOL wideCandidate = candidateOnly && NSProcessInfo.processInfo.arguments.count >= 4;
        if (candidateOnly) {
            NSRect initial = wideCandidate ? NSRectFromString(NSProcessInfo.processInfo.arguments[2]) : left;
            frames = @[[NSValue valueWithRect:initial]];
        }
        NSMutableArray<NSWindow *> *windows = [NSMutableArray new];
        for (NSUInteger i = 0; i < frames.count; i++) {
            NSWindow *window = [[NSWindow alloc] initWithContentRect:loose
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                backing:NSBackingStoreBuffered defer:NO];
            if ([NSProcessInfo.processInfo.arguments containsObject:@"read-only"]) {
                window.styleMask &= ~NSWindowStyleMaskResizable;
            }
            window.tabbingMode = NSWindowTabbingModeDisallowed;
            window.title = [NSString stringWithFormat:@"Tabora placement fixture %lu", i];
            if (candidateOnly) window.title = @"Tabora external candidate fixture";
            BOOL overlap = [NSProcessInfo.processInfo.arguments containsObject:@"overlap"];
            if (overlap) window.title = @"Identical fixture";
            [window setFrame:overlap ? loose : frames[i].rectValue display:YES];
            if (i == 0 && [NSProcessInfo.processInfo.arguments containsObject:@"exchange-minimum"]) {
                window.minSize = NSMakeSize(ceil(NSWidth(screen) * 0.54), 100);
            }
            if (i == 1 && [NSProcessInfo.processInfo.arguments containsObject:@"wide-minimum"]) {
                window.minSize = NSMakeSize(ceil(NSWidth(screen) * 0.60), 100);
                [window setFrame:NSMakeRect(NSMinX(screen), NSMinY(screen), NSWidth(screen) * 0.75,
                                           NSHeight(screen) * 0.65) display:YES];
            }
            if (wideCandidate) {
                window.minSize = NSMakeSize([NSProcessInfo.processInfo.arguments[3] doubleValue], 160);
                if (NSProcessInfo.processInfo.arguments.count == 6) {
                    window.maxSize = NSMakeSize([NSProcessInfo.processInfo.arguments[4] doubleValue],
                                                [NSProcessInfo.processInfo.arguments[5] doubleValue]);
                }
            }
            if ([NSProcessInfo.processInfo.arguments containsObject:@"fixed-limits"]) {
                window.minSize = window.frame.size;
                window.maxSize = window.frame.size;
            } else if ([NSProcessInfo.processInfo.arguments containsObject:@"starts-at-minimum"]) {
                window.minSize = window.frame.size;
            }
            [window orderFront:nil];
            [windows addObject:window];
        }
        [windows.firstObject makeKeyAndOrderFront:nil];
        [app activateIgnoringOtherApps:YES];
        [app run];
    }
    return 0;
}
