// Checks the rules that decide what may be opened, kept or deleted. Run by `test.sh`.
// The files are included, not linked, so their static functions can be called.
#import "../calendar.m"
#import "../shelf.m"
#import "../usage.m"
#import "../connect.m"
#import "../media.m"
#import "../helper/nowplaying.m"

// The rest of the app, which these checks do not reach.
NSString *notch_socket;
// What the checks of media.m look at: the last event sent, and how often Spotify was asked.
static NSString *g_told_kind, *g_told;
static int g_spotify_asked;
void notch_tell(NSString *kind, NSString *detail) { g_told_kind = kind; g_told = detail; }
NSWindow *notch_window(void) { return nil; }
void notch_read_spotify(void) { g_spotify_asked++; }

static int g_run, g_bad;
#define CHECK(x) do { g_run++; if (!(x)) { g_bad++; printf("WRONG line %d: %s\n", __LINE__, #x); } } while (0)

static void meeting_links(void) {
    for (NSString *ok in @[@"https://meet.google.com/abc-defg-hij", @"https://us02web.zoom.us/j/1?pwd=x", @"https://teams.microsoft.com/l/meetup-join/1"])
        CHECK(meeting_link(ok));
    for (NSString *no in @[@"http://meet.google.com/abc", @"https://evil.com/meet.google.com", @"https://meet.google.com.evil.com/a", @"https://evilzoom.us/j/1",
                           @"https://zoom.us@evil.com/", @"zoommtg://zoom.us/join", @"file:///etc/passwd", @""])
        CHECK(!meeting_link(no));
    EKEvent *e = [EKEvent eventWithEventStore:[EKEventStore new]];
    e.notes = @"Agenda https://docs.google.com/d/1\nJoin: https://meet.google.com/abc-defg-hij now";
    CHECK([link_in(e) isEqualToString:@"https://meet.google.com/abc-defg-hij"]);
}

static void mail_addresses(void) {
    for (NSString *ok in @[@"priya@example.com", @"a.b+c@x-y.co.in"]) CHECK(mail_link(ok, @"x"));
    for (NSString *no in @[@"a@b.co?cc=evil@x.co", @"a@b.co,z@y.co", @"a@b.co\nBcc: x@y.z", @"", @"no"]) CHECK(!mail_link(no, @"x"));
}

static NSData *drag_data(NSArray<NSString *> *strings) {
    NSMutableData *d = [NSMutableData new];
    uint32_t zero = 0, pairs = (uint32_t)strings.count / 2;
    [d appendBytes:&zero length:4];
    [d appendBytes:&pairs length:4];
    for (NSString *s in strings) {
        uint32_t n = (uint32_t)s.length;
        [d appendBytes:&n length:4];
        [d appendData:[s dataUsingEncoding:NSUTF16LittleEndianStringEncoding]];
        while (d.length % 4) [d appendBytes:&zero length:1];
    }
    return d;
}

