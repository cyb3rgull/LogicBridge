#import <AppKit/NSTitlebarAccessoryViewController.h>
#import <AppKit/NSScrollEdgeEffectStyle.h>
#import <AppKit/NSView.h>
#import <AppKit/NSApplication.h>
#import <AppKit/NSWindow.h>

@interface NSWindow (LBAccessories)
- (void) _lbLayoutTitlebarAccessories;
@end

// Private AppKit titlebar container views queried by class name (e.g.
// NSClassFromString(@"NSTitlebarContainerView")).
__attribute__((visibility("default")))
@interface NSTitlebarContainerView : NSView
@end

@implementation NSTitlebarContainerView
@end

__attribute__((visibility("default")))
@interface NSTitlebarView : NSView
@end

@implementation NSTitlebarView
@end

@implementation NSTitlebarAccessoryViewController

@synthesize preferredScrollEdgeEffectStyle = _preferredScrollEdgeEffectStyle;
@synthesize automaticallyAdjustsSize = _automaticallyAdjustsSize;
@synthesize hidden = _hidden;
@synthesize fullScreenMinHeight = _fullScreenMinHeight;
@synthesize layoutAttribute = _layoutAttribute;

// LogicBridge (R562): the window makes room for a bar that is shown, and takes it back from one that is hidden (Logic's toolbar).
- (void) setHidden: (BOOL) hidden {
    if (_hidden == hidden)
        return;
    _hidden = hidden;
    for (NSWindow *window in [NSApp windows])
        if ([[window titlebarAccessoryViewControllers] containsObject: self])
            [window _lbLayoutTitlebarAccessories];
}

- (void) dealloc {
    [_preferredScrollEdgeEffectStyle release];
    [super dealloc];
}

- (instancetype) initWithNibName: (NSString *) name bundle: (NSBundle *) bundle {
    if ((self = [super initWithNibName: name bundle: bundle])) {
        _automaticallyAdjustsSize = YES;
        _hidden = NO;
        _fullScreenMinHeight = 0;
        _layoutAttribute = NSLayoutAttributeBottom;
    }
    return self;
}

// The archived properties aren't decoded: the defaults apply.
- (instancetype) initWithCoder: (NSCoder *) coder {
    if ((self = [super initWithCoder: coder])) {
        _automaticallyAdjustsSize = YES;
        _hidden = NO;
        _fullScreenMinHeight = 0;
        _layoutAttribute = NSLayoutAttributeBottom;
    }
    return self;
}

@end
