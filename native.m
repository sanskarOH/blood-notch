// The parts macOS can do for the notch without waking it: looping lights drawn by the system's
// compositor, and events in place of polling. Called on the main thread only.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <libproc.h>
#import <EventKit/EventKit.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <objc/runtime.h>
#import <sys/socket.h>
#import <sys/un.h>

static NSString *g_socket, *g_self;
static CGWindowID g_seen;

// Sends one event to the app the way the hook helper does, so there is a single way in.
static void tell(NSString *kind, NSString *detail) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"kind": kind, @"detail": detail} options:0 error:nil];
    struct sockaddr_un at = { .sun_family = AF_UNIX };
    if (!json || strlcpy(at.sun_path, g_socket.fileSystemRepresentation, sizeof at.sun_path) >= sizeof at.sun_path) return;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;
    if (connect(fd, (struct sockaddr *)&at, sizeof at) == 0) {
        NSMutableData *line = [json mutableCopy];
        [line appendBytes:"\n" length:1];
        (void)write(fd, line.bytes, line.length);
    }
    close(fd);
}

static void read_track(void) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:g_self];
    t.arguments = @[@"spotify"];
    [t launchAndReturnError:nil];
}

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
    static int64_t last[3] = {-99, -99, -99};
    int64_t now[3] = {(int64_t)(r * 235 / top), (int64_t)(g * 235 / top), (int64_t)(b * 235 / top)};
    if (llabs(now[0] - last[0]) + llabs(now[1] - last[1]) + llabs(now[2] - last[2]) < 40) return;
    memcpy(last, now, sizeof last);
    tell(@"colour", [NSString stringWithFormat:@"%lld\n%lld\n%lld", now[0], now[1], now[2]]);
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

static void take_drops(void);

static void look(bool again) {
    if (!CGPreflightScreenCaptureAccess()) return;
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

void notch_watch(const char *socket_path, const char *self_path) {
    g_socket = @(socket_path);
    g_self = @(self_path);
    NSOperationQueue *q = NSOperationQueue.mainQueue;
    [NSDistributedNotificationCenter.defaultCenter addObserverForName:@"com.spotify.client.PlaybackStateChanged" object:nil queue:q
                                                           usingBlock:^(NSNotification *n) { read_track(); }];
    NSNotificationCenter *apps = NSWorkspace.sharedWorkspace.notificationCenter;
    [apps addObserverForName:NSWorkspaceDidTerminateApplicationNotification object:nil queue:q usingBlock:^(NSNotification *n) {
        NSRunningApplication *a = n.userInfo[NSWorkspaceApplicationKey];
        if ([a.bundleIdentifier isEqualToString:@"com.spotify.client"]) read_track();
    }];
    // The new app's window is not always in front yet when the event arrives.
    [apps addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:q usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ look(false); });
    }];
    // Tabs and pages change without an event, so the same window is looked at again now and then.
    NSTimer *t = [NSTimer scheduledTimerWithTimeInterval:10 repeats:YES block:^(NSTimer *_) {
        // Nobody at the keyboard: the page has not been turned.
        if (CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType) < 12) look(true);
    }];
    t.tolerance = 3;
    if (!CGPreflightScreenCaptureAccess()) CGRequestScreenCaptureAccess();
    read_track();
    look(true);
    take_drops();
}

// Today --------------------------------------------------------------------------------------------

/// The link when it is a Meet, Zoom or Teams one. Anyone can send an invitation, so nothing else opens.
static NSURL *meeting_link(NSString *text) {
    NSURL *u = [NSURL URLWithString:text];
    NSString *h = u.host.lowercaseString;
    if (![u.scheme.lowercaseString isEqualToString:@"https"] || !h || u.user) return nil;
    BOOL ok = [@[@"meet.google.com", @"zoom.us", @"teams.microsoft.com", @"teams.live.com"] containsObject:h] || [h hasSuffix:@".zoom.us"];
    return ok ? u : nil;
}

static NSString *link_in(EKEvent *e) {
    for (NSString *text in @[e.URL.absoluteString ?: @"", e.location ?: @"", e.notes ?: @""]) {
        NSDataDetector *d = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:nil];
        for (NSTextCheckingResult *r in [d matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
            if (meeting_link(r.URL.absoluteString)) return r.URL.absoluteString;
        }
    }
    return @"";
}

