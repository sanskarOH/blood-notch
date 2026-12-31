// Draws the disk image's window background, 640 by 400 points, at 1x and 2x. It is drawn once and kept
// as background.tiff; to change it, from this folder:
//   clang -fobjc-arc background.m -framework AppKit -framework CoreText -o /tmp/background && /tmp/background ../fonts
//   tiffutil -cathidpicheck background.png background@2x.png -out background.tiff && rm background*.png
// The icons sit at x 170 and 470, y 190, where release.sh puts them.
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
static void text(NSString *s, NSFont *f, NSColor *c, CGFloat y) {
    NSDictionary *a = @{NSFontAttributeName: f, NSForegroundColorAttributeName: c};
    NSSize size = [s sizeWithAttributes:a];
    [s drawAtPoint:NSMakePoint((640 - size.width) / 2, 400 - y - size.height / 2) withAttributes:a];
}
static void draw(NSString *fonts) {
    // A dark gradient, like the notch's own body.
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:0.10 green:0.10 blue:0.14 alpha:1]
                                   endingColor:[NSColor colorWithSRGBRed:0.04 green:0.04 blue:0.06 alpha:1]] drawInRect:NSMakeRect(0, 0, 640, 400) angle:-90];
    // A soft glow behind the icons.
    NSGradient *glow = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:0.55 green:0.48 blue:1 alpha:0.16] endingColor:[NSColor clearColor]];
    [glow drawFromCenter:NSMakePoint(320, 210) radius:0 toCenter:NSMakePoint(320, 210) radius:300 options:0];
    NSFont *title = [NSFont fontWithName:@"HankenGrotesk-SemiBold" size:24] ?: [NSFont systemFontOfSize:24 weight:NSFontWeightSemibold];
    text(@"Drag Notch into Applications", title, [NSColor colorWithSRGBRed:0.965 green:0.957 blue:0.945 alpha:1], 62);
    // Finder writes each name below its icon, black in Light Mode and white in Dark Mode: both read on mid grey.
    for (NSNumber *x in @[@170, @470]) {
        NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x.doubleValue - 56, 400 - 280, 112, 22) xRadius:11 yRadius:11];
        [[NSColor colorWithSRGBRed:0.56 green:0.56 blue:0.60 alpha:1] setFill];
        [plate fill];
    }
    // The arrow from the app to Applications.
    NSColor *arrow = [NSColor colorWithSRGBRed:0.62 green:0.56 blue:1 alpha:1];
    [arrow setStroke];
    NSBezierPath *shaft = [NSBezierPath bezierPath];
    shaft.lineWidth = 5; shaft.lineCapStyle = NSLineCapStyleRound; shaft.lineJoinStyle = NSLineJoinStyleRound;
    CGFloat y = 400 - 190;
    [shaft moveToPoint:NSMakePoint(262, y)]; [shaft lineToPoint:NSMakePoint(374, y)];
    [shaft moveToPoint:NSMakePoint(356, y + 16)]; [shaft lineToPoint:NSMakePoint(376, y)]; [shaft lineToPoint:NSMakePoint(356, y - 16)];
    [shaft stroke];
    NSFont *small = [NSFont fontWithName:@"HankenGrotesk-Regular" size:13] ?: [NSFont systemFontOfSize:13];
    NSColor *dim = [NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:0.55];
    text(@"Opening it the first time? Go to System Settings \u2192 Privacy & Security", small, dim, 334);
    text(@"and click Open Anyway. macOS asks once, because the app is not notarised.", small, dim, 354);
}
int main(int argc, char **argv) {
    @autoreleasepool {
        for (NSString *weight in @[@"400", @"600"]) {
            NSURL *u = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%s/classic-%@.ttf", argv[1], weight]];
            CTFontManagerRegisterFontsForURL((__bridge CFURLRef)u, kCTFontManagerScopeProcess, NULL);
        }
        for (int scale = 1; scale <= 2; scale++) {
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:640 * scale pixelsHigh:400 * scale
                bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
            rep.size = NSMakeSize(640, 400);
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
            draw(@(argv[1]));
            [NSGraphicsContext restoreGraphicsState];
            NSString *name = scale == 1 ? @"background.png" : @"background@2x.png";
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:name atomically:YES];
        }
    }
}
