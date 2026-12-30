// Looping lights drawn by the system's compositor, so the app can sleep while they move.
#import "notch.h"
#import <QuartzCore/QuartzCore.h>

@interface NotchLights : NSView
@end
@implementation NotchLights
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (BOOL)isFlipped { return YES; }
@end

enum { LIGHTS = 15 };
static NotchLights *g_lights;
static float g_last[LIGHTS];

static void loop(CALayer *l, NSString *key, id from, id to, double seconds, bool back) {
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:key];
    a.fromValue = from;
    a.toValue = to;
    a.duration = back ? seconds / 2 : seconds;
    a.autoreverses = back;
    a.repeatCount = HUGE_VALF;
    if (back) a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    a.beginTime = 0.001; // A shared start, so redrawing a light never makes it jump.
    // The compositor's cost rises with this: about half a percent of a core per frame a second.
    float rate = back ? 12 : 24;
    a.preferredFrameRateRange = CAFrameRateRangeMake(rate, rate, rate);
    [l addAnimation:a forKey:key];
}

static CAShapeLayer *ring(CGFloat x, CGFloat y, CGFloat radius, CGFloat sweep, CGFloat width, CGFloat k, CGColorRef color) {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.bounds = CGRectMake(0, 0, 14 * k, 14 * k);
    l.position = CGPointMake(x, y);
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathAddArc(p, NULL, 7 * k, 7 * k, radius * k, 0, sweep, false);
    l.path = p;
    CGPathRelease(p);
    l.fillColor = NULL;
    l.strokeColor = color;
    l.lineWidth = width * k;
    l.lineCap = kCALineCapRound;
    l.contentsScale = 2;
    return l;
}

/// v: left, top, width, height of the body; y of the marks; accent r g b (0 to 1); lip (0 none,
/// 1 travels, 2 breathes); four marks (0 none, 1 spins, 2 pulses); how large the marks are; the zoom. All zero hides them.
void notch_lights(const float *v, size_t n) {
    if (n != LIGHTS || memcmp(v, g_last, sizeof g_last) == 0) return;
    NSWindow *win = notch_window();
    if (!win.contentView) return;
    memcpy(g_last, v, sizeof g_last);
    if (!g_lights) {
        g_lights = [[NotchLights alloc] initWithFrame:win.contentView.bounds];
        g_lights.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        g_lights.wantsLayer = YES;
    }
    if (g_lights.superview != win.contentView) [win.contentView addSubview:g_lights positioned:NSWindowAbove relativeTo:nil];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_lights.layer.sublayers = nil;
    CGColorRef accent = CGColorCreateSRGB(v[5], v[6], v[7], 1), amber = CGColorCreateSRGB(1, 0.714, 0.337, 1);
    CGFloat k = v[13], zoom = v[14];
    for (int i = 0; i < 4; i++) {
        CGFloat x = v[0] + (16 + 7 + i * 22) * k, y = v[4];
        if (v[9 + i] == 1) {
            CAShapeLayer *l = ring(x, y, 5, 1.9, 1.8, k, accent);
            [g_lights.layer addSublayer:l];
            loop(l, @"transform.rotation.z", @0, @(2 * M_PI), 2 * M_PI / 4.5, false);
        } else if (v[9 + i] == 2) {
            CAShapeLayer *l = ring(x, y, 5.8, 2 * M_PI, 1.4, k, amber);
            [g_lights.layer addSublayer:l];
            loop(l, @"opacity", @1, @0.1, 1.4, true);
        }
    }
    if (v[8] > 0) {
        CGFloat w = v[2] - 68 * zoom;
        CALayer *clip = [CALayer layer];
        clip.frame = CGRectMake(v[0] + 34 * zoom, v[1] + v[3] - 1.75 * zoom, w, 1.5 * zoom);
        clip.masksToBounds = YES;
        clip.cornerRadius = 0.75;
        [g_lights.layer addSublayer:clip];
        if (v[8] == 1) {
            CAGradientLayer *l = [CAGradientLayer layer];
            CGColorRef none = CGColorCreateCopyWithAlpha(accent, 0);
            l.colors = @[(__bridge id)none, (__bridge id)accent];
            CGColorRelease(none);
            l.startPoint = CGPointMake(0, 0.5);
            l.endPoint = CGPointMake(1, 0.5);
            l.frame = CGRectMake(-w * 0.42, 0, w * 0.42, 1.5 * zoom);
            [clip addSublayer:l];
            loop(l, @"position.x", @(-w * 0.21), @(w * 1.21), 2.6, false);
        } else {
            clip.backgroundColor = amber;
            loop(clip, @"opacity", @1, @0.25, 1.8, true);
        }
    }
    CGColorRelease(accent);
    CGColorRelease(amber);
    [CATransaction commit];
}