static void drops(NSString *dir) {
    NSString *file = [dir stringByAppendingString:@"/é a.ts"], *folder = [dir stringByAppendingString:@"/folder"];
    [@"x" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    CHECK([path_entry(folder) hasSuffix:@"/folder/"]);
    CHECK(paths_in([NSString stringWithFormat:@"%@\n%@", file, folder]).count == 2);
    CHECK(paths_in([NSURL fileURLWithPath:file].absoluteString).count == 1);
    CHECK(paths_in([file stringByAppendingString:@"\nhello"]).count == 0);
    CHECK(link_entry(@" https://example.com/a?b=1 "));
    for (NSString *no in @[@"javascript:alert(1)", @"file:///etc/passwd", @"https://a b", @"hello"]) CHECK(!link_entry(no));

    NSString *json = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:@[file, @"/not/there"] options:0 error:nil] encoding:NSUTF8StringEncoding];
    NSData *good = drag_data(@[@"odd", @"abc", @"codefiles", json, @"z", @"1"]);
    CHECK([editor_files(good) isEqual:@[file]]);
    CHECK(editor_files(nil).count == 0);
    // Any app can write this data, so damaged data must not crash. The sanitizers watch this part.
    for (NSUInteger n = 0; n < good.length; n++) editor_files([good subdataWithRange:NSMakeRange(0, n)]);
    srand(1);
    for (int i = 0; i < 50000; i++) @autoreleasepool {
        NSMutableData *hurt = [good mutableCopy];
        for (int k = 0; k < 2; k++) ((uint8_t *)hurt.mutableBytes)[rand() % hurt.length] = (uint8_t)rand();
        editor_files(hurt);
    }

    // Tidying removes only saved copies that are old and off the shelf.
    NSFileManager *fm = NSFileManager.defaultManager;
    notch_socket = [dir stringByAppendingString:@"/notch.sock"];
    NSString *kept = save([NSData data], @"Image.png"), *gone = save([NSData data], @"Image.png");
    CHECK(kept && gone && ![kept isEqual:gone]);
    notch_tidy("");
    CHECK([fm fileExistsAtPath:gone]);
    for (NSString *s in @[kept, gone])
        [[NSURL fileURLWithPath:s.stringByDeletingLastPathComponent] setResourceValue:[NSDate dateWithTimeIntervalSinceNow:-900] forKey:NSURLCreationDateKey error:nil];
    notch_tidy(kept.UTF8String);
    CHECK([fm fileExistsAtPath:kept]);
    CHECK(![fm fileExistsAtPath:gone]);
    CHECK([fm fileExistsAtPath:file]);
}

static void add_text(NSString *path, NSString *text) {
    NSFileHandle *f = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!f) { [NSData.data writeToFile:path atomically:NO]; f = [NSFileHandle fileHandleForWritingAtPath:path]; }
    [f seekToEndOfFile];
    [f writeData:[text dataUsingEncoding:NSUTF8StringEncoding]];
}

static NSString *reply(NSString *id, int out) {
    return [NSString stringWithFormat:@"{\"type\":\"assistant\",\"message\":{\"id\":\"%@\",\"usage\":{\"input_tokens\":1,\"cache_creation_input_tokens\":10,\"cache_read_input_tokens\":100,\"output_tokens\":%d}}}\n", id, out];
}

// A web page names what is playing, and must not add lines of its own.
static void now_playing(void) {
    NSString *got = lines_of(@{@"playing": @YES, @"title": @"Live\nplaying\npaused", @"artist": @"A\r\nB", @"album": @"", @"at_ms": @61500,
                               @"length_ms": @237000, @"art_key": @"5f0f", @"source": @"com.brave.Browser", @"app": @"Brave Browser"});
    CHECK([got isEqualToString:@"playing\nLive playing paused\nA  B\n\n61500\n237000\nplaying:5f0f\ncom.brave.Browser\nBrave Browser\n\n"]);
    CHECK([got componentsSeparatedByString:@"\n"].count == 11);
    CHECK([lines_of(@{@"title": @7, @"source": @[@"x"], @"playing": @"yes"}) isEqualToString:@""]);
    CHECK([lines_of(@{}) isEqualToString:@""]);
    CHECK([lines_of(@{@"title": @"x", @"at_ms": @"lots", @"length_ms": @[@1], @"playing": @"yes"}) isEqualToString:@"paused\nx\n\n\n0\n0\n\nunknown\n\n\n"]);
    // Times a page sets are kept to 100 days, here and in the helper, so `song_ms` cannot overflow.
    CHECK([lines_of(@{@"title": @"x", @"at_ms": @(UINT64_MAX), @"length_ms": @(-5)}) hasPrefix:@"paused\nx\n\n\n8640000000\n0\n"]);
    CHECK([lines_of(@{@"title": @"x", @"at_ms": @(NAN), @"length_ms": @1e300}) hasPrefix:@"paused\nx\n\n\n0\n8640000000\n"]);
    CHECK(ms_from(61.5) == 61500 && ms_from(1e300) == 8640000000ULL && ms_from(INFINITY) == 8640000000ULL && ms_from(-1) == 0 && ms_from(NAN) == 0);
    NSString *faces = [@"" stringByPaddingToLength:400 withString:@"\U0001F600" startingAtIndex:0];
    CHECK(field_of(faces).length == 300 && [NSJSONSerialization dataWithJSONObject:@[field_of([@"a" stringByAppendingString:faces])] options:0 error:nil]);
    CHECK(field_of([@"a" stringByAppendingString:faces]).length == 299);
    // One letter can carry any number of accents, and the cap still holds.
    CHECK(field_of([@"a" stringByPaddingToLength:60001 withString:@"\u0301" startingAtIndex:0]).length == 300);
    CHECK(field_of([@"" stringByPaddingToLength:5000 withString:@"a" startingAtIndex:0]).length == 300);
    CHECK([field_of([NSString stringWithFormat:@"a%Cb%Cc", (unichar)0x2028, (unichar)0x85]) isEqualToString:@"a b c"]);
    CHECK([field_of(@"a\tb\x1b[2Jc") isEqualToString:@"a b [2Jc"]);
}