static NSString *battery(void) {
    NSString *out = @"0";
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    NSArray *all = info ? CFBridgingRelease(IOPSCopyPowerSourcesList(info)) : nil;
    for (id one in all) {
        NSDictionary *p = (__bridge NSDictionary *)IOPSGetPowerSourceDescription(info, (__bridge CFTypeRef)one);
        if (![p[@kIOPSTypeKey] isEqual:@kIOPSInternalBatteryType]) continue;
        out = [NSString stringWithFormat:@"%d%@", [p[@kIOPSCurrentCapacityKey] intValue],
               [p[@kIOPSPowerSourceStateKey] isEqual:@kIOPSACPowerValue] ? @"+" : @""];
    }
    if (info) CFRelease(info);
    return out;
}

static NSString *one_line(NSString *s) {
    return [[s componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@" "];
}

/// The organiser's address, or nothing when that is this user.
static NSString *organiser_of(EKEvent *e) {
    NSString *u = e.organizer.isCurrentUser ? nil : e.organizer.URL.absoluteString;
    return [u.lowercaseString hasPrefix:@"mailto:"] ? [u substringFromIndex:7].stringByRemovingPercentEncoding ?: @"" : @"";
}

/// The address Calendar gives an event. One date of a repeating meeting is named by its time.
static NSString *page_of(EKEvent *e) {
    NSString *when = @"";
    if (e.hasRecurrenceRules && e.occurrenceDate) {
        NSDateFormatter *f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
        f.dateFormat = @"yyyyMMdd'T'HHmmss'Z/'";
        when = [f stringFromDate:e.occurrenceDate];
    }
    NSString *id = [e.calendarItemIdentifier stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet characterSetWithCharactersInString:@"-0123456789ABCDEFabcdef"]];
    return [NSString stringWithFormat:@"ical://ekevent/%@%@?method=show&options=more", when, id];
}

static EKEventStore *g_store;
static dispatch_queue_t g_days;
static void read_day(EKEventStore *store);
static void refresh_day(void) { dispatch_async(g_days, ^{ read_day(g_store); }); }

// The app sleeps between events, so it is woken when a meeting is ten and two minutes away.
static void wake_in(double seconds) {
    static NSTimer *t;
    [t invalidate];
    t = seconds < 90000 ? [NSTimer scheduledTimerWithTimeInterval:seconds + 0.5 repeats:NO block:^(NSTimer *_) { refresh_day(); }] : nil;
}

static void read_day(EKEventStore *store) {
    double next = INFINITY;
    EKAuthorizationStatus a = [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent];
    NSMutableArray *out = [@[a == EKAuthorizationStatusFullAccess ? @"given" : a == EKAuthorizationStatusNotDetermined ? @"unknown" : @"refused", battery()] mutableCopy];
    if (a == EKAuthorizationStatusFullAccess) {
        NSDate *now = NSDate.date;
        NSDate *end = [NSCalendar.currentCalendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:[NSCalendar.currentCalendar startOfDayForDate:now] options:0];
        NSDateFormatter *f = [NSDateFormatter new];
        f.dateStyle = NSDateFormatterNoStyle;
        f.timeStyle = NSDateFormatterShortStyle;
        NSArray *events = [[store eventsMatchingPredicate:[store predicateForEventsWithStartDate:now endDate:end calendars:nil]]
                           sortedArrayUsingSelector:@selector(compareStartDateWithEvent:)];
        for (EKEvent *e in events) {
            if (e.allDay || e.status == EKEventStatusCanceled || e.endDate.timeIntervalSinceNow <= 0 || out.count >= 42) continue;
            BOOL declined = NO;
            for (EKParticipant *p in e.attendees) declined |= p.isCurrentUser && p.participantStatus == EKParticipantStatusDeclined;
            if (declined) continue;
            for (int before = 120; before <= 600; before += 480) {
                double left = e.startDate.timeIntervalSinceNow - before;
                if (left > 0) next = MIN(next, left);
            }
            [out addObject:[NSString stringWithFormat:@"%.0f\t%.0f\t%@ to %@\t%@\t%@\t%@\t%@\t%@", MAX(0, e.startDate.timeIntervalSinceNow), e.endDate.timeIntervalSinceNow,
                            one_line([f stringFromDate:e.startDate]), one_line([f stringFromDate:e.endDate]), link_in(e), one_line(e.title ?: @"Untitled"),
                            one_line([NSString stringWithFormat:@"%.0f %@", (e.occurrenceDate ?: e.startDate).timeIntervalSince1970, e.calendarItemExternalIdentifier ?: @""]),
                            one_line(organiser_of(e)), one_line(page_of(e))]];
        }
    }
    NSString *text = [out componentsJoinedByString:@"\n"];
    dispatch_async(dispatch_get_main_queue(), ^{ tell(@"day", text); wake_in(next); });
}

