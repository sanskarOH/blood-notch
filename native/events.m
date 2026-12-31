// What macOS tells the app, in place of polling, and how that reaches the Blood half.
#import "notch.h"
#import <sys/socket.h>
#import <sys/un.h>

NSString *notch_socket;
static NSString *g_self;

// Sends one event to the app the way the hook helper does, so there is a single way in.
void notch_tell(NSString *kind, NSString *detail) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"kind": kind, @"detail": detail} options:0 error:nil];
    struct sockaddr_un at = { .sun_family = AF_UNIX };
    if (!json || strlcpy(at.sun_path, notch_socket.fileSystemRepresentation, sizeof at.sun_path) >= sizeof at.sun_path) return;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;
    if (connect(fd, (struct sockaddr *)&at, sizeof at) == 0) {
        NSMutableData *line = [json mutableCopy];
        [line appendBytes:"\n" length:1];
        (void)write(fd, line.bytes, line.length);
    }
    close(fd);
}

void notch_read_spotify(void) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:g_self];
    t.arguments = @[@"spotify"];
    [t launchAndReturnError:nil];
}

void notch_watch(const char *socket_path, const char *self_path) {
    notch_socket = @(socket_path);
    g_self = @(self_path);
    NSOperationQueue *q = NSOperationQueue.mainQueue;
    [NSDistributedNotificationCenter.defaultCenter addObserverForName:@"com.spotify.client.PlaybackStateChanged" object:nil queue:q
                                                           usingBlock:^(NSNotification *n) { notch_read_spotify(); }];
    NSNotificationCenter *apps = NSWorkspace.sharedWorkspace.notificationCenter;
    [apps addObserverForName:NSWorkspaceDidTerminateApplicationNotification object:nil queue:q usingBlock:^(NSNotification *n) {
        NSRunningApplication *a = n.userInfo[NSWorkspaceApplicationKey];
        if ([a.bundleIdentifier isEqualToString:@"com.spotify.client"]) notch_read_spotify();
    }];
    // The new app's window is not always in front yet when the event arrives.
    [apps addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:q usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ notch_look(false); });
    }];
    // Tabs and pages change without an event, so the same window is looked at again now and then.
    NSTimer *t = [NSTimer scheduledTimerWithTimeInterval:10 repeats:YES block:^(NSTimer *_) {
        // Nobody at the keyboard: the page has not been turned.
        if (CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType) < 12) notch_look(true);
    }];
    t.tolerance = 3;
    notch_read_spotify();
    notch_listen([notch_socket.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"playing.bmp"]);
    notch_look(true);
}