// Shuffle and repeat are on, off, or not offered; and the helper is only ever told a mode it knows.
static void shuffle_and_repeat(void) {
    NSArray *(^last_two)(NSDictionary *) = ^(NSDictionary *d) {
        NSArray *l = [lines_of(d) componentsSeparatedByString:@"\n"];
        return [l subarrayWithRange:NSMakeRange(l.count - 2, 2)];
    };
    CHECK([last_two(@{@"title": @"x", @"shuffle": @1, @"repeat": @3}) isEqualToArray:(@[@"off", @"on"])]);
    CHECK([last_two(@{@"title": @"x", @"shuffle": @2, @"repeat": @2}) isEqualToArray:(@[@"on", @"on"])]);
    CHECK([last_two(@{@"title": @"x", @"shuffle": @0, @"repeat": @4}) isEqualToArray:(@[@"", @""])]);
    CHECK([last_two(@{@"title": @"x", @"shuffle": @"on", @"repeat": @(-1)}) isEqualToArray:(@[@"", @""])]);
    CHECK([mode_args(26, 3) isEqualToArray:(@[@"mode", @"26", @"3"])] && [mode_args(25, 1) isEqualToArray:(@[@"mode", @"25", @"1"])]);
    CHECK(!mode_args(2, 3) && !mode_args(26, 0) && !mode_args(25, 4) && !mode_args(UINT32_MAX, 1));
    // What the helper reads from an app's command options.
    CHECK(mode_in(@{@"k": @1}, @"k") == 1 && mode_in(@{@"k": @3}, @"k") == 3);
    CHECK(mode_in(@{@"k": @0}, @"k") == 0 && mode_in(@{@"k": @4}, @"k") == 0 && mode_in(@{@"k": @"3"}, @"k") == 0);
    CHECK(mode_in(@{}, @"k") == 0 && mode_in(nil, @"k") == 0 && mode_in((NSDictionary *)@[@1], @"k") == 0);
}

// Spotify is asked only when nothing plays or when it is the app playing, and a helper that stops says so.
static void asking_spotify(void) {
    NSData *(^json)(NSDictionary *) = ^(NSDictionary *d) { return [NSJSONSerialization dataWithJSONObject:d options:0 error:nil]; };
    g_spotify_asked = 0;
    heard(json(@{@"title": @"A talk", @"playing": @YES}));
    CHECK(g_spotify_asked == 0 && [g_told_kind isEqualToString:@"playing"] && [[g_told componentsSeparatedByString:@"\n"][7] isEqualToString:@"unknown"]);
    heard(json(@{@"title": @"A song", @"source": @"com.apple.Music"}));
    CHECK(g_spotify_asked == 0);
    heard(json(@{@"title": @"A song", @"source": @"com.spotify.client"}));
    CHECK(g_spotify_asked == 1);
    heard(json(@{}));
    CHECK(g_spotify_asked == 2 && [g_told isEqualToString:@""]);
    g_told = @"stale";
    helper_gone();
    CHECK(g_spotify_asked == 3 && [g_told_kind isEqualToString:@"playing"] && [g_told isEqualToString:@""]);
}

