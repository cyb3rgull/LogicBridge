// LogicBridge: NSWindow API that Logic uses and darling-cocotron's NSWindow does not have yet.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

@interface NSWindow (LBWindowExtra)
@end

@implementation NSWindow (LBWindowExtra)

// Private AppKit property (selector observed in Logic's document window setup): whether the title bar stays
// transparent in full screen. The value is kept; this backend draws native Windows title bars, which have no
// transparent mode, so it has no visible effect.
static char LBTitlebarTransparentFullscreenKey;
- (void)setTitlebarAppearsTransparentWhenFullscreen:(BOOL)flag
{
    objc_setAssociatedObject(self, &LBTitlebarTransparentFullscreenKey, flag ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
- (BOOL)titlebarAppearsTransparentWhenFullscreen
{
    return objc_getAssociatedObject(self, &LBTitlebarTransparentFullscreenKey) != nil;
}

@end
