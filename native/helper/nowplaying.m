// What is playing in any app, from macOS's Now Playing. Built on its own as Resources/playing.dylib and
// loaded into /usr/bin/perl by media.m: since macOS 15.4 only Apple's own programs may read Now Playing
// or send it commands, and perl is one of them. Not part of the app itself, so not in package.blood.
//   watch        writes a line of JSON each time what is playing changes, and exits with the app
//   send <n>     sends one command, such as 2 for play or pause
//   seek <ms>    moves within the song
//   mode <c> <m> sets shuffle (26) or repeat (25) to mode m: 1 off, 3 songs or all
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>
#import <crt_externs.h>
#import <dlfcn.h>

typedef void (*GetInfo)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*GetPid)(dispatch_queue_t, void (^)(int));

static void *g_mr;
static NSString *g_art_key = @"";
static uint64_t g_turn;

static void *mr(const char *name) { return g_mr ? dlsym(g_mr, name) : NULL; }

static NSString *key_of(NSData *d) {
    unsigned char sum[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, sum);
    NSMutableString *key = [NSMutableString new];
    for (int i = 0; i < 8; i++) [key appendFormat:@"%02x", sum[i]];
    return key;
}

// The cover as the small bitmap `notch.picture.read_bmp` reads. A web page chooses this picture, so it
// is decoded here and never in the app.
static bool fits(CGImageSourceRef source) {
    NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSNumber *w = p[(__bridge NSString *)kCGImagePropertyPixelWidth], *h = p[(__bridge NSString *)kCGImagePropertyPixelHeight];
    return [w isKindOfClass:NSNumber.class] && [h isKindOfClass:NSNumber.class] && w.integerValue > 0 && h.integerValue > 0
        && w.integerValue <= 4096 && h.integerValue <= 4096;
}

// Drawn at 32 bits, which is the least macOS draws into, then written out at 24 bits, top row first.
static NSString *bitmap_of(NSData *d) {
    enum { SIDE = 360, ROW = SIDE * 3 };
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
    // A small file can hold a huge picture, so its size is read before it is decoded.
    CGImageRef image = source && fits(source) ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
    if (source) CFRelease(source);
    if (!image) return nil;
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    uint8_t *px = calloc(SIDE * SIDE, 4);
    CGContextRef g = CGBitmapContextCreate(px, SIDE, SIDE, 8, SIDE * 4, rgb, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrderDefault);
    CGColorSpaceRelease(rgb);
    if (g) {
        CGContextSetInterpolationQuality(g, kCGInterpolationHigh);
        CGContextDrawImage(g, CGRectMake(0, 0, SIDE, SIDE), image);
        CGContextRelease(g);
    }
    CGImageRelease(image);
    if (!g) { free(px); return nil; }
    uint8_t head[54] = {'B', 'M'};
    uint32_t size = 54 + ROW * SIDE, start = 54, info = 40, w = SIDE, planes_bits = 1 | 24 << 16;
    int32_t h = -SIDE;
    memcpy(head + 2, &size, 4); memcpy(head + 10, &start, 4); memcpy(head + 14, &info, 4);
    memcpy(head + 18, &w, 4); memcpy(head + 22, &h, 4); memcpy(head + 26, &planes_bits, 4);
    NSMutableData *bmp = [NSMutableData dataWithBytes:head length:54];
    uint8_t row[ROW];
    for (int y = 0; y < SIDE; y++) {
        for (int x = 0; x < SIDE; x++) {
            const uint8_t *p = px + (y * SIDE + x) * 4;
            row[x * 3] = p[2]; row[x * 3 + 1] = p[1]; row[x * 3 + 2] = p[0];
        }
        [bmp appendBytes:row length:ROW];
    }
    free(px);
    return [bmp base64EncodedStringWithOptions:0];
}

static double number(id n) { return [n isKindOfClass:NSNumber.class] && isfinite([n doubleValue]) ? [n doubleValue] : 0; }
static NSString *text(id s) { return [s isKindOfClass:NSString.class] ? s : @""; }
// A page sets these, so they are kept to 100 days before they become whole milliseconds.
static uint64_t ms_from(double seconds) { return (uint64_t)(fmin(fmax(0, seconds), 8640000) * 1000); }

enum { REPEAT = 25, SHUFFLE = 26 };

// Now Playing's number for shuffle or repeat: 1 is off, 2 and 3 are ways of being on (albums or songs,
// one song or all). 0 means the app does not offer it.
static int mode_in(NSDictionary *options, NSString *key) {
    id m = [options isKindOfClass:NSDictionary.class] ? options[key] : nil;
    return [m isKindOfClass:NSNumber.class] && [m intValue] >= 1 && [m intValue] <= 3 ? [m intValue] : 0;
}

