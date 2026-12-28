// Number formatters of nibs keep what was set in Interface Builder. -[NSNumberFormatter initWithCoder:] read the old, sequential form only; from a
// nib it returned a formatter with nothing set: fields of the bounce, project and sampler windows (94 nibs of Logic, 626 formatters) had no unit, the
// wrong number of digits and no limits ("6.000000" for "6 semi" in the Auto Sampler).
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
static id (*sInit)(id, SEL, id);
static Class sSelf;
static id send1(id o, const char *sel, id a) { return ((id (*)(id, SEL, id)) objc_msgSend)(o, sel_registerName(sel), a); }
// The formatter's own setters: a subclass is not set up yet, and is not asked on macOS either.
static void setOn(Class whose, id self, CFStringRef key, id value) {
    char name[96], setter[104], type[8] = "";
    if (value == nil || !CFStringGetCString(key, name, sizeof name, kCFStringEncodingASCII) || name[0] == 0) return;
    snprintf(setter, sizeof setter, "set%c%s:", name[0] >= 'a' && name[0] <= 'z' ? name[0] - 32 : name[0], name + 1);
    SEL sel = sel_registerName(setter);
    Method m = class_getInstanceMethod(whose, sel);
    if (m == NULL) return;
    method_getArgumentType(m, 2, type, sizeof type);
    IMP imp = method_getImplementation(m);
    if (type[0] == '@') ((void (*)(id, SEL, id)) imp)(self, sel, value);
    else if (CFGetTypeID((CFTypeRef) value) != CFNumberGetTypeID() && CFGetTypeID((CFTypeRef) value) != CFBooleanGetTypeID()) return;
    else if (type[0] == 'c' || type[0] == 'B') ((void (*)(id, SEL, BOOL)) imp)(self, sel, ((BOOL (*)(id, SEL)) objc_msgSend)(value, sel_registerName("boolValue")));
    else if (strchr("iIlLqQsS", type[0])) {
        long n = ((long (*)(id, SEL)) objc_msgSend)(value, sel_registerName("longValue"));
        if (n >= 0 && n < 1000000) ((void (*)(id, SEL, long)) imp)(self, sel, n);   // (two thousand million digits: no limit)
    }
}
static void set(id self, CFStringRef key, id value) { setOn(sSelf, self, key, value); }
static void setAll(const void *key, const void *value, void *self) {
    static const CFStringRef before[] = {CFSTR("formatterBehavior"), CFSTR("numberStyle"), CFSTR("locale"), CFSTR("positiveFormat"), CFSTR("negativeFormat")};
    for (unsigned i = 0; i < sizeof before / sizeof *before; i++) if (CFEqual(key, before[i])) return;
    set((id) self, (CFStringRef) key, (id) value);
}
static id formatterInit(id self, SEL cmd, id coder) {
    self = sInit(self, cmd, coder);
    if (self == nil || !((BOOL (*)(id, SEL)) objc_msgSend)(coder, sel_registerName("allowsKeyedCoding"))) return self;
    id attributes = send1(coder, "decodeObjectForKey:", (id) CFSTR("NS.attributes"));
    if (attributes != nil && CFGetTypeID((CFTypeRef) attributes) == CFDictionaryGetTypeID()) {
        // The style and the patterns first: they set what the rest then says more exactly.
        CFStringRef first[] = {CFSTR("formatterBehavior"), CFSTR("numberStyle"), CFSTR("locale"), CFSTR("positiveFormat"), CFSTR("negativeFormat")};
        for (unsigned i = 0; i < sizeof first / sizeof *first; i++) set(self, first[i], (id) CFDictionaryGetValue((CFDictionaryRef) attributes, first[i]));
        CFDictionaryApplyFunction((CFDictionaryRef) attributes, setAll, self);
        return self;
    }
    // nibs from before Mac OS X 10.4
    static const char *const old[][2] = {{"NS.positiveformat", "positiveFormat"}, {"NS.negativeformat", "negativeFormat"}, {"NS.decimal", "decimalSeparator"}, {"NS.thousand", "thousandSeparator"},
                                         {"NS.zero", "attributedStringForZero"}, {"NS.nil", "attributedStringForNil"}, {"NS.nan", "attributedStringForNotANumber"}, {"NS.min", "minimum"}, {"NS.max", "maximum"}};
    static const char *const flags[][2] = {{"NS.hasthousands", "hasThousandSeparators"}, {"NS.localized", "localizesFormat"}, {"NS.allowsfloats", "allowsFloats"}};
    for (unsigned i = 0; i < sizeof old / sizeof *old + sizeof flags / sizeof *flags; i++) {
        const BOOL flag = i >= sizeof old / sizeof *old;
        const char *const *pair = flag ? flags[i - sizeof old / sizeof *old] : old[i];
        CFStringRef from = CFStringCreateWithCString(NULL, pair[0], kCFStringEncodingASCII), to = CFStringCreateWithCString(NULL, pair[1], kCFStringEncodingASCII);
        if (((BOOL (*)(id, SEL, CFStringRef)) objc_msgSend)(coder, sel_registerName("containsValueForKey:"), from)) {
            if (flag) set(self, to, (id) (((BOOL (*)(id, SEL, CFStringRef)) objc_msgSend)(coder, sel_registerName("decodeBoolForKey:"), from) ? kCFBooleanTrue : kCFBooleanFalse));
            else set(self, to, send1(coder, "decodeObjectForKey:", (id) from));
        }
        CFRelease(from); CFRelease(to);
    }
    return self;
}
// Date formatters had no -initWithCoder: at all and gave "" for every date (the save dates of Logic's project alternatives, R562).
static Class sDate;
static void setDate(const void *key, const void *value, void *self) {
    if (!CFEqual(key, CFSTR("formatterBehavior")) && !CFEqual(key, CFSTR("locale"))) setOn(sDate, (id) self, (CFStringRef) key, (id) value);
}
static id dateFormatterInit(id self, SEL cmd, id coder) {
    self = ((id (*)(id, SEL)) class_getMethodImplementation(sDate, sel_registerName("init")))(self, sel_registerName("init"));
    if (self == nil || !((BOOL (*)(id, SEL)) objc_msgSend)(coder, sel_registerName("allowsKeyedCoding"))) return self;
    id attributes = send1(coder, "decodeObjectForKey:", (id) CFSTR("NS.attributes")), format = send1(coder, "decodeObjectForKey:", (id) CFSTR("NS.format"));
    BOOL styled = NO;
    if (attributes != nil && CFGetTypeID((CFTypeRef) attributes) == CFDictionaryGetTypeID()) {
        CFDictionaryRef all = (CFDictionaryRef) attributes;
        setOn(sDate, self, CFSTR("formatterBehavior"), (id) CFDictionaryGetValue(all, CFSTR("formatterBehavior")));
        setOn(sDate, self, CFSTR("locale"), (id) CFDictionaryGetValue(all, CFSTR("locale")));
        CFDictionaryApplyFunction(all, setDate, self);
        styled = CFDictionaryContainsKey(all, CFSTR("dateStyle")) || CFDictionaryContainsKey(all, CFSTR("timeStyle"));
    }
    // With a style the text follows the user's language; the pattern beside it is the one of the computer the nib was made on.
    if (!styled && format != nil && CFGetTypeID((CFTypeRef) format) == CFStringGetTypeID()) setOn(sDate, self, CFSTR("dateFormat"), format);
    return self;
}
__attribute__((constructor)) static void LBInstallNibFormatter(void) {
    if ((sDate = objc_getClass("NSDateFormatter")) && !getenv("LB_NO_NIB_FORMATTER")) class_addMethod(sDate, sel_registerName("initWithCoder:"), (IMP) dateFormatterInit, "@@:@");
    Method m = (sSelf = objc_getClass("NSNumberFormatter")) ? class_getInstanceMethod(sSelf, sel_registerName("initWithCoder:")) : NULL;
    if (m && !getenv("LB_NO_NIB_FORMATTER")) sInit = (id (*)(id, SEL, id)) method_setImplementation(m, (IMP) formatterInit);
}
