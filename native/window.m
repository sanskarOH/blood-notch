// The notch's window: finding it, the pointer over it, and how fast it draws.
#import "notch.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

// Blood redraws at 80 to 120 frames a second while anything moves, even one small spinner. It has no
// setting for that, so its display link is caught as it is made and slowed when only marks are moving.
// Fades and highlights need the full speed too, and those follow the pointer.
static CADisplayLink *g_link;
static CFTimeInterval g_touched;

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
    NSEventMask touch = NSEventMaskScrollWheel | NSEventMaskMouseMoved | NSEventMaskMouseEntered | NSEventMaskMouseExited
        | NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged | NSEventMaskRightMouseDown;
    [NSEvent addLocalMonitorForEventsMatchingMask:touch handler:^(NSEvent *e) {
        g_touched = CACurrentMediaTime();
        notch_pace(2); // Now, not after the next slow frame.
        return e;
    }];
}

/// 0 for marks on the closed notch, 1 for marks on the open panel, 2 for everything that moves far.
void notch_pace(uint32_t speed) {
    static uint32_t last = UINT32_MAX;
    if (CACurrentMediaTime() - g_touched < 0.6) speed = 2;
    if (!g_link || speed == last) return;
    last = speed;
    g_link.preferredFrameRateRange = speed == 2 ? CAFrameRateRangeMake(80, 120, 120) : speed == 1 ? CAFrameRateRangeMake(60, 60, 60) : CAFrameRateRangeMake(24, 24, 24);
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
