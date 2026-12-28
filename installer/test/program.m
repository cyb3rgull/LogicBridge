// program.m: a small program of our own that stands in for Logic Pro in the test packages. It shows a window with text, writes down how the world looks from
// inside (folders, language, fonts, arguments), saves a project the way Logic does and ends by itself.
#import <AppKit/AppKit.h>
#include <stdio.h>
#include <stdlib.h>
@interface Page : NSView
@end
@implementation Page
- (BOOL) isFlipped { return YES; }
- (void) drawRect: (NSRect) r {
    [[NSColor colorWithCalibratedWhite: .16 alpha: 1] set]; NSRectFill([self bounds]); CGFloat y = 12; NSColor *white = [NSColor colorWithCalibratedWhite: .92 alpha: 1];
    NSString *words = @"Smart Controls  Quick Help  Tempo 120,0000  Beibehalten  4/4  Cmaj  Größe  Region: MIDI-Standardwerte  0123456789";
    struct { CGFloat size, weight; } rows[] = {{9, 0}, {10, 0}, {11, 0}, {11, .23}, {11, .4}, {12, 0}, {13, 0}, {13, .3}, {13, .4}, {15, 0}, {20, .4}, {26, -.4}};
    for (unsigned i = 0; i < sizeof rows / sizeof *rows; i++) { NSFont *f = [NSFont systemFontOfSize: rows[i].size weight: rows[i].weight]; [words drawAtPoint: NSMakePoint(14, y) withAttributes: [NSDictionary dictionaryWithObjectsAndKeys: f, @"NSFont", white, @"NSColor", nil]]; y += rows[i].size * 1.6; }
    [@"monospaced digits 01:02:03.456  1 1 1 1" drawAtPoint: NSMakePoint(14, y) withAttributes: [NSDictionary dictionaryWithObjectsAndKeys: [NSFont monospacedDigitSystemFontOfSize: 14 weight: 0], @"NSFont", white, @"NSColor", nil]];
}
@end
#define STEP(t) (fprintf(stderr, "SETUP_TEST %s\n", t), fflush(stderr))
static NSString *at(NSString *p) { return [NSHomeDirectory() stringByAppendingPathComponent: p]; }
@interface Guide : NSObject { NSWindow *window; NSMutableDictionary *facts; }
@end
@implementation Guide
- (void) applicationDidFinishLaunching: (NSNotification *) n {
    STEP("launched");
    window = [[NSWindow alloc] initWithContentRect: NSMakeRect(200, 200, 900, 420) styleMask: 15 backing: NSBackingStoreBuffered defer: NO]; [window setTitle: @"Setup test"]; Page *page = [[[Page alloc] initWithFrame: NSMakeRect(0, 0, 900, 420)] autorelease]; [window setContentView: page]; [window makeKeyAndOrderFront: nil]; STEP("window");
    [self performSelector: @selector(look) withObject: nil afterDelay: 1.5];
}
- (BOOL) application: (NSApplication *) a openFile: (NSString *) f { fprintf(stderr, "SETUP_TEST open %s\n", [f UTF8String]); return YES; }
- (void) look {
    STEP("look");
    facts = [NSMutableDictionary new]; NSFileManager *fm = [NSFileManager defaultManager]; NSView *page = [window contentView];
    [facts setObject: [[NSProcessInfo processInfo] arguments] forKey: @"arguments"]; [facts setObject: NSHomeDirectory() forKey: @"home"]; [facts setObject: NSUserName() forKey: @"user"];
    [facts setObject: [NSLocale preferredLanguages] forKey: @"languages"]; [facts setObject: [[NSBundle mainBundle] preferredLocalizations] forKey: @"localizations"]; [facts setObject: [[NSBundle mainBundle] bundlePath] forKey: @"bundle"];
    [facts setObject: [fm contentsOfDirectoryAtPath: at(@"Music/Logic") error: NULL] ?: [NSArray array] forKey: @"projects"];
    // (only whether they can be read: what lies there is nobody's business)
    for (NSString *d in [NSArray arrayWithObjects: @"Documents", @"Desktop", @"Downloads", nil]) [facts setObject: [fm contentsOfDirectoryAtPath: at(d) error: NULL] ? @"readable" : @"not there" forKey: d];
    NSFont *f = [NSFont systemFontOfSize: 13]; [facts setObject: [NSString stringWithFormat: @"%@ / %@ / %.3f", [f fontName], [f familyName], [@"IR Offset: Quality" sizeWithAttributes: [NSDictionary dictionaryWithObject: f forKey: @"NSFont"]].width] forKey: @"system font"];
    [facts setObject: [NSString stringWithFormat: @"%.3f %.3f %.3f %.3f", [f ascender], [f descender], [f capHeight], [f xHeight]] forKey: @"system font lines"];
    NSBitmapImageRep *b = [page bitmapImageRepForCachingDisplayInRect: [page bounds]]; [page cacheDisplayInRect: [page bounds] toBitmapImageRep: b]; [[b representationUsingType: NSPNGFileType properties: [NSDictionary dictionary]] writeToFile: at(@"Library/look.png") atomically: YES];
    STEP("picture");
    // the project it was started with is saved, and a new one beside it (written apart and then renamed, as Logic does it)
    NSArray *a = [[NSProcessInfo processInfo] arguments]; NSString *song = [a count] > 1 ? [a lastObject] : nil; if (song && getenv("LB_TEST_SAVE")) [facts setObject: [NSNumber numberWithBool: [@"saved" writeToFile: [song stringByAppendingPathComponent: @"Alternatives/000/ProjectData"] atomically: YES]] forKey: @"saved"];
    if (getenv("LB_TEST_SAVE")) { NSString *t = at(@"Music/Logic/.part"), *p = at(@"Music/Logic/Written.logicx"); [fm createDirectoryAtPath: [t stringByAppendingPathComponent: @"Alternatives/000"] withIntermediateDirectories: YES attributes: nil error: NULL]; [@"new" writeToFile: [t stringByAppendingPathComponent: @"Alternatives/000/ProjectData"] atomically: YES]; [facts setObject: [NSNumber numberWithBool: [fm moveItemAtPath: t toPath: p error: NULL]] forKey: @"moved"]; }
    [[NSUserDefaults standardUserDefaults] setObject: @"yes" forKey: @"kept"]; [[NSUserDefaults standardUserDefaults] synchronize];
    [[facts description] writeToFile: at(@"Library/facts.txt") atomically: YES encoding: NSUTF8StringEncoding error: NULL]; STEP("facts written");
    [NSApp performSelector: @selector(terminate:) withObject: nil afterDelay: 6];
}
@end
int main(void) { @autoreleasepool { STEP("main"); [NSApplication sharedApplication]; STEP("application"); [NSApp setDelegate: [Guide new]]; [NSApp run]; } return 0; }
