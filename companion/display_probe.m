// R534: what a window's display pass draws. Views with a layer that keep, and must not keep, their picture. Exit 100 = all right.
#import <AppKit/AppKit.h>
#import <QuartzCore/CALayer.h>
#include <stdio.h>
#include <stdlib.h>
static int fails;
static void check(int ok, const char *what) { printf("DISPLAY_PROBE %s %s\n", ok ? "ok  " : "FAIL", what); fflush(stdout); if (!ok) fails++; }
@interface Plain : NSView { @public int color, draws; } @end
@implementation Plain
- (void) drawRect: (NSRect) r { draws++; [[NSColor colorWithDeviceRed: color == 1 green: color == 2 blue: color == 3 alpha: 1] set]; NSRectFill(r); }
@end
static BOOL fakeKey;
@interface KeyWindow : NSWindow @end
@implementation KeyWindow
- (BOOL) isKeyWindow { return fakeKey; }
@end
@interface Key : NSControl { @public int draws; } @end
@implementation Key
- (void) drawRect: (NSRect) r { draws++; [[NSColor redColor] set]; NSRectFill(r); }
@end
@interface Smaller : CALayer @end
@implementation Smaller
- (CGRect) bounds { return CGRectInset([super bounds], 0.5, 0.5); }
- (void) drawInContext: (CGContextRef) c { CGContextSetRGBFillColor(c, 1, 0, 0, 1); CGContextFillRect(c, [self bounds]); }
@end
@interface CellView : NSView { @public int draws; NSButtonCell *cell; } @end
@implementation CellView
- (void) drawRect: (NSRect) r { draws++; [cell drawWithFrame: [self bounds] inView: self]; }
@end
@interface CALayer (Probe) - (id) _contentsForRendering: (CGRect *) rect; @end
@interface Sizer : NSObject { @public CALayer *inner; CGFloat wanted; } @end
@implementation Sizer
- (void) layoutSublayersOfLayer: (CALayer *) layer { [inner setBounds: [layer bounds]]; [layer setBounds: CGRectMake(0, 0, wanted, 10)]; }
@end
@interface Rows : NSView { @public int colors[100]; } @end
@implementation Rows
- (BOOL) isFlipped { return YES; }
- (void) drawRect: (NSRect) r {
    for (int i = 0; i < 100; i++) {
        NSRect row = NSIntersectionRect(NSMakeRect(0, i * 20, [self bounds].size.width, 20), r);
        if (NSIsEmptyRect(row)) continue;
        [[NSColor colorWithDeviceRed: colors[i] == 1 green: colors[i] == 2 blue: colors[i] == 3 alpha: 1] set]; NSRectFill(row);
    }
}
@end
@interface Updating : NSView { @public int updates; } @end
@implementation Updating
- (BOOL) wantsUpdateLayer { return YES; }
- (void) updateLayer { updates++; }
@end
// 1 red, 2 green, 3 blue, 0 nothing, at a point of the view (y down from its top)
static int pixel(NSView *v, int x, int y) {
    CGImageRef image = (CGImageRef) [[v layer] contents];
    if (image == NULL) return 0;
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    unsigned *p = calloc(w * h, 4);
    CGColorSpaceRef s = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(p, w, h, 8, w * 4, s, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), image);
    double k = w / [v bounds].size.width;
    unsigned v0 = p[(size_t) (y * k + 1) * w + (size_t) (x * k + 1)];
    CGContextRelease(c); CGColorSpaceRelease(s); free(p);
    return v0 >> 24 < 128 ? 0 : (v0 >> 16 & 255) > 128 ? 1 : (v0 >> 8 & 255) > 128 ? 2 : (v0 & 255) > 128 ? 3 : 9;
}
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSWindow *w = [[KeyWindow alloc] initWithContentRect: NSMakeRect(100, 100, 400, 400) styleMask: NSTitledWindowMask backing: NSBackingStoreBuffered defer: NO];
        Plain *box = [[Plain alloc] initWithFrame: NSMakeRect(0, 0, 400, 400)];
        box->color = 3;
        [box setWantsLayer: YES];
        [w setContentView: box];
        Plain *child = [[Plain alloc] initWithFrame: NSMakeRect(20, 20, 100, 100)];
        child->color = 1;
        [box addSubview: child];
        [w orderFront: nil];
        [w displayIfNeeded];
        check(pixel(child, 50, 50) == 1, "a new view is drawn");
        int n = child->draws;
        [box setNeedsDisplay: YES]; [w displayIfNeeded];
        check(child->draws == n, "marking the superview leaves a valid subview alone");
        [box setNeedsDisplay: YES]; [box display];
        check(child->draws > n, "an explicit display draws the subviews");
        [child setHidden: YES]; [w displayIfNeeded];
        child->color = 2; [child setNeedsDisplay: YES]; [w displayIfNeeded];
        [child setHidden: NO]; [w displayIfNeeded];
        check(pixel(child, 50, 50) == 2, "changed while hidden, shown again");
        [child setHidden: YES]; [w displayIfNeeded];
        child->color = 1; [child setNeedsDisplayInRect: NSMakeRect(40, 40, 20, 20)]; [w displayIfNeeded];
        [child setHidden: NO]; [w displayIfNeeded];
        check(pixel(child, 50, 50) == 1, "a part changed while hidden, shown again");
        Updating *u = [[Updating alloc] initWithFrame: NSMakeRect(150, 20, 100, 100)];
        [box addSubview: u]; [w displayIfNeeded];
        [u setHidden: YES]; [w displayIfNeeded]; n = u->updates;
        [u setNeedsDisplay: YES]; [w displayIfNeeded]; [u setHidden: NO]; [w displayIfNeeded];
        check(u->updates > n, "a view that updates its layer, marked while hidden");
        n = u->updates; [box setNeedsDisplay: YES]; [w displayIfNeeded];
        check(u->updates == n, "and left alone when it is up to date");
        Plain *fresh = [[Plain alloc] initWithFrame: NSMakeRect(20, 150, 100, 200)];
        fresh->color = 2; [box addSubview: fresh]; [fresh setNeedsDisplay: NO];
        [box setNeedsDisplay: NO];
        [box setNeedsDisplayInRect: NSMakeRect(20, 150, 100, 10)]; [box setNeedsDisplayInRect: NSMakeRect(20, 340, 100, 10)]; [w displayIfNeeded];
        [box setNeedsDisplay: YES]; [w displayIfNeeded];
        check(pixel(fresh, 50, 100) == 2 && pixel(fresh, 50, 5) == 2 && pixel(fresh, 50, 195) == 2, "two separate parts first, then all of it");
        NSScrollView *sv = [[NSScrollView alloc] initWithFrame: NSMakeRect(150, 150, 200, 200)];
        Rows *rows = [[Rows alloc] initWithFrame: NSMakeRect(0, 0, 180, 2000)];
        for (int i = 0; i < 100; i++) rows->colors[i] = 1;
        [sv setDocumentView: rows]; [box addSubview: sv]; [w displayIfNeeded];
        NSClipView *clip = [sv contentView];
        [clip scrollToPoint: NSMakePoint(0, 0)]; [sv reflectScrolledClipView: clip]; [w displayIfNeeded];
        check(pixel(rows, 50, 50) == 1, "a row of a scrolled view is drawn");
        [clip scrollToPoint: NSMakePoint(0, 1000)]; [sv reflectScrolledClipView: clip]; [w displayIfNeeded];
        check(pixel(rows, 50, 1050) == 1, "a row scrolled to is drawn");
        rows->colors[2] = 2; [rows setNeedsDisplayInRect: NSMakeRect(0, 40, 180, 20)]; [w displayIfNeeded];
        [clip scrollToPoint: NSMakePoint(0, 0)]; [sv reflectScrolledClipView: clip]; [w displayIfNeeded];
        check(pixel(rows, 50, 50) == 2, "a row changed out of sight, scrolled back");
        for (int y = 0; y <= 1800; y += 130) { [clip scrollToPoint: NSMakePoint(0, y)]; [sv reflectScrolledClipView: clip]; [w displayIfNeeded]; if (pixel(rows, 50, y + 10) == 0 || pixel(rows, 50, y + 170) == 0) { check(0, "a gap while scrolling"); break; } }
        [child setFrameSize: NSMakeSize(120, 90)]; child->color = 3; [w displayIfNeeded];
        check(pixel(child, 110, 80) == 3, "a resized view is drawn at its new size");
        [child retain]; [child removeFromSuperview]; [w displayIfNeeded]; child->color = 2; [box addSubview: child]; [w displayIfNeeded];
        check(pixel(child, 50, 50) == 2, "a view taken out and put back");
        // key window: a control below an unmarked container is drawn again
        Key *key = [[Key alloc] initWithFrame: NSMakeRect(20, 370, 60, 20)];
        Plain *other = [[Plain alloc] initWithFrame: NSMakeRect(90, 370, 60, 20)]; other->color = 1;
        [box addSubview: key]; [box addSubview: other]; [w displayIfNeeded];
        n = key->draws; int m = other->draws;
        [w makeKeyWindow]; fakeKey = YES; [box setNeedsDisplay: YES]; [w displayIfNeeded];
        check(key->draws > n && other->draws == m, "a control is drawn again in the key window, another view is not");
        n = key->draws; [box setNeedsDisplay: YES]; [w displayIfNeeded];
        check(key->draws == n, "and only once");
        CellView *cells = [[CellView alloc] initWithFrame: NSMakeRect(160, 370, 80, 24)];
        cells->cell = [[NSButtonCell alloc] initTextCell: @"OK"]; [cells->cell setBezelStyle: NSRoundedBezelStyle]; [cells->cell setKeyEquivalent: @"\r"];
        [box addSubview: cells]; [w displayIfNeeded];
        n = cells->draws; fakeKey = NO; [box setNeedsDisplay: YES]; [w displayIfNeeded];
        check(cells->draws > n, "a view that draws a button cell follows the key window");
        fakeKey = YES;
        // half out of sight, then moved into it
        Plain *part = [[Plain alloc] initWithFrame: NSMakeRect(-50, 300, 100, 40)]; part->color = 2;
        [box addSubview: part]; [w displayIfNeeded];
        [part setFrameOrigin: NSMakePoint(120, 300)]; [w displayIfNeeded];
        check(pixel(part, 10, 10) == 2 && pixel(part, 90, 10) == 2, "a view moved into sight is drawn completely");
        Plain *outside = [[Plain alloc] initWithFrame: NSMakeRect(-200, 300, 100, 40)]; outside->color = 3;
        [box addSubview: outside]; [w displayIfNeeded];
        [outside setFrameOrigin: NSMakePoint(230, 300)]; [w displayIfNeeded];
        check(pixel(outside, 10, 10) == 3 && pixel(outside, 90, 10) == 3, "a view that was wholly out of sight");
        n = part->draws; [part setFrameOrigin: NSMakePoint(130, 300)]; [w displayIfNeeded];
        check(part->draws == n, "moving a drawn view draws nothing");
        // a layer whose layout sizes the layer after placing its sublayer: right after every change, not every second one
        Sizer *sizer = [[Sizer alloc] init]; CALayer *outer = [CALayer layer], *inner = [CALayer layer];
        [outer addSublayer: inner]; [outer setDelegate: sizer]; sizer->inner = inner;
        BOOL good = YES;
        for (int i = 1; i <= 6; i++) {
            sizer->wanted = i * 10; [outer setNeedsLayout];
            for (int k = 0; k < 4; k++) [outer layoutIfNeeded];
            if ([inner bounds].size.width != i * 10) { good = NO; printf("DISPLAY_PROBE   change %d: inner %g\n", i, [inner bounds].size.width); }
        }
        check(good, "a layer sized by its own layout");
        // an image with bitmaps for two scales, shown at 1.25
        NSImage *image = [[NSImage alloc] initWithSize: NSMakeSize(66, 22)];
        for (int i = 0; i < 2; i++) {
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes: NULL pixelsWide: i ? 82 : 66 pixelsHigh: i ? 27 : 22 bitsPerSample: 8 samplesPerPixel: 4 hasAlpha: YES isPlanar: NO
                                                                        colorSpaceName: NSDeviceRGBColorSpace bytesPerRow: 0 bitsPerPixel: 0];
            [rep setSize: NSMakeSize(66, 22)]; [image addRepresentation: rep];
        }
        CALayer *shown = [CALayer layer]; [shown setBounds: CGRectMake(0, 0, 66, 22)]; [shown setContentsScale: 1.25]; [shown setContents: (id) image];
        CGRect rect = [shown bounds];
        CGImageRef made = (CGImageRef) [shown _contentsForRendering: &rect];
        check((id) made != (id) image && CGImageGetWidth(made) == 82, "an image for two scales in a layer of 1.25");
        check((CGImageRef) [shown _contentsForRendering: &rect] == made, "made once");
        [shown setContentsGravity: @"center"]; [shown setContentsScale: 2];
        made = (CGImageRef) [shown _contentsForRendering: &rect];
        check((id) made != (id) image && CGImageGetWidth(made) == 132 && CGImageGetHeight(made) == 44, "centered, at a scale it has no bitmap for");
        [shown setContentsScale: 1.25]; [shown setContentsGravity: @"resize"]; [image recache];
        check((CGImageRef) [shown _contentsForRendering: &rect] != NULL, "after a change of the image");
        // large fills: what is there must show through where the blend mode says so
        {
            static unsigned px[100 * 100];
            CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
            CGContextRef c = CGBitmapContextCreate(px, 100, 100, 8, 400, rgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
            struct { CGBlendMode mode; double red, alpha; int expect; const char *what; } fills[] = {
                {kCGBlendModeDestinationOver, 1, 1, 64, "white behind a picture"}, {kCGBlendModeMultiply, 1, 1, 64, "white multiplied"}, {kCGBlendModeDarken, 1, 1, 64, "white darkens"},
                {kCGBlendModeNormal, 1, 1, 255, "white over it"}, {kCGBlendModeCopy, 0, 0, 0, "cleared"}, {kCGBlendModeNormal, 1, 0.5, 160, "half white over it"}};
            for (unsigned i = 0; i < sizeof fills / sizeof *fills; i++) {
                CGContextSetBlendMode(c, kCGBlendModeCopy); CGContextSetRGBFillColor(c, 0.25, 0.25, 0.25, 1); CGContextFillRect(c, CGRectMake(0, 0, 100, 100));
                CGContextSetBlendMode(c, fills[i].mode); CGContextSetRGBFillColor(c, fills[i].red, fills[i].red, fills[i].red, fills[i].alpha); CGContextFillRect(c, CGRectMake(0, 0, 100, 90.5));
                int got = px[50 * 100 + 50] >> 16 & 255;
                check(abs(got - fills[i].expect) <= 2, fills[i].what);
            }
            CGContextRelease(c); CGColorSpaceRelease(rgb);
        }
        // a program's layer that reports other bounds than it was given: drawn with the given ones
        Smaller *smaller = [Smaller layer]; [smaller setContentsScale: 1.25]; [smaller setBounds: CGRectMake(0, 0, 72, 26)]; [smaller setNeedsDisplay]; [smaller displayIfNeeded];
        check(CGImageGetWidth((CGImageRef) [smaller contents]) == 90 && CGImageGetHeight((CGImageRef) [smaller contents]) == 33, "a layer class with a bounds getter of its own");
    }
    printf("DISPLAY_PROBE %d failures\n", fails);
    fflush(stdout); exit(fails ? 1 : 100);
}
