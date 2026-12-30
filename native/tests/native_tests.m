// Checks the rules that decide what may be opened, kept or deleted. Run by `test.sh`.
// The files are included, not linked, so their static functions can be called.
#import "../calendar.m"
#import "../shelf.m"
#import "../usage.m"
#import "../connect.m"

// The rest of the app, which these checks do not reach.
NSString *notch_socket;
void notch_tell(NSString *kind, NSString *detail) {}
NSWindow *notch_window(void) { return nil; }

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
        connecting(dir);
        [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
        printf("native: %d of %d checks passed\n", g_run - g_bad, g_run);
        return g_bad != 0;
    }
}
