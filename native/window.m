// The notch's window: finding it, the pointer over it, and how fast it draws.
#import "notch.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

// Blood redraws at 80 to 120 frames a second while anything moves, even one small spinner. It has no
// setting for that, so its display link is caught as it is made and slowed when only marks are moving.
static CADisplayLink *g_link;
static CFTimeInterval g_scrolled;

@implementation NSWindow (NotchPace)
- (CADisplayLink *)notch_displayLinkWithTarget:(id)target selector:(SEL)action {
    g_link = [self notch_displayLinkWithTarget:target selector:action]; // The original, once swapped.
    return g_link;
}
@end

/// Call once, before the window opens.
void notch_prepare(void) {
    method_exchangeImplementations(class_getInstanceMethod(NSWindow.class, @selector(displayLinkWithTarget:selector:)),
                                   class_getInstanceMethod(NSWindow.class, @selector(notch_displayLinkWithTarget:selector:)));
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel handler:^(NSEvent *e) {
        g_scrolled = CACurrentMediaTime();
        return e;
    }];
}

void notch_pace(uint32_t fast) {
    static uint32_t last = 2;
    if (CACurrentMediaTime() - g_scrolled < 0.6) fast = 1;
    if (!g_link || fast == last) return;
    last = fast;
    g_link.preferredFrameRateRange = fast ? CAFrameRateRangeMake(80, 120, 120) : CAFrameRateRangeMake(24, 24, 24);
}

NSWindow *notch_window(void) {
    NSWindow *win = nil;
    for (NSWindow *w in NSApp.windows) if (w.level == NSPopUpMenuWindowLevel && w.visible) win = w;
    return win;
}

/// Whether the pointer is really over the notch window.
int32_t notch_over(void) {
    NSWindow *win = notch_window();
    return win && NSPointInRect(NSEvent.mouseLocation, win.frame);
}
