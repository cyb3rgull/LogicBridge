// LogicBridge R573: what a freshly installed Logic asks for first. Only in an installed version (LB_DATA_HOME, set by its starter).
// - Without a document Logic 13 opens the template of its Quick Start, a song that needs sounds nobody has yet: Alchemy asks for a file at once. Its
//   preference "Startup Action" has the empty project with the window for a new track as well: that is chosen, once. Later choices of the user stay.
// - The window for the essential sounds came once and never again, whatever was done with it. It comes at every start until one of the packs is there. Its X
//   explains why the sounds are needed instead of closing the window, as long as Apple's server can be found. And it takes the names and sizes of the packs
//   when it is made: at a quick start Logic has not read its catalogue by then, and the names were missing or the sizes zero. It gets them later.
// - Logic's factory setting of the control bar has the modifier 53 at the master volume (30): it shows the level only, without the slider. New projects get
//   the slider: the same as Logic's own "Save As Defaults" in the settings of the control bar, once, and only while the user has saved none there.
// LB_NO_FIRST_START=1: none of this.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <netdb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define S(name) sel_registerName(name)
#define SEND(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
static CFStringRef const kActionChosen = CFSTR("LBStartupActionChosen"), kSoundsThere = CFSTR("LBEssentialSoundsThere"), kAction = CFSTR("startupAction");
enum { TEMPLATE = 5, EMPTY_PROJECT = 4 };

static BOOL flag(CFStringRef key) { Boolean there = false; const Boolean is = CFPreferencesGetAppBooleanValue(key, kCFPreferencesCurrentApplication, &there); return there && is; }
static void setFlag(CFStringRef key) { CFPreferencesSetAppValue(key, kCFBooleanTrue, kCFPreferencesCurrentApplication); CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication); }
static void chooseAction(void) {
    if (flag(kActionChosen)) return;
    CFPropertyListRef now = CFPreferencesCopyAppValue(kAction, kCFPreferencesCurrentApplication); int is = TEMPLATE;
    if (now && CFGetTypeID(now) == CFNumberGetTypeID()) CFNumberGetValue(now, kCFNumberIntType, &is);
    if (now) CFRelease(now);
    if (is == TEMPLATE) { const int then = EMPTY_PROJECT; CFNumberRef n = CFNumberCreate(NULL, kCFNumberIntType, &then); CFPreferencesSetAppValue(kAction, n, kCFPreferencesCurrentApplication); CFRelease(n); }
    setFlag(kActionChosen); fprintf(stderr, "LB_FIRST_START startup action %d, now %d\n", is, is == TEMPLATE ? EMPTY_PROJECT : is);
}

static void chooseControlBar(void) {
    enum { LEVEL_ONLY = 53 }; static CFStringRef const kBarChosen = CFSTR("LBControlBarChosen"); Class bar = objc_getClass("CLgTransportBarView"); NSString *buttons = @"CLgTransportBtnsModus";
    if (flag(kBarChosen) || !class_getClassMethod(bar, S("factoryDefaultLayoutDict")) || !class_getClassMethod(bar, S("setDefaultLayoutDict:"))) return;
    CFPropertyListRef saved = CFPreferencesCopyAppValue(CFSTR("CLgTransportDefaultConfiguration"), kCFPreferencesCurrentApplication); if (saved) CFRelease(saved);
    else {
        NSMutableDictionary *layout = [[SEND(id)((id)bar, S("factoryDefaultLayoutDict")) mutableCopy] autorelease]; NSMutableArray *shown = [[[layout objectForKey:buttons] mutableCopy] autorelease];
        for (NSUInteger i = [shown count]; i-- > 0;) if ([[shown objectAtIndex:i] intValue] == LEVEL_ONLY) [shown removeObjectAtIndex:i];
        if (!shown) return;
        [layout setObject:shown forKey:buttons]; SEND(void, id)((id)bar, S("setDefaultLayoutDict:"), layout); fprintf(stderr, "LB_FIRST_START the control bar of new projects has the slider of the master volume\n");
    }
    setFlag(kBarChosen);
}

