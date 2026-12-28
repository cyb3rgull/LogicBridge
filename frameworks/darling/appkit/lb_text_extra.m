// LogicBridge: text system API that Logic's toolkit uses and the guest text system does not have yet.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

@interface NSLayoutManager (LBTextExtra)
@end

@implementation NSLayoutManager (LBTextExtra)

// The typesetter behaviour (compatibility level of line metrics). The value is kept and returned; this layout manager
// has one behaviour (the current one), so older compatibility levels are not reproduced.
static char LBTypesetterBehaviorKey;
- (void)setTypesetterBehavior:(NSTypesetterBehavior)behavior
{
    objc_setAssociatedObject(self, &LBTypesetterBehaviorKey, [NSNumber numberWithInteger:behavior], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
- (NSTypesetterBehavior)typesetterBehavior
{
    NSNumber *value = objc_getAssociatedObject(self, &LBTypesetterBehaviorKey);
    return value != nil ? (NSTypesetterBehavior)[value integerValue] : NSTypesetterLatestBehavior;
}

@end
