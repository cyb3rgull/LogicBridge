// LogicBridge R583: data and text that a subclass of NSKeyedArchiver has written.
//
// NSData and NSString store themselves as NS.data and NS.string only when the archiver is NSKeyedArchiver itself; for any other keyed coder, a subclass
// of NSKeyedArchiver among them, macOS writes plain NS.bytes. Foundation took every NSKeyedUnarchiver for a sign of the first form, found no NS.data
// and made an empty object, without a word. Logic writes the styles of its Session Players with such a subclass (MAStableKeyedArchiver): all of their
// scripts came out empty, so the Bass Player and the Keyboard Player played nothing and the Drummer left out whole bars. What counts is the key that is there.
#import <objc/runtime.h>
#import <objc/message.h>
static id (*sData)(id, SEL, id), (*sString)(id, SEL, id);
static const void *archivedBytes(id coder, id key, unsigned long *length) {   // NULL: not stored in this form
    if (!((BOOL (*)(id, SEL)) objc_msgSend)(coder, sel_registerName("allowsKeyedCoding"))) return NULL;
    SEL has = sel_registerName("containsValueForKey:");
    if (((BOOL (*)(id, SEL, id)) objc_msgSend)(coder, has, key) || !((BOOL (*)(id, SEL, id)) objc_msgSend)(coder, has, @"NS.bytes")) return NULL;
    const void *bytes = ((const void *(*)(id, SEL, id, unsigned long *)) objc_msgSend)(coder, sel_registerName("decodeBytesForKey:returnedLength:"), @"NS.bytes", length);
    return bytes ? bytes : (*length = 0, "");
}
static id dataWithCoder(id self, SEL cmd, id coder) {
    unsigned long length = 0;
    const void *bytes = archivedBytes(coder, @"NS.data", &length);
    return bytes ? ((id (*)(id, SEL, const void *, unsigned long)) objc_msgSend)(self, sel_registerName("initWithBytes:length:"), bytes, length) : sData(self, cmd, coder);
}
static id stringWithCoder(id self, SEL cmd, id coder) {
    unsigned long length = 0;
    const void *bytes = archivedBytes(coder, @"NS.string", &length);
    return bytes ? ((id (*)(id, SEL, const void *, unsigned long, unsigned long)) objc_msgSend)(self, sel_registerName("initWithBytes:length:encoding:"), bytes, length, 4) : sString(self, cmd, coder);
}
__attribute__((constructor)) static void LBInstallArchivedBytes(void) {
    SEL s = sel_registerName("initWithCoder:");
    Class data = objc_getClass("NSData"), string = objc_getClass("NSString");
    Method d = data ? class_getInstanceMethod(data, s) : NULL, t = string ? class_getInstanceMethod(string, s) : NULL;
    if (d) sData = (id (*)(id, SEL, id)) method_setImplementation(d, (IMP) dataWithCoder);
    if (t) sString = (id (*)(id, SEL, id)) method_setImplementation(t, (IMP) stringWithCoder);
}