static NSData *png_of(int w, int h) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4
        hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
    return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

// A cover must come out as the picture, not as black: drawing into a bitmap macOS cannot draw into
// fails without a word.
static void covers(void) {
    NSBitmapImageRep *red = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:4 pixelsHigh:4 bitsPerSample:8 samplesPerPixel:4
        hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
    for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) [red setColor:[NSColor colorWithDeviceRed:1 green:0 blue:0 alpha:1] atX:x y:y];
    NSData *bmp = [[NSData alloc] initWithBase64EncodedString:bitmap_of([red representationUsingType:NSBitmapImageFileTypePNG properties:@{}]) options:0];
    const uint8_t *b = bmp.bytes;
    CHECK(bmp.length == 54 + 360 * 360 * 3 && b[0] == 'B' && b[28] == 24);
    // Blue, green, red, at the start and the end.
    CHECK(b[54] < 30 && b[55] < 30 && b[56] > 220);
    CHECK(b[bmp.length - 3] < 30 && b[bmp.length - 1] > 220);
    CHECK(bitmap_of([@"not a picture" dataUsingEncoding:NSUTF8StringEncoding]) == nil);
    // A small file can hold a huge picture, so anything over 4096 a side is refused before it is decoded.
    CHECK(bitmap_of(png_of(4096, 1)) != nil);
    CHECK(bitmap_of(png_of(4097, 1)) == nil && bitmap_of(png_of(1, 4097)) == nil);
}

static void token_counts(NSString *dir) {
    NSString *log = [dir stringByAppendingString:@"/abc.jsonl"], *sub = [dir stringByAppendingString:@"/abc/subagents"];
    NSMutableDictionary *logs = [NSMutableDictionary new];
    CHECK([usage_of(logs, log) isEqualToString:@"abc\n0\n0\n0\n0"]);
    // A reply is repeated, once with a newer count, and text that only mentions usage does not count.
    add_text(log, [NSString stringWithFormat:@"{\"type\":\"user\",\"x\":\"\\\"usage\\\"\"}\n%@%@not json \"usage\"\n%@", reply(@"m1", 5), reply(@"m1", 7), reply(@"m2", 20)]);
    CHECK([usage_of(logs, log) isEqualToString:@"abc\n2\n20\n200\n27"]);
    CHECK([usage_of(logs, log) isEqualToString:@"abc\n2\n20\n200\n27"]);
    // Half a line waits for its other half.
    NSString *next = reply(@"m3", 3);
    add_text(log, [next substringToIndex:60]);
    CHECK([usage_of(logs, log) hasSuffix:@"\n27"]);
    add_text(log, [next substringFromIndex:60]);
    CHECK([usage_of(logs, log) hasSuffix:@"\n30"]);
    [NSFileManager.defaultManager createDirectoryAtPath:sub withIntermediateDirectories:YES attributes:nil error:nil];
    add_text([sub stringByAppendingString:@"/agent-1.jsonl"], reply(@"s1", 1000));
    CHECK([usage_of(logs, log) hasSuffix:@"\n1030"]);
    [[reply(@"n1", 4) dataUsingEncoding:NSUTF8StringEncoding] writeToFile:log atomically:NO];
    CHECK([usage_of(logs, log) hasSuffix:@"\n1004"]);
    // Longer than one read, and numbers that make no sense.
    add_text(log, [NSString stringWithFormat:@"{\"pad\":\"%@\"}\n%@", [@"" stringByPaddingToLength:3000000 withString:@"y" startingAtIndex:0], reply(@"n2", 6)]);
    add_text(log, @"{\"type\":\"assistant\",\"message\":{\"usage\":{\"output_tokens\":-5,\"input_tokens\":\"9\"}}}\n[\"usage\"]\n{\"type\":\"assistant\",\"message\":\"usage\"}\n");
    CHECK([usage_of(logs, log) hasSuffix:@"\n1010"]);
}

