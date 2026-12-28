// LogicBridge: NSBrowser's path separator (documented API, missing in the AppKit base). The value is kept and answered;
// the base's -path/-setPath: still use "/" (its default), which is what Logic's library browser sets as well.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

@implementation NSBrowser (LBPathSeparator)

static char separatorKey;

- (NSString *) pathSeparator {
    NSString *separator = objc_getAssociatedObject(self, &separatorKey);
    return separator != nil ? separator : @"/";
}

- (void) setPathSeparator: (NSString *) separator {
    if (separator != nil && ![separator isEqualToString: @"/"])
        NSLog(@"LB_BROWSER path separator \"%@\" is kept but -path still uses \"/\"", separator);
    objc_setAssociatedObject(self, &separatorKey, separator, OBJC_ASSOCIATION_COPY);
}

// The path from the first column up to, but not including, `column`: the titles of the selected cells, each preceded by
// the path separator (documented NSBrowser API; missing in the AppKit base, used by Logic's library browser).
- (NSString *) pathToColumn: (NSInteger) column {
    NSMutableString *path = [NSMutableString string];
    NSString *separator = [self pathSeparator];
    NSInteger last = [self lastColumn];
    for (NSInteger i = 0; i < column && i <= last; i++) {
        id cell = [self selectedCellInColumn: i];
        if (cell == nil)
            break;
        [path appendString: separator];
        [path appendString: [cell stringValue] ?: @""];
    }
    return path;
}

// The path to the last column with a selection (documented NSBrowser API; the AppKit base only has -setPath:).
- (NSString *) path {
    return [self pathToColumn: [self lastColumn] + 1];
}

@end
