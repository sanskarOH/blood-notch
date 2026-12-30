// Today's meetings and the battery, and the links a meeting may open.
#import "notch.h"
#import <EventKit/EventKit.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>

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
    dispatch_async(dispatch_get_main_queue(), ^{ notch_tell(@"day", text); wake_in(next); });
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