/// Reports the day. Only with `ask` may it put up the calendar question, or open Settings after a no.
void notch_day(uint32_t ask) {
    if (!g_store) {
        g_store = [EKEventStore new];
        g_days = dispatch_queue_create("day", DISPATCH_QUEUE_SERIAL);
        void (^again)(NSNotification *) = ^(NSNotification *n) { refresh_day(); };
        [NSNotificationCenter.defaultCenter addObserverForName:EKEventStoreChangedNotification object:g_store queue:nil usingBlock:again];
        [NSNotificationCenter.defaultCenter addObserverForName:NSCalendarDayChangedNotification object:nil queue:nil usingBlock:again];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:nil usingBlock:again];
    }
    EKAuthorizationStatus a = [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent];
    if (ask && a == EKAuthorizationStatusNotDetermined) {
        [g_store requestFullAccessToEventsWithCompletion:^(BOOL ok, NSError *e) { dispatch_async(g_days, ^{ [g_store reset]; read_day(g_store); }); }];
        return;
    }
    if (ask && a != EKAuthorizationStatusFullAccess)
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"]];
    refresh_day();
}

void notch_join(const char *link) {
    NSURL *u = meeting_link(@(link));
    if (u) [NSWorkspace.sharedWorkspace openURL:u];
}

void notch_page(const char *link) {
    NSURL *u = [NSURL URLWithString:@(link)];
    if ([u.scheme isEqualToString:@"ical"]) [NSWorkspace.sharedWorkspace openURL:u];
}

/// Opens a draft in the mail app. An invitation chose the address, so it may only be a plain one.
static NSURL *mail_link(NSString *to, NSString *about) {
    NSRange ok = [to rangeOfString:@"^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\z" options:NSRegularExpressionSearch];
    if (ok.location == NSNotFound) return nil;
    NSString *subject = [about stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
    NSString *addr = [to stringByReplacingOccurrencesOfString:@"%" withString:@"%25"];
    return [NSURL URLWithString:[NSString stringWithFormat:@"mailto:%@?subject=%@", addr, subject]];
}

void notch_mail(const char *to, const char *about) {
    NSURL *u = mail_link(@(to), @(about));
    if (u) [NSWorkspace.sharedWorkspace openURL:u];
}

// The shelf ----------------------------------------------------------------------------------------

static NSWindow *notch_window(void);

/// Lies over the notch to take dropped files. Clicks go through it.
@interface NotchDrop : NSView <NSDraggingSource>
@end

@implementation NotchDrop
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)d {
    // A file leaving the shelf crosses the notch too.
    if (d.draggingSource == self) return NSDragOperationNone;
    tell(@"drag", @"in");
    return NSDragOperationCopy;
}
- (void)draggingExited:(id<NSDraggingInfo>)d { tell(@"drag", @"out"); }
- (void)draggingEnded:(id<NSDraggingInfo>)d { tell(@"drag", @"out"); }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)d {
    NSMutableArray *paths = [NSMutableArray new];
    for (NSURL *u in [d.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}]) {
        NSNumber *dir = nil;
        [u getResourceValue:&dir forKey:NSURLIsDirectoryKey error:nil];
        NSString *p = u.path;
        if (p && [p rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location == NSNotFound)
            [paths addObject:dir.boolValue ? [p stringByAppendingString:@"/"] : p];
    }
    if (paths.count) tell(@"drop", [paths componentsJoinedByString:@"\n"]);
    return paths.count > 0;
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)s sourceOperationMaskForDraggingContext:(NSDraggingContext)c {
    return c == NSDraggingContextOutsideApplication ? NSDragOperationCopy | NSDragOperationLink | NSDragOperationGeneric : NSDragOperationNone;
}
- (void)draggingSession:(NSDraggingSession *)s endedAtPoint:(NSPoint)p operation:(NSDragOperation)o {
    // The drag swallowed the release, so Blood would think the button is still down.
    [NSApp postEvent:[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:[self.window convertPointFromScreen:p] modifierFlags:0
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:self.window.windowNumber context:nil
                                     eventNumber:0 clickCount:1 pressure:0] atStart:NO];
    tell(@"drag", @"done");
}
@end

static NotchDrop *g_drop;

/// Takes drops on the notch from now on.
static void take_drops(void) {
    NSView *v = notch_window().contentView;
    if (!v || g_drop.superview == v) return;
    if (!g_drop) {
        g_drop = [NotchDrop new];
        [g_drop registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
        g_drop.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    }
    g_drop.frame = v.bounds;
    [v addSubview:g_drop];
}

/// Starts dragging a file out from under the pointer, whose button is down.
void notch_drag(const char *path) {
    NSWindow *w = notch_window();
    NSURL *u = [NSURL fileURLWithPath:@(path)];
    if (!w || !g_drop || !u) { tell(@"drag", @"done"); return; }
    NSPoint at = w.mouseLocationOutsideOfEventStream;
    NSEvent *e = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged location:at modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:u];
    NSPoint p = [g_drop convertPoint:at fromView:nil];
    [item setDraggingFrame:NSMakeRect(p.x - 24, p.y - 24, 48, 48) contents:[NSWorkspace.sharedWorkspace iconForFile:u.path]];
    [g_drop beginDraggingSessionWithItems:@[item] event:e source:g_drop];
}

