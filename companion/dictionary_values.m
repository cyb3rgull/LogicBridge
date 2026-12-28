// LogicBridge R555: -[NSDictionary allValues] of a Core Foundation dictionary at one go.
//
// Foundation's collects the keys and looks every one of them up again. Logic asks for all values of its table of instrument icons whenever it
// draws the icon of a track: 1.1 of the 5.7 ms that all track headers take. The order is that of -allKeys, as before. LB_PLAIN_VALUES=1: as before.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>
static id (*sAllValues)(id, SEL);
static Class sPlain, sArray;
static SEL sMake;
static id allValues(id self, SEL cmd) {
    if (object_getClass(self) != sPlain) return sAllValues(self, cmd);
    const CFIndex count = CFDictionaryGetCount((CFDictionaryRef) self);
    const void *few[256], **values = count <= 256 ? few : malloc((size_t) count * sizeof *values);
    if (values == NULL) return sAllValues(self, cmd);
    CFDictionaryGetKeysAndValues((CFDictionaryRef) self, NULL, values);
    id array = ((id (*)(id, SEL, const void **, unsigned long)) objc_msgSend)((id) sArray, sMake, values, (unsigned long) count);
    if (values != few) free(values);
    return array;
}
__attribute__((constructor)) static void LBInstallDictionaryValues(void) {
    Class dictionary = objc_getClass("NSDictionary");
    Method m = dictionary ? class_getInstanceMethod(dictionary, sel_registerName("allValues")) : NULL;
    sPlain = objc_getClass("__NSCFDictionary"); sArray = objc_getClass("NSArray"); sMake = sel_registerName("arrayWithObjects:count:");
    if (getenv("LB_PLAIN_VALUES") || m == NULL || sPlain == Nil || sArray == Nil || class_getInstanceMethod(sPlain, sel_registerName("allValues")) != m) return;
    sAllValues = (id (*)(id, SEL)) method_setImplementation(m, (IMP) allValues);
}

// LogicBridge R556: -[NSDictionary mutableSetValueForKey:] of a key the dictionary does not have is an empty set.
//
// Key-value coding hands out a collection that reads and writes the value of the key; where the value has no accessor and no instance variable of its
// own, but is what -valueForKey: says, no value counts as an empty collection. Foundation means to ask for that (-treatNilValuesLikeEmptyCollections),
// but looks at the class of the object asked instead of the getter it holds, so the answer was always no and reading the collection raised. MAToolKit
// goes through the old and the new objects of a change that way, and a change that only adds some has no old ones: choosing another drum in Drum Kit
// Designer stopped half way through ("key old of set {…} is nil for selector count").
static Class sSlowGetter, sUndefinedGetter;
static BOOL nilIsEmpty(id self, SEL cmd) {
    id getter = ((id (*)(id, SEL)) objc_msgSend)(self, sel_registerName("baseGetter"));
    for (Class c = getter ? object_getClass(getter) : Nil; c != Nil; c = class_getSuperclass(c)) if (c == sSlowGetter || c == sUndefinedGetter) return YES;
    return NO;
}
__attribute__((constructor)) static void LBInstallNilCollections(void) {
    Class getter = objc_getClass("NSKeyValueSlowMutableCollectionGetter");
    Method m = getter ? class_getInstanceMethod(getter, sel_registerName("treatNilValuesLikeEmptyCollections")) : NULL;
    sSlowGetter = objc_getClass("NSKeyValueSlowGetter"); sUndefinedGetter = objc_getClass("NSKeyValueUndefinedGetter");
    if (m == NULL || sSlowGetter == Nil || sUndefinedGetter == Nil || class_getInstanceMethod(getter, sel_registerName("baseGetter")) == NULL) return;
    method_setImplementation(m, (IMP) nilIsEmpty);
}

// LogicBridge R562: a dictionary read while another thread takes something out of it never hands out the mark of a removed entry.
//
// A lookup finds the entry and then reads its value; an entry that is removed in between holds ~0 there, and that was handed out as the object. Logic
// takes finished progress bars out of its table without the lock with which its threads read it (-[ProgressGroup removeProgressBar:]): one start in
// about a hundred ended in a message to object ~0. The dictionaries of macOS answer nil in that moment.
static id objectForKey(id self, SEL cmd, id key) {
    if (key == nil) return nil;
    const void *value = CFDictionaryGetValue((CFDictionaryRef) self, key);
    return __builtin_expect(value == (const void *) ~0ul, 0) ? nil : (id) value;
}
__attribute__((constructor)) static void LBInstallRemovedEntries(void) {
    Class c = objc_getClass("__NSCFDictionary");
    Method m = c ? class_getInstanceMethod(c, sel_registerName("objectForKey:")) : NULL;
    if (m != NULL) class_replaceMethod(c, sel_registerName("objectForKey:"), (IMP) objectForKey, method_getTypeEncoding(m));
}
