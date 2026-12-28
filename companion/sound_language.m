// LogicBridge R573: the list of all sounds (113,000 entries) is translated into Logic's language once. Logic asks -[MAUCLocalizationManager
// needsLocalizationWithPreferredLanguageCode:inContext:] at every start, but that compares the language of the list only with Chinese or else with "en": in
// German, French… the answer is always yes, and the list was translated again at every start: 35 seconds of work, and until its end nobody else could read the
// list (the names and sizes of the sound packs were missing meanwhile). The list says which language it is in, written only after a complete translation:
// when that is the wanted one, there is nothing to do. LB_NO_SOUND_LANGUAGE=1: Logic's own answer.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
static signed char (*sNeeds)(id, SEL, NSString *, id);
static signed char LBNeeds(id self, SEL cmd, NSString *language, id context) {
    const signed char needs = sNeeds(self, cmd, language, context); if (!needs || ![language length]) return needs;
    NSString *is = ((id (*)(id, SEL, id)) objc_msgSend)(self, sel_registerName("languageCodeInContext:"), context);
    if (![is isKindOfClass:[NSString class]] || ![is isEqualToString:language]) return needs;
    static BOOL told; if (!told) { told = YES; fprintf(stderr, "LB_SOUND_LANGUAGE the list of sounds is in %s already\n", [language UTF8String]); }
    return 0;
}
static void install(void) {
    Class c = objc_getClass("MAUCLocalizationManager"); if (!c || sNeeds || !class_getInstanceMethod(c, sel_registerName("languageCodeInContext:"))) return;
    Method m = class_getInstanceMethod(c, sel_registerName("needsLocalizationWithPreferredLanguageCode:inContext:"));
    if (m) { sNeeds = (signed char (*)(id, SEL, NSString *, id)) method_getImplementation(m); method_setImplementation(m, (IMP)LBNeeds); }
}
__attribute__((constructor)) static void LBInstallSoundLanguage(void) {
    if (getenv("LB_NO_SOUND_LANGUAGE")) return;
    install();
    [[NSNotificationCenter defaultCenter] addObserverForName:@"NSApplicationWillFinishLaunchingNotification" object:nil queue:nil usingBlock:^(NSNotification *note) { install(); }];
}
