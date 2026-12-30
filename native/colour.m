// The colour of the window in use, which the palette follows.
#import "notch.h"
#import <ScreenCaptureKit/ScreenCaptureKit.h>

static CGWindowID g_seen;
static bool g_on;
static int64_t g_last[3];

// The strongest colour of a 48 by 48 picture, which is never written down.
static void send_tint(CGImageRef img) {
    enum { N = 48 };
    static uint8_t px[N * N * 4];
    memset(px, 0, sizeof px);
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, N, N, 8, N * 4, rgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(rgb);
    if (!c) return;
    CGContextDrawImage(c, CGRectMake(0, 0, N, N), img);
    CGContextRelease(c);
    uint64_t sum[3] = {0}, total = 0;
    for (size_t i = 0; i < sizeof px; i += 28) {
        uint64_t hi = MAX(MAX(px[i], px[i + 1]), px[i + 2]), lo = MIN(MIN(px[i], px[i + 1]), px[i + 2]);
        uint64_t weight = (hi - lo) * (hi - lo) / 64 + 1;
        for (int k = 0; k < 3; k++) sum[k] += px[i + k] * weight;
        total += weight;
    }
    uint64_t r = sum[0] / total, g = sum[1] / total, b = sum[2] / total, top = MAX(MAX(MAX(r, g), b), 1);
    // Repainting for a difference nobody can see would cost more than the look did.
    int64_t now[3] = {(int64_t)(r * 235 / top), (int64_t)(g * 235 / top), (int64_t)(b * 235 / top)};
    if (llabs(now[0] - g_last[0]) + llabs(now[1] - g_last[1]) + llabs(now[2] - g_last[2]) < 40) return;
    memcpy(g_last, now, sizeof g_last);
    notch_tell(@"colour", [NSString stringWithFormat:@"%lld\n%lld\n%lld", now[0], now[1], now[2]]);
}

static CGWindowID front_window(void) {
    pid_t pid = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    NSArray *all = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, 0));
    for (NSDictionary *w in all) {
        NSDictionary *at = w[(id)kCGWindowBounds];
        if ([w[(id)kCGWindowOwnerPID] intValue] == pid && [w[(id)kCGWindowLayer] intValue] == 0
            && [at[@"Width"] doubleValue] > 200 && [at[@"Height"] doubleValue] > 150) return [w[(id)kCGWindowNumber] unsignedIntValue];
    }
    return 0;
}

void notch_look(bool again) {
    if (!g_on || !CGPreflightScreenCaptureAccess()) return;
    CGWindowID id = front_window();
    if (!id || (id == g_seen && !again)) return;
    g_seen = id;
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *all, NSError *e) {
        for (SCWindow *w in all.windows) {
            if (w.windowID != id) continue;
            SCStreamConfiguration *small = [SCStreamConfiguration new];
            small.width = 48;
            small.height = 48;
            small.preservesAspectRatio = NO;
            small.showsCursor = NO;
            [SCScreenshotManager captureImageWithFilter:[[SCContentFilter alloc] initWithDesktopIndependentWindow:w]
                                          configuration:small completionHandler:^(CGImageRef img, NSError *e2) {
                if (!img) return;
                CGImageRetain(img);
                dispatch_async(dispatch_get_main_queue(), ^{ send_tint(img); CGImageRelease(img); });
            }];
        }
    }];
}

/// `act`: 0 stops looking, 1 looks if it may, 2 also asks for Screen Recording, 3 changes nothing.
/// Returns whether macOS allows it.
int32_t notch_colour(uint32_t act) {
    if (act < 3) g_on = act > 0;
    if (act == 2 && !CGPreflightScreenCaptureAccess()) CGRequestScreenCaptureAccess();
    if (act == 1 || act == 2) {
        for (int k = 0; k < 3; k++) g_last[k] = -99;
        notch_look(true);
    }
    return CGPreflightScreenCaptureAccess();
}
