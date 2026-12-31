// What is playing in any app, and its buttons. The reading is done by helper/nowplaying.m, run in perl;
// this side starts it, saves the cover it sends, and passes the rest on as a `playing` event.
#import "notch.h"

// The same for every run: what to do goes after it, as arguments, and never into the script.
static NSString *const LOADER = @"use DynaLoader; my $l = DynaLoader::dl_load_file($ARGV[0], 0) or exit 1; "
    "my $f = DynaLoader::dl_find_symbol($l, 'notch_playing') or exit 1; DynaLoader::dl_install_xsub('main::run', $f); run();";

static NSString *g_cover;

static NSTask *helper(NSArray<NSString *> *args) {
    NSString *lib = [NSBundle.mainBundle pathForResource:@"playing" ofType:@"dylib"];
    if (!lib) return nil;
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/perl"];
    t.arguments = [@[@"-e", LOADER, lib] arrayByAddingObjectsFromArray:args];
    t.standardInput = NSFileHandle.fileHandleWithNullDevice;
    t.standardError = NSFileHandle.fileHandleWithNullDevice;
    return t;
}

// A web page names what is playing, so each field is made one short line before it joins the others.
static NSString *field_of(id s) {
    if (![s isKindOfClass:NSString.class]) return @"";
    NSMutableCharacterSet *breaks = NSCharacterSet.newlineCharacterSet.mutableCopy;
    [breaks formUnionWithCharacterSet:NSCharacterSet.controlCharacterSet];
    NSArray *parts = [s componentsSeparatedByCharactersInSet:breaks];
    NSString *line = [[parts componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (line.length <= 300) return line;
    // Never between the halves of a pair, or the event would not encode. A letter may lose its accents.
    return [line substringToIndex:CFStringIsSurrogateLowCharacter([line characterAtIndex:300]) ? 299 : 300];
}

// A page sets these times. Capped at 100 days, so that adding to one in `song_ms` cannot overflow.
static const unsigned long long MAX_MS = 8640000000ULL;

// Compared as numbers: `doubleValue` gives -1 for the largest unsigned one.
static NSString *ms_of(id n) {
    unsigned long long ms = 0;
    if ([n isKindOfClass:NSNumber.class] && !isnan([n doubleValue]) && [n compare:@0] == NSOrderedDescending)
        ms = [n compare:@(MAX_MS)] == NSOrderedDescending ? MAX_MS : [n unsignedLongLongValue];
    return [NSString stringWithFormat:@"%llu", ms];
}

// Shuffle or repeat as the app reads it: empty when the app does not offer it. Now Playing's 2 and 3 are
// both ways of being on.
static NSString *mode_of(id m) {
    if (![m isKindOfClass:NSNumber.class] || [m intValue] < 1 || [m intValue] > 3) return @"";
    return [m intValue] == 1 ? @"off" : @"on";
}

// The lines `notch.playing.parse` reads, or nothing when nothing is playing.
static NSString *lines_of(NSDictionary *d) {
    NSString *source = field_of(d[@"source"]);
    if (source.length == 0 && field_of(d[@"title"]).length == 0) return @"";
    // Without an id the app would take this for nothing playing, and let Spotify's report replace it.
    if (source.length == 0) source = @"unknown";
    NSString *art = field_of(d[@"art_key"]);
    BOOL playing = [d[@"playing"] isKindOfClass:NSNumber.class] && [d[@"playing"] boolValue];
    return [@[playing ? @"playing" : @"paused", field_of(d[@"title"]), field_of(d[@"artist"]), field_of(d[@"album"]),
              ms_of(d[@"at_ms"]), ms_of(d[@"length_ms"]), art.length ? [@"playing:" stringByAppendingString:art] : @"",
              source, field_of(d[@"app"]), mode_of(d[@"shuffle"]), mode_of(d[@"repeat"])] componentsJoinedByString:@"\n"];
}

static void heard(NSData *line) {
    NSDictionary *d = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    if (![d isKindOfClass:NSDictionary.class]) return;
    // Saved before the event, so the app finds it when the event names it.
    NSData *cover = [d[@"art"] isKindOfClass:NSString.class] ? [[NSData alloc] initWithBase64EncodedString:d[@"art"] options:0] : nil;
    if (cover) [cover writeToFile:g_cover atomically:YES];
    NSString *lines = lines_of(d);
    notch_tell(@"playing", lines);
    // Spotify says more about itself than Now Playing does, so the app asks it too, and asks it when nothing
    // else plays, as it may be paused.
    if (lines.length == 0 || [field_of(d[@"source"]) isEqualToString:@"com.spotify.client"]) notch_read_spotify();
}

// Sent when the helper stops, so the app no longer waits on an app it can no longer hear.
static void helper_gone(void) { heard([@"{}" dataUsingEncoding:NSUTF8StringEncoding]); }

void notch_listen(NSString *cover) {
    g_cover = cover;
    NSTask *t = helper(@[@"watch"]);
    if (!t) return;
    NSPipe *out = [NSPipe pipe];
    t.standardOutput = out;
    NSMutableData *got = [NSMutableData new];
    out.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        NSData *more = h.availableData;
        if (more.length == 0) {
            h.readabilityHandler = nil;
            dispatch_async(dispatch_get_main_queue(), ^{ helper_gone(); });
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [got appendData:more];
            // One cover is about half a megabyte; anything far over that is not the helper speaking.
            if (got.length > 4000000) { got.length = 0; return; }
            NSRange end;
            while ((end = [got rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, got.length)]).location != NSNotFound) {
                heard([got subdataWithRange:NSMakeRange(0, end.location)]);
                [got replaceBytesInRange:NSMakeRange(0, end.location + 1) withBytes:NULL length:0];
            }
        });
    };
    // Without it the app goes on as before, with Spotify alone.
    if (![t launchAndReturnError:nil]) out.fileHandleForReading.readabilityHandler = nil;
}

void notch_media(uint32_t command) {
    if (command > 5) return;
    [helper(@[@"send", [NSString stringWithFormat:@"%u", command]]) launchAndReturnError:nil];
}

// What the helper is told for shuffle (26) or repeat (25), or nil for anything else.
static NSArray<NSString *> *mode_args(uint32_t command, uint32_t mode) {
    if ((command != 25 && command != 26) || mode < 1 || mode > 3) return nil;
    return @[@"mode", [NSString stringWithFormat:@"%u", command], [NSString stringWithFormat:@"%u", mode]];
}

void notch_mode(uint32_t command, uint32_t mode) {
    NSArray *args = mode_args(command, mode);
    if (args) [helper(args) launchAndReturnError:nil];
}

void notch_seek(uint64_t ms) {
    [helper(@[@"seek", [NSString stringWithFormat:@"%llu", ms]]) launchAndReturnError:nil];
}
