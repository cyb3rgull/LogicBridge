// LogicBridge R579: notifications to the user. UserNotifications had no UNUserNotificationCenter and Foundation's NSUserNotificationCenter shows nothing, so
// that Logic's messages went nowhere: "Download completed", "The download of … has failed" (a pack that failed just stood there). They are Windows'
// notifications now (host: lb_user_note). As with macOS the delegate says whether one is shown while the program is in front.
#import <objc/runtime.h>
#import <objc/message.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
#define C(name) ((id) objc_getClass(name))
typedef signed char Flag; typedef unsigned long Options;
static const char *utf8(id s) { const char *t = s ? MSG(const char *)(s, S("UTF8String")) : NULL; return t ? t : ""; }
static void show(id title, id subtitle, id body) {
    if (subtitle != nil && MSG(unsigned long)(subtitle, S("length"))) body = MSG(id, id, id, id)(C("NSString"), S("stringWithFormat:"), (id) CFSTR("%@\n%@"), subtitle, body ? body : (id) CFSTR(""));
    void (*note)(const char *, const char *) = dlsym(RTLD_DEFAULT, "lb_user_note"); if (note) note(utf8(title), utf8(body));
}
static Flag inFront(void) { return MSG(Flag)(MSG(id)(C("NSApplication"), S("sharedApplication")), S("isActive")); }

// Simple values of the classes that UserNotifications only has the names of.
#define VALUE(name, Setter) \
    static id get_##name(id self, SEL s) { return objc_getAssociatedObject(self, (void *) S(#name)); } \
    static void set_##name(id self, SEL s, id v) { objc_setAssociatedObject(self, (void *) S(#name), v, OBJC_ASSOCIATION_COPY_NONATOMIC); }
#define KEEP(name) \
    static id get_##name(id self, SEL s) { return objc_getAssociatedObject(self, (void *) S(#name)); } \
    static void set_##name(id self, SEL s, id v) { objc_setAssociatedObject(self, (void *) S(#name), v, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
VALUE(title,) VALUE(subtitle,) VALUE(body,) VALUE(categoryIdentifier,) VALUE(threadIdentifier,) VALUE(userInfo,) KEEP(sound) KEEP(badge) KEEP(attachments) VALUE(identifier,) KEEP(content) KEEP(trigger) KEEP(request) KEEP(date)
static id copyContent(id self, SEL s, void *zone) {
    id n = MSG(id)(MSG(id)((id) object_getClass(self), S("alloc")), S("init"));
#define COPY(name) set_##name(n, 0, get_##name(self, 0));
    COPY(title) COPY(subtitle) COPY(body) COPY(categoryIdentifier) COPY(threadIdentifier) COPY(userInfo) COPY(sound) COPY(badge) COPY(attachments)
    return n;
}
static id request(id self, SEL s, id identifier, id content, id trigger) {
    id r = MSG(id)(MSG(id)(MSG(id)(self, S("alloc")), S("init")), S("autorelease")), c = MSG(id)(content, S("copy"));
    set_identifier(r, 0, identifier); set_content(r, 0, c); set_trigger(r, 0, trigger); MSG(void)(c, S("release")); return r;
}
static id sound(id self, SEL s) { static id one; static dispatch_once_t once; dispatch_once(&once, ^{ one = MSG(id)(MSG(id)(self, S("alloc")), S("init")); }); return one; }
static long allowed(id self, SEL s) { return 2; /* UNAuthorizationStatusAuthorized, UNNotificationSettingEnabled */ }