static void connecting(NSString *dir) {
    NSString *home = [dir stringByAppendingString:@"/.claude"], *path = [home stringByAppendingString:@"/settings.json"];
    NSString *app = @"/Applications/It's Notch.app/Contents/MacOS/notch", *old = @"/old/Notch.app/Contents/MacOS/notch";
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *(^now)(void) = ^{ return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]; };
    CHECK(connect_in(path, app, YES) == NO_CLAUDE);
    [fm createDirectoryAtPath:home withIntermediateDirectories:YES attributes:nil error:nil];
    CHECK(connection(path, app) == OFF);
    // No file yet: connecting makes one that only the user can read.
    CHECK(connect_in(path, app, YES) == CONNECTED);
    CHECK([[fm attributesOfItemAtPath:path error:nil][NSFilePosixPermissions] intValue] == 0600);
    CHECK(connect_in(path, app, NO) == OFF && [now() isEqualToString:@"{}\n"]);
    // Everything else in the file comes back exactly as it was, and in the same order.
    NSString *theirs = @"{\n  \"zebra\": 1,\n  \"model\": \"é/x\",\n  \"hooks\": {\n    \"Stop\": [\n      {\n        \"matcher\": \"a\",\n        \"hooks\": [\n          {\n            \"type\": \"command\",\n            \"command\": \"say done\"\n          }\n        ]\n      }\n    ]\n  },\n  \"apple\": []\n}\n";
    [theirs writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [fm setAttributes:@{NSFilePosixPermissions: @0640} ofItemAtPath:path error:nil];
    CHECK(connect_in(path, app, YES) == CONNECTED && [now() containsString:@"say done"]);
    CHECK([[fm attributesOfItemAtPath:path error:nil][NSFilePosixPermissions] intValue] == 0640);
    NSString *once = now();
    CHECK(connect_in(path, app, YES) == CONNECTED && [now() isEqualToString:once]);
    CHECK(connect_in(path, app, NO) == OFF && [now() isEqualToString:theirs]);
    // An older or moved copy is replaced, not added to.
    NSString *hand = [NSString stringWithFormat:@"{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"\\\"%@\\\" hook\"}]}]}}", old];
    [hand writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
    CHECK(connect_in(path, app, YES) == CONNECTED && ![now() containsString:@"/old/"]);
    // Settings we do not understand, and places the app will not stay in, are left alone.
    for (NSString *bad in @[@"{ // note\n}", @"[]", @"{\"hooks\": []}", @"{\"hooks\": {\"Stop\": \"x\"}}"]) {
        [bad writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
        CHECK(connect_in(path, app, YES) == UNREADABLE && [now() isEqualToString:bad]);
    }
    [@"" writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
    CHECK(connect_in(path, @"/Volumes/Notch/Notch.app/Contents/MacOS/notch", YES) == WRONG_PLACE && !now().length);
    // Dotfiles: the link stays a link.
    NSString *real = [dir stringByAppendingString:@"/dotfile.json"];
    [fm moveItemAtPath:path toPath:real error:nil];
    [fm createSymbolicLinkAtPath:path withDestinationPath:real error:nil];
    CHECK(connect_in(path, app, YES) == CONNECTED && [fm destinationOfSymbolicLinkAtPath:path error:nil].length);
    // Once the app is gone, the hook does nothing and does not fail.
    CHECK(system([hook_command(@"/no/such/It's Notch.app/Contents/MacOS/notch") stringByAppendingString:@" >/dev/null 2>&1"].UTF8String) == 0);
    NSString *fake = [dir stringByAppendingString:@"/it's"];
    [fm createSymbolicLinkAtPath:fake withDestinationPath:@"/usr/bin/false" error:nil];
    CHECK(system(hook_command(fake).UTF8String) != 0);
}

int main(void) {
    @autoreleasepool {
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"notch-tests-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        meeting_links();
        mail_addresses();
        drops(dir);
        token_counts(dir);
        now_playing();
        asking_spotify();
        shuffle_and_repeat();
        covers();
        connecting(dir);
        [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
        printf("native: %d of %d checks passed\n", g_run - g_bad, g_run);
        return g_bad != 0;
    }
}
