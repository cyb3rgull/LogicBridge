// LogicBridge: private NSView methods that Logic's own view classes call.
#import <AppKit/AppKit.h>

@interface NSObject (LBKeyViewPosition)
+ (NSArray *) sortedKeyViewPositionsWithView: (NSView *) view;
- (NSView *) view;
@end

@implementation NSView (LBPrivate)

// Builds the default key view loop of this view's subtree (the geometric order a window uses for its content view):
// the view, then its descendants row by row, and from the last one back to the view.
- (void) _setDefaultKeyViewLoop {
    Class positions = NSClassFromString(@"_NSKeyViewPosition");
    if (positions == Nil)
        return;
    NSArray *sorted = [positions sortedKeyViewPositionsWithView: self];
    NSUInteger count = [sorted count];
    for (NSUInteger i = 0; i < count; i++) {
        NSView *view = [[sorted objectAtIndex: i] view];
        NSView *next = [[sorted objectAtIndex: (i + 1) % count] view];
        if (view != next)
            [view setNextKeyView: next];
    }
}

@end