// Calls back once with the playing app's shuffle and repeat modes, read from the commands it offers.
// An app that never answers gets neither, after a second, so the report still goes out.
static void modes(void (^then)(int shuffle, int repeat)) {
    void *(*origin)(void) = mr("MRMediaRemoteGetLocalOrigin");
    void (*get)(void *, dispatch_queue_t, void (^)(CFArrayRef)) = mr("MRMediaRemoteGetSupportedCommandsForOrigin");
    int (*command)(void *) = mr("MRMediaRemoteCommandInfoGetCommand");
    Boolean (*enabled)(void *) = mr("MRMediaRemoteCommandInfoGetEnabled");
    CFDictionaryRef (*options)(void *) = mr("MRMediaRemoteCommandInfoCopyOptions");
    if (!origin || !get || !command || !enabled || !options) { then(0, 0); return; }
    __block BOOL called = NO;
    void (^once)(int, int) = ^(int shuffle, int repeat) { if (!called) { called = YES; then(shuffle, repeat); } };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ once(0, 0); });
    get(origin(), dispatch_get_main_queue(), ^(CFArrayRef list) {
        int shuffle = 0, repeat = 0;
        for (id info in (__bridge NSArray *)list) {
            void *i = (__bridge void *)info;
            if (!enabled(i)) continue;
            NSDictionary *o = CFBridgingRelease(options(i));
            if (command(i) == SHUFFLE) shuffle = mode_in(o, @"kMRMediaRemoteCommandInfoShuffleMode");
            if (command(i) == REPEAT) repeat = mode_in(o, @"kMRMediaRemoteCommandInfoRepeatMode");
        }
        once(shuffle, repeat);
    });
}

static void write_line(NSDictionary *out) {
    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:out options:0 error:nil] mutableCopy];
    [line appendBytes:"\n" length:1];
    // The app has gone.
    if (fwrite(line.bytes, 1, line.length, stdout) != line.length || fflush(stdout) != 0) exit(0);
}

static void report(void) {
    ((GetInfo)mr("MRMediaRemoteGetNowPlayingInfo"))(dispatch_get_main_queue(), ^(NSDictionary *info) {
        ((GetPid)mr("MRMediaRemoteGetNowPlayingApplicationPID"))(dispatch_get_main_queue(), ^(int pid) {
            NSRunningApplication *app = pid > 0 ? [NSRunningApplication runningApplicationWithProcessIdentifier:pid] : nil;
            double rate = number(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]);
            double at = number(info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]);
            // The time was right when the app said it, and has gone on since if it is playing.
            NSDate *said = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
            if ([said isKindOfClass:NSDate.class] && rate > 0) at += rate * fmax(0, -said.timeIntervalSinceNow);
            NSMutableDictionary *out = [@{
                @"title": text(info[@"kMRMediaRemoteNowPlayingInfoTitle"]), @"artist": text(info[@"kMRMediaRemoteNowPlayingInfoArtist"]),
                @"album": text(info[@"kMRMediaRemoteNowPlayingInfoAlbum"]), @"playing": @(rate > 0),
                @"at_ms": @(ms_from(at)), @"length_ms": @(ms_from(number(info[@"kMRMediaRemoteNowPlayingInfoDuration"]))),
                @"source": text(app.bundleIdentifier), @"app": text(app.localizedName), @"art_key": @"",
            } mutableCopy];
            NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
            if ([art isKindOfClass:NSData.class] && art.length > 0 && art.length < 8000000) {
                out[@"art_key"] = key_of(art);
                // Sent once for each cover; the app keeps the last one.
                if (![out[@"art_key"] isEqualToString:g_art_key]) {
                    NSString *bitmap = bitmap_of(art);
                    if (bitmap) { out[@"art"] = bitmap; g_art_key = out[@"art_key"]; } else out[@"art_key"] = @"";
                }
            }
            if (info.count == 0) { write_line(@{}); return; }
            modes(^(int shuffle, int repeat) {
                out[@"shuffle"] = @(shuffle);
                out[@"repeat"] = @(repeat);
                write_line(out);
            });
        });
    });
}

// A change comes as several notifications at once, and the info is complete only after the last.
static void soon(void) {
    uint64_t turn = ++g_turn;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (turn == g_turn) report(); });
}

static void watch(void) {
    pid_t app = getppid();
    if (app <= 1) exit(0);
    dispatch_source_t gone = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)app, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(gone, ^{ exit(0); });
    dispatch_resume(gone);
    void (*listen)(dispatch_queue_t) = mr("MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!listen) exit(1);
    listen(dispatch_get_main_queue());
    for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                             // Shuffle and repeat live in the commands an app offers, not in its info.
                             @"kMRMediaRemoteSupportedCommandsDidChangeNotification"])
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { soon(); }];
    report();
    CFRunLoopRun();
}

// Perl calls this with arguments of its own, which are not used: what to do is on perl's command line,
// after the script and this library's path.
void notch_playing(void) {
    @autoreleasepool {
        int argc = *_NSGetArgc();
        char **argv = *_NSGetArgv();
        g_mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (argc < 5 || !g_mr) exit(1);
        const char *what = argv[4];
        if (strcmp(what, "watch") == 0) watch();
        if (argc < 6) exit(1);
        long long n = strtoll(argv[5], NULL, 10);
        if (strcmp(what, "send") == 0 && n >= 0 && n <= 5) {
            Boolean (*send)(int, id) = mr("MRMediaRemoteSendCommand");
            if (send) send((int)n, nil);
        }
        if (strcmp(what, "mode") == 0 && (n == SHUFFLE || n == REPEAT) && argc >= 7) {
            long long m = strtoll(argv[6], NULL, 10);
            Boolean (*send)(int, id) = mr("MRMediaRemoteSendCommand");
            CFStringRef *key = mr(n == SHUFFLE ? "kMRMediaRemoteOptionShuffleMode" : "kMRMediaRemoteOptionRepeatMode");
            if (send && key && m >= 1 && m <= 3) send((int)n, @{(__bridge NSString *)*key: @(m)});
        }
        if (strcmp(what, "seek") == 0 && n >= 0) {
            void (*seek)(double) = mr("MRMediaRemoteSetElapsedTime");
            if (seek) seek(n / 1000.0);
        }
        // The command goes out on the run loop.
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
        exit(0);
    }
}