// Title, text, load, back
static const struct { const char *language; NSString *title, *text, *load, *back; } kWords[] = {
    {"en", @"Logic Pro needs its essential sounds", @"Alchemy, Drummer and many other instruments play with them. Without them, Logic Pro asks for missing files. You can keep working while they are being downloaded.", @"Download Sounds", @"Back"},
    {"de", @"Logic Pro braucht die grundlegenden Sounds", @"Alchemy, Drummer und viele andere Instrumente spielen mit ihnen. Ohne sie fragt Logic Pro nach fehlenden Dateien. Du kannst weiterarbeiten, während sie geladen werden.", @"Sounds laden", @"Zurück"},
    {"fr", @"Logic Pro a besoin de ses sons essentiels", @"Alchemy, Drummer et bien d’autres instruments les utilisent. Sans eux, Logic Pro demande des fichiers manquants. Vous pouvez continuer à travailler pendant le téléchargement.", @"Télécharger les sons", @"Retour"},
    {"es", @"Logic Pro necesita los sonidos esenciales", @"Alchemy, Drummer y muchos otros instrumentos los utilizan. Sin ellos, Logic Pro pide archivos que faltan. Puedes seguir trabajando mientras se descargan.", @"Descargar sonidos", @"Volver"},
    {"it", @"Logic Pro ha bisogno dei suoni essenziali", @"Alchemy, Drummer e molti altri strumenti li utilizzano. Senza di essi, Logic Pro chiede i file mancanti. Puoi continuare a lavorare durante il download.", @"Scarica suoni", @"Indietro"},
    {"pt", @"O Logic Pro precisa dos sons essenciais", @"O Alchemy, o Drummer e muitos outros instrumentos os utilizam. Sem eles, o Logic Pro pede arquivos ausentes. Você pode continuar trabalhando durante o download.", @"Baixar Sons", @"Voltar"},
    {"ja", @"Logic Proには基本サウンドが必要です", @"Alchemy、Drummerなど多くの音源がこれらのサウンドを使います。ない場合、Logic Proは見つからないファイルの場所を尋ねます。ダウンロード中も作業を続けられます。", @"サウンドをダウンロード", @"戻る"},
    {"ko", @"Logic Pro에 필수 사운드가 필요합니다", @"Alchemy, Drummer 및 다른 많은 악기가 이 사운드를 사용합니다. 사운드가 없으면 Logic Pro가 누락된 파일을 요청합니다. 다운로드하는 동안 계속 작업할 수 있습니다.", @"사운드 다운로드", @"뒤로"},
    {"zh_TW", @"Logic Pro 需要基本聲音", @"Alchemy、Drummer 和許多其他樂器會使用這些聲音。若沒有這些聲音，Logic Pro 會要求尋找遺失的檔案。下載期間您可以繼續工作。", @"下載聲音", @"返回"},
    {"zh", @"Logic Pro 需要基本声音", @"Alchemy、Drummer 和许多其他乐器会使用这些声音。如果没有这些声音，Logic Pro 会要求查找丢失的文件。下载期间您可以继续工作。", @"下载声音", @"返回"},
};
static int words(void) {
    NSArray *now = [[NSBundle mainBundle] preferredLocalizations]; const char *is = [now count] ? [[now objectAtIndex:0] UTF8String] : "en"; const int n = sizeof kWords / sizeof *kWords;
    if (strstr(is, "Hant")) is = "zh_TW";
    for (int i = 0; i < n; i++) if (!strncmp(is, kWords[i].language, strlen(kWords[i].language))) return i;
    return 0;
}
static BOOL (*sShown)(id, SEL); static void (*sShow)(id, SEL), (*sClose)(id, SEL), (*sTrigger)(id, SEL, signed char, signed char, signed char);
static BOOL anyPack(void) {
    static NSString *const packs[] = {@"ecp0001_essentialhiphop", @"ecp0002_essentialelectronic", @"ecp0003_essentialinstruments"};
    id tower = SEND(id)((id)objc_getClass("CLgTowerController"), S("sharedInstance")); if (![tower respondsToSelector:S("allInstalledPackageIdentifiers")]) return NO;
    NSArray *has = SEND(id)(tower, S("allInstalledPackageIdentifiers")); for (int i = 0; i < 3; i++) if ([has containsObject:packs[i]]) return YES; return NO;
}
static BOOL soundsThere(void) { // (known from one start to the next: Logic asks before it has read what is installed)
    static BOOL there; if (!there && (there = flag(kSoundsThere)) == NO && anyPack()) { there = YES; setFlag(kSoundsThere); fprintf(stderr, "LB_FIRST_START essential sounds are installed\n"); }
    return there;
}
static BOOL LBShown(id self, SEL cmd) { return sShown(self, cmd) && soundsThere(); }
static NSArray *sData; static int sLooks;
static void look(CFRunLoopTimerRef timer, void *info) {
    static BOOL busy; id self = info, windows = SEND(id)((id)objc_getClass("MARecommendedDownloadWindowController"), S("sharedInstance")), window = SEND(id)(windows, S("window")); if (busy) return;
    if (!SEND(signed char)(window, S("isVisible")) || ++sLooks > 600) { CFRunLoopTimerInvalidate(timer); return; }
    busy = YES;
    if (soundsThere()) { CFRunLoopTimerInvalidate(timer); sClose(self, S("closeButtonAction")); busy = NO; return; }
    NSArray *now = SEND(id)(self, S("downloadItemViewData"));
    if (now && ![now isEqual:sData]) {
        id maker = [SEND(id)(SEND(id)((id)objc_getClass("_TtC5Logic32MARecommendedDownloadViewCreator"), S("alloc")), S("init")) autorelease], view = SEND(id, id)(maker, S("createViewWithDownloadItemViewData:"), now);
        if (view) { SEND(void, id)(window, S("setContentView:"), view); [sData release]; sData = [now copy]; fprintf(stderr, "LB_FIRST_START names and sizes of the packs after %.1f s\n", sLooks * .2); }
    }
    busy = NO;
}
static void LBShow(id self, SEL cmd) {
    [sData release]; sData = [SEND(id)(self, S("downloadItemViewData")) copy]; sLooks = 0; sShow(self, cmd);
    CFRunLoopTimerContext context = {0, self, NULL, NULL, NULL}; CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + .2, .2, 0, 0, look, &context); // (self is the shared one)
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes); CFRelease(timer);
}
static void watch(CFRunLoopTimerRef timer, void *info) { if (soundsThere()) CFRunLoopTimerInvalidate(timer); }
static void LBTrigger(id self, SEL cmd, signed char a, signed char b, signed char c) {
    if (a || b || c) { fprintf(stderr, "LB_FIRST_START the essential sounds are being loaded (%d %d %d)\n", a, b, c); }
    sTrigger(self, cmd, a, b, c);
}
static void ask(id self) {
    const int w = words(); id alert = [SEND(id)(SEND(id)((id)objc_getClass("NSAlert"), S("alloc")), S("init")) autorelease];
    SEND(void, id)(alert, S("setMessageText:"), kWords[w].title); SEND(void, id)(alert, S("setInformativeText:"), kWords[w].text); SEND(id, id)(alert, S("addButtonWithTitle:"), kWords[w].load); SEND(id, id)(alert, S("addButtonWithTitle:"), kWords[w].back);
    if (SEND(long)(alert, S("runModal")) != 1000) return;
    SEND(void, signed char, signed char, signed char)(self, S("triggerRecommendedDownloadsPack1:pack2:pack3:"), 1, 1, 1); sClose(self, S("closeButtonAction"));
}
static void LBClose(id self, SEL cmd) {
    static BOOL busy; if (busy) return; busy = YES; [self retain];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        struct addrinfo *found = NULL, want = {0}; want.ai_socktype = SOCK_STREAM; const BOOL reachable = getaddrinfo("audiocontentdownload.apple.com", "443", &want, &found) == 0 && found; if (found) freeaddrinfo(found);
        dispatch_async(dispatch_get_main_queue(), ^{ busy = NO; fprintf(stderr, "LB_FIRST_START closing the window for the sounds, server %s\n", reachable ? "found" : "not found"); if (reachable) ask(self); else sClose(self, cmd); [self release]; });
    });
}
static IMP swap(Class c, const char *name, IMP by) { Method m = class_getInstanceMethod(c, S(name)); return m ? method_setImplementation(m, by) : NULL; }
static void install(void) {
    Class c = objc_getClass("MARecommendedDownloadController"); if (!c || sClose) return;
    static const char *const names[] = {"wasRecommendedDownloadShownPreviously", "closeButtonAction", "triggerRecommendedDownloadsPack1:pack2:pack3:", "showRecommendedDownloadWindow", "downloadItemViewData"}; for (int i = 0; i < 5; i++) if (!class_getInstanceMethod(c, S(names[i]))) return;
    sClose = (void (*)(id, SEL)) swap(c, names[1], (IMP)LBClose); sTrigger = (void (*)(id, SEL, signed char, signed char, signed char)) swap(c, names[2], (IMP)LBTrigger); sShown = (BOOL (*)(id, SEL)) swap(c, names[0], (IMP)LBShown); sShow = (void (*)(id, SEL)) swap(c, names[3], (IMP)LBShow);
    if (!flag(kSoundsThere)) { CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 40, 30, 0, 0, watch, NULL); CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopDefaultMode); CFRelease(timer); }
}
__attribute__((constructor)) static void LBInstallFirstStart(void) {
    const char *home = getenv("LB_DATA_HOME"); if (!home || !*home || getenv("LB_NO_FIRST_START")) return;
    chooseAction(); install();
    [[NSNotificationCenter defaultCenter] addObserverForName:@"NSApplicationWillFinishLaunchingNotification" object:nil queue:nil usingBlock:^(NSNotification *note) { install(); chooseControlBar(); }];
}