__attribute__((visibility("hidden"), objc_root_class)) @interface LBNoteRoot { Class isa; } @end
@implementation LBNoteRoot @end
__attribute__((visibility("default"))) @interface UNUserNotificationCenter : LBNoteRoot @end
static id gDelegate;
@implementation UNUserNotificationCenter
+ (id) currentNotificationCenter { static id one; static dispatch_once_t once; dispatch_once(&once, ^{ one = class_createInstance(self, 0); }); return one; }
+ (void) initialize {}
+ (id) self { return (id) self; }
- (id) self { return self; }
- (id) retain { return self; }
- (oneway void) release {}
- (id) autorelease { return self; }
- (unsigned long) retainCount { return ~0ul; }
- (Class) class { return object_getClass(self); }
- (Flag) isKindOfClass: (Class) c { for (Class k = object_getClass(self); k; k = class_getSuperclass(k)) if (k == c) return 1; return 0; }
- (Flag) respondsToSelector: (SEL) s { return class_respondsToSelector(object_getClass(self), s); }
- (Flag) supportsContentExtensions { return 0; }
- (id) delegate { return gDelegate; }
- (void) setDelegate: (id) d { gDelegate = d; }
- (void) requestAuthorizationWithOptions: (Options) o completionHandler: (void (^)(Flag, id)) h { if (h) dispatch_async(dispatch_get_global_queue(0, 0), ^{ h(1, nil); }); }
- (void) getNotificationSettingsWithCompletionHandler: (void (^)(id)) h { if (h) dispatch_async(dispatch_get_global_queue(0, 0), ^{ h(MSG(id)(MSG(id)(MSG(id)(C("UNNotificationSettings"), S("alloc")), S("init")), S("autorelease"))); }); }
- (void) addNotificationRequest: (id) r withCompletionHandler: (void (^)(id)) done {
    MSG(id)(r, S("retain")); void (^then)(id) = done ? (id) MSG(id)((id) done, S("copy")) : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^put)(void) = ^{ id c = get_content(r, 0); show(get_title(c, 0), get_subtitle(c, 0), get_body(c, 0)); };
        SEL ask = S("userNotificationCenter:willPresentNotification:withCompletionHandler:"); id d = gDelegate;
        if (!inFront() || d == nil || !class_respondsToSelector(object_getClass(d), ask)) put(); // (macOS would keep one back in front without a delegate; Windows' programs show them)
        else {
            id n = MSG(id)(MSG(id)(MSG(id)(C("UNNotification"), S("alloc")), S("init")), S("autorelease")); set_request(n, 0, r); set_date(n, 0, MSG(id)(C("NSDate"), S("date")));
            MSG(void, id, id, void (^)(Options))(d, ask, self, n, ^(Options o) { if (o & (4 | 16)) put(); }); // (alert; banner)
        }
        if (then) { then(nil); MSG(void)((id) then, S("release")); }
        MSG(void)(r, S("release"));
    });
}
- (void) removeAllDeliveredNotifications {}
- (void) removeAllPendingNotificationRequests {}
- (void) removeDeliveredNotificationsWithIdentifiers: (id) a {}
- (void) removePendingNotificationRequestsWithIdentifiers: (id) a {}
- (void) getDeliveredNotificationsWithCompletionHandler: (void (^)(id)) h { if (h) dispatch_async(dispatch_get_global_queue(0, 0), ^{ h(MSG(id)(C("NSArray"), S("array"))); }); }
- (void) getPendingNotificationRequestsWithCompletionHandler: (void (^)(id)) h { if (h) dispatch_async(dispatch_get_global_queue(0, 0), ^{ h(MSG(id)(C("NSArray"), S("array"))); }); }
- (void) setNotificationCategories: (id) c {}
- (void) setBadgeCount: (long) n withCompletionHandler: (void (^)(id)) h { if (h) h(nil); }
@end

static void (*gDeliver)(id, SEL, id);
static void deliver(id self, SEL s, id n) {
    if (gDeliver) gDeliver(self, s, n);
    id d = MSG(id)(self, S("delegate")); SEL ask = S("userNotificationCenter:shouldPresentNotification:");
    if (!inFront() || d == nil || !class_respondsToSelector(object_getClass(d), ask) || MSG(Flag, id, id)(d, ask, self, n))
        show(MSG(id)(n, S("title")), MSG(id)(n, S("subtitle")), MSG(id)(n, S("informativeText")));
}
static void pair(Class c, const char *get, IMP g, const char *set, IMP p) { class_addMethod(c, S(get), g, "@16@0:8"); if (set) class_addMethod(c, S(set), p, "v24@0:8@16"); }
#define PAIR(c, name, Set) pair(c, #name, (IMP) get_##name, Set, (IMP) set_##name);
__attribute__((constructor)) static void install(void) {
    const char *contents[] = {"UNNotificationContent", "UNMutableNotificationContent"};
    for (int i = 0; i < 2; i++) { Class c = objc_getClass(contents[i]); if (c == Nil) continue;
        PAIR(c, title, "setTitle:") PAIR(c, subtitle, "setSubtitle:") PAIR(c, body, "setBody:") PAIR(c, categoryIdentifier, "setCategoryIdentifier:") PAIR(c, threadIdentifier, "setThreadIdentifier:")
        PAIR(c, userInfo, "setUserInfo:") PAIR(c, sound, "setSound:") PAIR(c, badge, "setBadge:") PAIR(c, attachments, "setAttachments:")
        class_addMethod(c, S("copyWithZone:"), (IMP) copyContent, "@24@0:8^v16"); class_addMethod(c, S("mutableCopyWithZone:"), (IMP) copyContent, "@24@0:8^v16"); }
    Class r = objc_getClass("UNNotificationRequest"), k = objc_getClass("UNNotificationSound"), n = objc_getClass("UNNotification"), t = objc_getClass("UNNotificationSettings");
    if (r) { PAIR(r, identifier, NULL) PAIR(r, content, NULL) PAIR(r, trigger, NULL) class_addMethod(object_getClass((id) r), S("requestWithIdentifier:content:trigger:"), (IMP) request, "@40@0:8@16@24@32"); }
    if (k) class_addMethod(object_getClass((id) k), S("defaultSound"), (IMP) sound, "@16@0:8");
    if (n) { PAIR(n, request, NULL) PAIR(n, date, NULL) }
    if (t) { const char *all[] = {"authorizationStatus", "alertSetting", "soundSetting", "badgeSetting", "notificationCenterSetting"}; for (int i = 0; i < 5; i++) class_addMethod(t, S(all[i]), (IMP) allowed, "q16@0:8"); }
    Class old = objc_getClass("NSUserNotificationCenter"); Method m = old ? class_getInstanceMethod(old, S("deliverNotification:")) : NULL;
    if (m) gDeliver = (void (*)(id, SEL, id)) method_setImplementation(m, (IMP) deliver);
}
