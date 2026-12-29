// LogicBridge R579: Sound Library packs that could never be loaded again. Logic unpacks a pack in ContentStorageFolder/<pack> and moves it to its place from
// there; as long as that folder exists the pack counts as "being installed" (a grey circle without a button). When the unpacking failed, or the program
// ended in the middle of it, the folder stayed: the pack could be neither loaded nor cancelled, not even after a new start.
// 1. The folder goes with the last file in it that Logic itself removes. 2. Nothing is being installed while the program starts: what lies in
// ContentStorageFolder then is left over from an interrupted installation and is removed (parts of a pack; it is loaded again from the Sound Library).
#import <objc/runtime.h>
#import <objc/message.h>
#include <dirent.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#define MSG(ret, ...) ((ret (*)(id, SEL, ##__VA_ARGS__)) objc_msgSend)
#define S(name) sel_registerName(name)
extern id NSHomeDirectory(void);
static const char kFolder[] = "/com.apple.musicapps.content/ContentStorageFolder/";
static signed char (*gRemove)(id, SEL, id, id *);
static signed char removeItem(id self, SEL s, id path, id *error) {
    signed char ok = gRemove(self, s, path, error);
    const char *p = ok && path ? MSG(const char *)(path, S("fileSystemRepresentation")) : NULL, *in = p ? strstr(p, kFolder) : NULL, *cut = in ? strrchr(p, '/') : NULL;
    if (cut != NULL && cut > in + sizeof kFolder - 1 && memchr(in + sizeof kFolder - 1, '/', (size_t) (cut - in) - sizeof kFolder + 1) == NULL) {
        char folder[PATH_MAX]; snprintf(folder, sizeof folder, "%.*s", (int) (cut - p), p);
        if (rmdir(folder) == 0) fprintf(stderr, "LB_PACK an unpacking failed, its folder is removed: %s\n", strrchr(folder, '/') + 1); // (rmdir leaves a folder alone that holds something)
    }
    return ok;
}
static void removeTree(const char *path, int depth) {
    struct stat st; if (lstat(path, &st) != 0) return;
    if (S_ISDIR(st.st_mode) && depth < 40) {
        DIR *d = opendir(path);
        for (struct dirent *e; d != NULL && (e = readdir(d)) != NULL;) {
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            char sub[PATH_MAX]; if (snprintf(sub, sizeof sub, "%s/%s", path, e->d_name) < (int) sizeof sub) removeTree(sub, depth + 1);
        }
        if (d) closedir(d);
        rmdir(path);
    } else unlink(path);
}
__attribute__((constructor)) static void install(void) {
    Class c = objc_getClass("NSFileManager"); Method m = c ? class_getInstanceMethod(c, S("removeItemAtPath:error:")) : NULL;
    if (m) gRemove = (signed char (*)(id, SEL, id, id *)) method_setImplementation(m, (IMP) removeItem);
    id home = NSHomeDirectory(); const char *h = home ? MSG(const char *)(home, S("UTF8String")) : NULL; if (h == NULL) return;
    char base[PATH_MAX]; snprintf(base, sizeof base, "%s/Library/Application Support%s", h, kFolder);
    DIR *d = opendir(base); if (d == NULL) return;
    for (struct dirent *e; (e = readdir(d)) != NULL;) {
        if (e->d_name[0] == '.' || !strcmp(e->d_name, "desktop.ini")) continue;
        char sub[PATH_MAX]; struct stat st; snprintf(sub, sizeof sub, "%s%s", base, e->d_name);
        if (lstat(sub, &st) != 0 || !S_ISDIR(st.st_mode)) continue;
        removeTree(sub, 0); fprintf(stderr, "LB_PACK left over from an interrupted installation, removed: %s\n", e->d_name);
    }
    closedir(d);
}
