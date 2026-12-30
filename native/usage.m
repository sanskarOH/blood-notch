// The tokens each session has used, added up from the logs Claude Code keeps. Only the numbers are
// taken from a log, and each part of one is read once.
#import "notch.h"

enum { INPUT, WRITE, READ, OUTPUT, KINDS };

/// How far one log has been read, and what it adds up to so far.
@interface NotchLog : NSObject {
@public
    off_t at;
    uint64_t sum[KINDS], last[KINDS];
    NSString *lastID;
}
@end
@implementation NotchLog
@end

static uint64_t count_of(NSDictionary *usage, NSString *key) {
    id n = usage[key];
    return [n isKindOfClass:NSNumber.class] && [n longLongValue] > 0 ? [n unsignedLongLongValue] : 0;
}

static void add_line(NotchLog *log, NSData *line) {
    // Most of a log is text and tool output, which is not worth parsing.
    if ([line rangeOfData:[NSData dataWithBytes:"\"usage\"" length:7] options:0 range:NSMakeRange(0, line.length)].location == NSNotFound) return;
    NSDictionary *all = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    if (![all isKindOfClass:NSDictionary.class] || ![all[@"type"] isEqual:@"assistant"]) return;
    NSDictionary *message = all[@"message"];
    NSDictionary *usage = [message isKindOfClass:NSDictionary.class] ? message[@"usage"] : nil;
    if (![usage isKindOfClass:NSDictionary.class]) return;
    NSString *id = [message[@"id"] isKindOfClass:NSString.class] ? message[@"id"] : nil;
    uint64_t now[KINDS] = {count_of(usage, @"input_tokens"), count_of(usage, @"cache_creation_input_tokens"),
                           count_of(usage, @"cache_read_input_tokens"), count_of(usage, @"output_tokens")};
    // One reply takes a line for each of its parts, and every line repeats the usage of the whole.
    BOOL again = id && [id isEqualToString:log->lastID];
    for (int k = 0; k < KINDS; k++) log->sum[k] += now[k] - (again ? log->last[k] : 0);
    memcpy(log->last, now, sizeof now);
    log->lastID = id;
}

/// Reads what was added to a log since the last time, up to its last whole line.
static void read_log(NotchLog *log, NSString *path) {
    NSFileHandle *f = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!f) return;
    off_t end = lseek(f.fileDescriptor, 0, SEEK_END);
    if (end < log->at) { // Written afresh.
        log->at = 0;
        log->lastID = nil;
        memset(log->sum, 0, sizeof log->sum);
    }
    NSMutableData *rest = [NSMutableData new];
    off_t from = log->at;
    while (from < end) @autoreleasepool {
        NSMutableData *part = [NSMutableData dataWithLength:(NSUInteger)MIN(end - from, 1 << 20)];
        ssize_t got = pread(f.fileDescriptor, part.mutableBytes, part.length, from);
        if (got <= 0) break;
        from += got;
        [rest appendBytes:part.bytes length:(NSUInteger)got];
        const char *b = rest.bytes, *stop = b + rest.length, *nl;
        const char *line = b;
        while ((nl = memchr(line, '\n', (size_t)(stop - line)))) {
            add_line(log, [NSData dataWithBytesNoCopy:(void *)line length:(NSUInteger)(nl - line) freeWhenDone:NO]);
            line = nl + 1;
        }
        log->at += line - b;
        [rest replaceBytesInRange:NSMakeRange(0, (NSUInteger)(line - b)) withBytes:NULL length:0];
    }
}

/// The session's name, then its four counts, with those of its subagents, whose logs are in a folder beside it.
static NSString *usage_of(NSMutableDictionary<NSString *, NotchLog *> *logs, NSString *path) {
    NSString *folder = [path.stringByDeletingPathExtension stringByAppendingPathComponent:@"subagents"];
    NSMutableArray *paths = [@[path] mutableCopy];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil])
        if ([name.pathExtension isEqualToString:@"jsonl"]) [paths addObject:[folder stringByAppendingPathComponent:name]];
    uint64_t sum[KINDS] = {0};
    for (NSString *p in paths) {
        if (!logs[p]) logs[p] = [NotchLog new];
        read_log(logs[p], p);
        for (int k = 0; k < KINDS; k++) sum[k] += logs[p]->sum[k];
    }
    return [NSString stringWithFormat:@"%@\n%llu\n%llu\n%llu\n%llu", path.lastPathComponent.stringByDeletingPathExtension, sum[INPUT], sum[WRITE], sum[READ], sum[OUTPUT]];
}

/// Reports a session's tokens shortly. Calls in between are answered by the same report.
void notch_usage(const char *log) {
    static dispatch_queue_t queue;
    static NSMutableDictionary *logs;
    static NSMutableSet *waiting; // Main thread only.
    NSString *path = @(log);
    if (![path.pathExtension isEqualToString:@"jsonl"] || !path.isAbsolutePath) return;
    if (!queue) {
        queue = dispatch_queue_create("usage", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        logs = [NSMutableDictionary new];
        waiting = [NSMutableSet new];
    }
    if ([waiting containsObject:path]) return;
    [waiting addObject:path];
    // Claude Code may write the last lines of a turn just after its hook.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [waiting removeObject:path];
        dispatch_async(queue, ^{
            NSString *text = usage_of(logs, path);
            dispatch_async(dispatch_get_main_queue(), ^{ notch_tell(@"usage", text); });
        });
    });
}
