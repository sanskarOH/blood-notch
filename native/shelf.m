// Dragging things onto the notch and off it again.
#import "notch.h"

// An entry is a path (folders end in a slash), a web address, or "text:" and the text on one line.

static NSString *path_entry(NSString *p) {
    BOOL dir = NO;
    if (!p.isAbsolutePath || [p rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound) return nil;
    if (![NSFileManager.defaultManager fileExistsAtPath:p isDirectory:&dir]) return nil;
    return dir && ![p hasSuffix:@"/"] ? [p stringByAppendingString:@"/"] : p;
}

static NSString *link_entry(NSString *text) {
    NSString *t = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (t.length > 4000 || [t rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) return nil;
    NSURL *u = [NSURL URLWithString:t];
    return u.host.length && [@[@"http", @"https"] containsObject:u.scheme.lowercaseString ?: @""] ? u.absoluteString : nil;
}

/// Paths named by a drag from an editor, one a line or as file addresses. Nothing unless all exist.
static NSArray *paths_in(NSString *text) {
    NSMutableArray *out = [NSMutableArray new];
    if (text.length > 100000) return out;
    for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (!line.length) continue;
        NSString *p = path_entry([line hasPrefix:@"file://"] ? [NSURL URLWithString:line].path : line);
        if (!p) return @[];
        [out addObject:p];
    }
    return out;
}

/// The files VS Code names in Chromium's private drag data: a size, a count, then pairs of UTF-16
/// strings, each with its length in front and padded to four bytes.
static NSArray *editor_files(NSData *d) {
    const uint8_t *b = d.bytes;
    NSUInteger at = 8, n = d.length;
    uint32_t pairs = 0;
    if (n < 8) return @[];
    memcpy(&pairs, b + 4, 4);
    NSString *key = nil;
    for (uint64_t i = 0; i < (uint64_t)pairs * 2; i++) {
        uint32_t len;
        if (n - at < 4) return @[];
        memcpy(&len, b + at, 4);
        at += 4;
        uint64_t size = (uint64_t)len * 2, room = (size + 3) & ~3ull;
        if (size > n - at) return @[];
        NSString *s = [[NSString alloc] initWithBytes:b + at length:size encoding:NSUTF16LittleEndianStringEncoding];
        if (i % 2 == 0) key = s.lowercaseString;
        else if ([key isEqualToString:@"codefiles"]) {
            NSArray *all = [NSJSONSerialization JSONObjectWithData:[s dataUsingEncoding:NSUTF8StringEncoding] ?: NSData.data options:0 error:nil];
            NSMutableArray *out = [NSMutableArray new];
            if ([all isKindOfClass:NSArray.class]) for (id p in all) {
                NSString *one = [p isKindOfClass:NSString.class] ? path_entry(p) : nil;
                if (one) [out addObject:one];
            }
            return out;
        }
        at += MIN(room, n - at);
    }
    return @[];
}

/// A page can put any words on a drag. If a path from one became a file here, dragging it back to a
/// page would hand over a file that page chose, so browsers may only give real files.
static BOOL from_browser(void) {
    NSURL *app = NSWorkspace.sharedWorkspace.frontmostApplication.bundleURL.URLByStandardizingPath;
    for (NSURL *u in [NSWorkspace.sharedWorkspace URLsForApplicationsToOpenURL:[NSURL URLWithString:@"https://example.com"]])
        if ([u.URLByStandardizingPath.path isEqualToString:app.path]) return YES;
    return NO;
}

/// Where dropped things without a file of their own are saved, each in a new folder.
static NSURL *kept_dir(void) {
    return [NSURL fileURLWithPath:[notch_socket.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"dropped"] isDirectory:YES];
}

static NSURL *new_dir(void) {
    NSURL *u = [kept_dir() URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    return [NSFileManager.defaultManager createDirectoryAtURL:u withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil] ? u : nil;
}

static NSString *save(NSData *data, NSString *name) {
    NSURL *to = [new_dir() URLByAppendingPathComponent:name];
    return to && [data writeToURL:to atomically:YES] ? to.path : nil;
}

static void put(NSArray *entries) { if (entries.count) notch_tell(@"drop", [entries componentsJoinedByString:@"\n"]); }

/// Deletes the saved copies that `shelf` no longer names. Nothing outside their own folder is touched.
void notch_tidy(const char *shelf) {
    NSString *names = @(shelf);
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSURL *u in [fm contentsOfDirectoryAtURL:kept_dir() includingPropertiesForKeys:@[NSURLCreationDateKey] options:0 error:nil]) {
        NSDate *made = nil;
        [u getResourceValue:&made forKey:NSURLCreationDateKey error:nil];
        // A new one may still be arriving. It goes the next time if it is not wanted.
        if ([names containsString:u.lastPathComponent] || made.timeIntervalSinceNow > -60) continue;
        [fm removeItemAtURL:u error:nil];
    }
}

/// Lies over the notch to take whatever is dropped on it. Clicks go through it.
@interface NotchDrop : NSView <NSDraggingSource>
@end

@implementation NotchDrop
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)d {
    // A file leaving the shelf crosses the notch too.
    if (d.draggingSource == self) return NSDragOperationNone;
    NSDragOperation can = d.draggingSourceOperationMask;
    can = can & NSDragOperationCopy ? NSDragOperationCopy : can & NSDragOperationLink ? NSDragOperationLink : can & NSDragOperationGeneric;
    if (can) notch_tell(@"drag", @"in");
    return can;
}
- (void)draggingExited:(id<NSDraggingInfo>)d { notch_tell(@"drag", @"out"); }
- (void)draggingEnded:(id<NSDraggingInfo>)d { notch_tell(@"drag", @"out"); }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)d {
    NSPasteboard *b = d.draggingPasteboard;
    NSMutableArray *out = [NSMutableArray new];
    for (NSURL *u in [b readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}]) {
        NSString *p = path_entry(u.path);
        if (p) [out addObject:p];
    }
    NSString *text = [b stringForType:NSPasteboardTypeString];
    if (!out.count && !from_browser()) {
        [out addObjectsFromArray:editor_files([b dataForType:@"org.chromium.web-custom-data"])];
        if (!out.count) [out addObjectsFromArray:paths_in(text)];
    }
    if (out.count) { put(out); return YES; }

    // The app writes these itself once told where, which can take a while.
    NSArray *promised = [b readObjectsForClasses:@[NSFilePromiseReceiver.class] options:nil];
    NSURL *to = promised.count ? new_dir() : nil;
    if (to) {
        for (NSFilePromiseReceiver *r in promised)
            [r receivePromisedFilesAtDestination:to options:@{} operationQueue:NSOperationQueue.mainQueue reader:^(NSURL *u, NSError *e) {
                NSString *p = e ? nil : path_entry(u.path);
                if (p) put(@[p]);
            }];
        return YES;
    }

    NSString *link = link_entry([NSURL URLFromPasteboard:b].absoluteString ?: text ?: @"");
    NSData *png = [b dataForType:NSPasteboardTypePNG];
    if (!png && [b dataForType:NSPasteboardTypeTIFF])
        png = [[NSBitmapImageRep imageRepWithData:[b dataForType:NSPasteboardTypeTIFF]] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    NSString *one = nil;
    if (png) one = save(png, @"Image.png");
    else if (link) one = link;
    else if (text.length > 20000) one = save([text dataUsingEncoding:NSUTF8StringEncoding], @"Text.txt");
    else if (text.length) {
        one = [[text stringByReplacingOccurrencesOfString:@"%" withString:@"%25"] stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
        one = [@"text:" stringByAppendingString:[[one componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@"%0A"]];
    }
    if (one) put(@[one]);
    return one != nil;
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)s sourceOperationMaskForDraggingContext:(NSDraggingContext)c {
    return c == NSDraggingContextOutsideApplication ? NSDragOperationCopy | NSDragOperationLink | NSDragOperationGeneric : NSDragOperationNone;
}
- (void)draggingSession:(NSDraggingSession *)s endedAtPoint:(NSPoint)p operation:(NSDragOperation)o {
    // The drag swallowed the release, so Blood would think the button is still down.
    [NSApp postEvent:[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:[self.window convertPointFromScreen:p] modifierFlags:0
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:self.window.windowNumber context:nil
                                     eventNumber:0 clickCount:1 pressure:0] atStart:NO];
    notch_tell(@"drag", @"done");
}
@end

static NotchDrop *g_drop;

/// Takes drops on the notch from now on, or stops.
void notch_take_drops(uint32_t on) {
    if (!on) { [g_drop removeFromSuperview]; return; }
    NSView *v = notch_window().contentView;
    if (!v || g_drop.superview == v) return;
    if (!g_drop) {
        g_drop = [NotchDrop new];
        [g_drop registerForDraggedTypes:[@[NSPasteboardTypeFileURL, NSPasteboardTypeURL, NSPasteboardTypeString, NSPasteboardTypePNG, NSPasteboardTypeTIFF,
                                           @"org.chromium.web-custom-data"] arrayByAddingObjectsFromArray:NSFilePromiseReceiver.readableDraggedTypes]];
        g_drop.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    }
    g_drop.frame = v.bounds;
    [v addSubview:g_drop];
}

/// Starts dragging an entry out from under the pointer, whose button is down.
void notch_drag(const char *entry) {
    NSWindow *w = notch_window();
    NSString *what = @(entry);
    id<NSPasteboardWriting> out;
    NSImage *look;
    if ([what hasPrefix:@"/"]) {
        out = [NSURL fileURLWithPath:what];
        look = [NSWorkspace.sharedWorkspace iconForFile:what];
    } else {
        // A chat or a search bar takes the words, a browser the address.
        BOOL text = [what hasPrefix:@"text:"];
        if (text) what = [[[what substringFromIndex:5] stringByReplacingOccurrencesOfString:@"%0A" withString:@"\n"] stringByReplacingOccurrencesOfString:@"%25" withString:@"%"];
        NSPasteboardItem *item = [NSPasteboardItem new];
        [item setString:what forType:NSPasteboardTypeString];
        if (!text) [item setString:what forType:NSPasteboardTypeURL];
        out = item;
        look = [NSImage imageWithSystemSymbolName:text ? @"text.quote" : @"link" accessibilityDescription:nil];
    }
    if (!w || !g_drop || !out) { notch_tell(@"drag", @"done"); return; }
    NSPoint at = w.mouseLocationOutsideOfEventStream;
    NSEvent *e = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged location:at modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:out];
    NSPoint p = [g_drop convertPoint:at fromView:nil];
    [item setDraggingFrame:NSMakeRect(p.x - 24, p.y - 24, 48, 48) contents:look];
    [g_drop beginDraggingSessionWithItems:@[item] event:e source:g_drop];
}

/// Opens a file or web address, or shows a file in Finder.
void notch_file(const char *entry, uint32_t show) {
    NSString *what = @(entry);
    NSURL *u = [what hasPrefix:@"/"] ? [NSURL fileURLWithPath:what] : [NSURL URLWithString:link_entry(what) ?: @""];
    if (!u) return;
    if (show) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[u]];
    else [NSWorkspace.sharedWorkspace openURL:u];
}