/// Opens a file, or shows it in Finder.
void notch_file(const char *path, uint32_t show) {
    NSURL *u = [NSURL fileURLWithPath:@(path)];
    if (show) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[u]];
    else [NSWorkspace.sharedWorkspace openURL:u];
}

// Pace ---------------------------------------------------------------------------------------------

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

static NSWindow *notch_window(void) {
    NSWindow *win = nil;
    for (NSWindow *w in NSApp.windows) if (w.level == NSPopUpMenuWindowLevel && w.visible) win = w;
    return win;
}

/// Whether the pointer is really over the notch window.
int32_t notch_over(void) {
    NSWindow *win = notch_window();
    return win && NSPointInRect(NSEvent.mouseLocation, win.frame);
}

// Lights -------------------------------------------------------------------------------------------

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

static CAShapeLayer *ring(CGFloat x, CGFloat y, CGFloat radius, CGFloat sweep, CGFloat width, CGColorRef color) {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.bounds = CGRectMake(0, 0, 14, 14);
    l.position = CGPointMake(x, y);
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathAddArc(p, NULL, 7, 7, radius, 0, sweep, false);
    l.path = p;
    CGPathRelease(p);
    l.fillColor = NULL;
    l.strokeColor = color;
    l.lineWidth = width;
    l.lineCap = kCALineCapRound;
    l.contentsScale = 2;
    return l;
}

/// v: left, top, width, height of the body; y of the marks; accent r g b (0 to 1); lip (0 none,
/// 1 travels, 2 breathes); four marks (0 none, 1 spins, 2 pulses); two spare. All zero hides them.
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
    for (int i = 0; i < 4; i++) {
        CGFloat x = v[0] + 16 + 7 + i * 22, y = v[4];
        if (v[9 + i] == 1) {
            CAShapeLayer *l = ring(x, y, 5, 1.9, 1.8, accent);
            [g_lights.layer addSublayer:l];
            loop(l, @"transform.rotation.z", @0, @(2 * M_PI), 2 * M_PI / 4.5, false);
        } else if (v[9 + i] == 2) {
            CAShapeLayer *l = ring(x, y, 5.8, 2 * M_PI, 1.4, amber);
            [g_lights.layer addSublayer:l];
            loop(l, @"opacity", @1, @0.1, 1.4, true);
        }
    }
    if (v[8] > 0) {
        CGFloat w = v[2] - 68;
        CALayer *clip = [CALayer layer];
        clip.frame = CGRectMake(v[0] + 34, v[1] + v[3] - 1.75, w, 1.5);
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
            l.frame = CGRectMake(-w * 0.42, 0, w * 0.42, 1.5);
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

// The session menu ---------------------------------------------------------------------------------

void notch_copy(const char *text) {
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:@(text) forType:NSPasteboardTypeString];
}

/// Asks a Claude Code process to finish. Does nothing unless `pid` is still this user's Claude Code
/// on the terminal the session had, since process numbers are used again. 1 when asked.
int32_t notch_end(int32_t pid, const char *tty) {
    struct proc_bsdinfo p;
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (pid <= 1 || proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &p, sizeof p) != sizeof p || p.pbi_uid != getuid()) return 0;
    char *on = p.e_tdev ? devname((dev_t)p.e_tdev, S_IFCHR) : NULL;
    if (!on || strcmp(on, tty) != 0 || proc_pidpath(pid, path, sizeof path) <= 0 || !strcasestr(path, "claude")) return 0;
    return kill(pid, SIGTERM) == 0;
}

// The hook helper ----------------------------------------------------------------------------------

/// The nearest ancestor with a terminal; its name, such as "ttys003", goes to `out`. 0 when none.
int32_t notch_terminal(uint8_t *out, size_t n) {
    pid_t pid = getpid();
    for (int i = 0; i < 12 && pid > 1; i++) {
        struct proc_bsdinfo p;
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &p, sizeof p) != sizeof p) return 0;
        if (p.e_tdev != 0 && p.e_tdev != (uint32_t)NODEV) {
            char *name = devname((dev_t)p.e_tdev, S_IFCHR);
            if (name && strncmp(name, "tty", 3) == 0) { strlcpy((char *)out, name, n); return pid; }
        }
        pid = (pid_t)p.pbi_ppid;
    }
    return 0;
}
