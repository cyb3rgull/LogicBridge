// LogicBridge additions to Darling's WebKit framework.
// AppKit-era nibs configure WKWebView through the legacy KVC key "drawsBackground" (WKWebView keeps
// -drawsBackground/-setDrawsBackground: on macOS for exactly that). The value is stored; without a web engine
// nothing is painted either way (WKUnavailableWebViewBackend fails every navigation with an NSError).
#import <WebKit/WKWebView.h>
#import <objc/runtime.h>

static char kDrawsBackgroundKey;

@interface WKWebView (LBLegacyKVC)
@end
@implementation WKWebView (LBLegacyKVC)
- (BOOL)drawsBackground {
    NSNumber *value = objc_getAssociatedObject(self, &kDrawsBackgroundKey);
    return value == nil ? YES : [value boolValue];
}
- (void)setDrawsBackground:(BOOL)flag {
    objc_setAssociatedObject(self, &kDrawsBackgroundKey, [NSNumber numberWithBool:flag], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
- (BOOL)_drawsBackground { return [self drawsBackground]; }
- (void)_setDrawsBackground:(BOOL)flag { [self setDrawsBackground:flag]; }
@end
