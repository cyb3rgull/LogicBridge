#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <assert.h>
#include "lb_jsc.h"
static int fails, checks;
#define OK(x) do { checks++; if (!(x)) { fails++; printf("FAIL %d: %s\n", __LINE__, #x); } } while (0)
static JSStringRef S(const char *t) { return JSStringCreateWithUTF8CString(t); }
static char buf[4096];
static char *T(JSContextRef c, JSValueRef v) { JSStringRef s = JSValueToStringCopy(c, v, NULL); if (!s) return strcpy(buf, "<null>"); JSStringGetUTF8CString(s, buf, sizeof buf); JSStringRelease(s); return buf; }
static JSValueRef E(JSContextRef c, const char *t, JSValueRef *e) { JSStringRef s = S(t), u = S("user.js"); JSValueRef r = JSEvaluateScript(c, s, NULL, u, 1, e); JSStringRelease(s); JSStringRelease(u); return r; }
static JSValueRef G(JSContextRef c, JSObjectRef o, const char *n) { JSStringRef s = S(n); JSValueRef r = JSObjectGetProperty(c, o, s, NULL); JSStringRelease(s); return r; }
static int made, finalized, traces; static char last[256];
static JSValueRef trace(JSContextRef c, JSObjectRef f, JSObjectRef self, size_t n, const JSValueRef a[], JSValueRef *e) { traces++; if (n) strncpy(last, T(c, a[0]), 255); return JSValueMakeUndefined(c); }
static JSValueRef fail(JSContextRef c, JSObjectRef f, JSObjectRef self, size_t n, const JSValueRef a[], JSValueRef *e) { JSStringRef s = S("nope"); JSValueRef m = JSValueMakeString(c, s); JSStringRelease(s); *e = JSObjectMakeError(c, 1, &m, NULL); return NULL; }
typedef struct { double pitch; } Note;
static JSValueRef getPitch(JSContextRef c, JSObjectRef o, JSStringRef n, JSValueRef *e) { Note *p = JSObjectGetPrivate(o); return JSValueMakeNumber(c, p ? p->pitch : -1); }
static bool setPitch(JSContextRef c, JSObjectRef o, JSStringRef n, JSValueRef v, JSValueRef *e) { Note *p = JSObjectGetPrivate(o); if (p) p->pitch = JSValueToNumber(c, v, e); return true; }
static JSValueRef sendNote(JSContextRef c, JSObjectRef f, JSObjectRef self, size_t n, const JSValueRef a[], JSValueRef *e) { Note *p = JSObjectGetPrivate(self); return JSValueMakeNumber(c, p ? p->pitch * 2 : -1); }
static void fin(JSObjectRef o) { finalized++; free(JSObjectGetPrivate(o)); }
static JSClassRef noteClass;
static JSObjectRef newNote(JSContextRef c, JSObjectRef f, size_t n, const JSValueRef a[], JSValueRef *e) { Note *p = calloc(1, sizeof *p); p->pitch = n ? JSValueToNumber(c, a[0], e) : 60; made++; return JSObjectMake(c, noteClass, p); }
static bool hasAny(JSContextRef c, JSObjectRef o, JSStringRef n) { return JSStringIsEqualToUTF8CString(n, "magic"); }
static JSValueRef getAny(JSContextRef c, JSObjectRef o, JSStringRef n, JSValueRef *e) { return JSStringIsEqualToUTF8CString(n, "magic") ? JSValueMakeNumber(c, 42) : NULL; }
static JSContextRef gc; static void *other(void *x) { for (int i = 0; i < 20000; i++) { JSValueRef e = NULL; JSValueRef v = E(gc, "(function(){var a=[];for(var i=0;i<10;i++)a.push({i:i});return a.length})()", &e); if (!v || e || JSValueToNumber(gc, v, NULL) != 10) { *(int *) x = 1; break; } } return NULL; }
int main(void) {
    JSStaticFunction gf[] = {{"Trace", trace, kJSPropertyAttributeDontDelete}, {"Fail", fail, 0}, {0}};
    JSClassDefinition d = kJSClassDefinitionEmpty; d.className = "global"; d.staticFunctions = gf;
    JSClassRef global = JSClassCreate(&d);
    JSContextGroupRef g = JSContextGroupCreate();
    JSGlobalContextRef c = JSGlobalContextCreateInGroup(g, global); gc = c;
    JSObjectRef go = JSContextGetGlobalObject(c); JSObjectSetPrivate(go, (void *) 0x1234); OK(JSObjectGetPrivate(JSContextGetGlobalObject(c)) == (void *) 0x1234);
    JSValueRef e = NULL;
    OK(JSValueToNumber(c, E(c, "1+2", &e), NULL) == 3); OK(!e);
    E(c, "Trace('h\\u00e4llo \\ud83d\\ude00')", &e); OK(traces == 1 && !strcmp(last, "hällo 😀"));
    OK(!strcmp(T(c, E(c, "try{Fail()}catch(x){x.message}", &e)), "nope"));
    e = NULL; OK(E(c, "var a=1;\n\nfoo();", &e) == NULL && e); OK(JSValueToNumber(c, G(c, (JSObjectRef) e, "line"), NULL) == 3); puts(T(c, e)); puts(T(c, G(c, (JSObjectRef) e, "sourceURL")));
    e = NULL; JSStringRef bad = S("var x;\nfunction (\n"); OK(!JSCheckScriptSyntax(c, bad, NULL, 1, &e) && e); puts(T(c, e)); printf("syntax line %s\n", T(c, G(c, (JSObjectRef) e, "line"))); JSStringRelease(bad);
    e = NULL; E(c, "function f(){ g(); }\nfunction g(){\n throw new TypeError('x'); }", &e); OK(!e);
    JSValueRef f = G(c, go, "f"); OK(JSObjectIsFunction(c, (JSObjectRef) f)); OK(!JSObjectCallAsFunction(c, (JSObjectRef) f, NULL, 0, NULL, &e) && e); OK(JSValueToNumber(c, G(c, (JSObjectRef) e, "line"), NULL) == 3);
    JSStaticValue nv[] = {{"pitch", getPitch, setPitch, kJSPropertyAttributeDontDelete}, {0}}; JSStaticFunction nf[] = {{"send", sendNote, 0}, {0}};
    d = kJSClassDefinitionEmpty; d.className = "Note"; d.staticValues = nv; d.staticFunctions = nf; d.finalize = fin; noteClass = JSClassCreate(&d);
    JSObjectRef ctor = JSObjectMakeConstructor(c, noteClass, newNote); JSStringRef name = S("Note"); JSObjectSetProperty(c, go, name, ctor, 0, NULL); JSStringRelease(name);
    e = NULL; OK(JSValueToNumber(c, E(c, "Note.prototype.toString=function(){return 'N'+this.pitch}; var n=new Note(64); n.pitch=70; n.send()", &e), NULL) == 140); if (e) puts(T(c, e));
    OK(!strcmp(T(c, E(c, "String(n)", &e)), "N70")); OK(JSValueToBoolean(c, E(c, "n instanceof Note", &e)));
    OK(!strcmp(T(c, E(c, "var k=[];for(var x in n)k.push(x);k.join()", &e)), "pitch,send,toString") || (puts(buf), 0));
    JSValueRef n = G(c, go, "n"); OK(n == G(c, go, "n")); OK(JSValueIsObjectOfClass(c, n, noteClass)); OK(!JSValueIsObjectOfClass(c, go, noteClass)); OK(JSValueIsObjectOfClass(c, go, global));
    OK(!strcmp(T(c, E(c, "Object.prototype.toString.call(n)", &e)), "[object Note]"));
    e = NULL; E(c, "for(var i=0;i<100000;i++){var t=new Note(i); t.pitch++}", &e); OK(!e); JSGarbageCollect(c); printf("made %d finalized %d\n", made, finalized); OK(made - finalized < 20);
    d = kJSClassDefinitionEmpty; d.className = "Hook"; d.hasProperty = hasAny; d.getProperty = getAny; JSClassRef hook = JSClassCreate(&d); JSObjectRef h = JSObjectMake(c, hook, NULL); name = S("h"); JSObjectSetProperty(c, go, name, h, 0, NULL); JSStringRelease(name);
    e = NULL; OK(!strcmp(T(c, E(c, "h.x=5; [h.magic,h.x,'magic' in h,'y' in h,h.y,delete h.x,h.x].join()", &e)), "42,5,true,false,,true,") || (puts(buf), 0)); if (e) puts(T(c, e));
    // values on the stack, others gone
    JSValueRef keep = E(c, "({a:1})", &e), kept[50]; for (int i = 0; i < 50; i++) kept[i] = JSValueMakeNumber(c, i + .5);
    JSValueRef *heap = malloc(8 * 10); for (int i = 0; i < 10; i++) { heap[i] = JSValueMakeNumber(c, i + .25); JSValueProtect(c, heap[i]); }
    for (int i = 0; i < 200000; i++) JSValueMakeNumber(c, i * .5);
    for (int i = 0; i < 200000; i++) JSObjectMake(c, NULL, NULL);
    int good = 1; for (int i = 0; i < 50; i++) good &= JSValueToNumber(c, kept[i], NULL) == i + .5; for (int i = 0; i < 10; i++) good &= JSValueToNumber(c, heap[i], NULL) == i + .25; OK(good); OK(JSValueToNumber(c, G(c, (JSObjectRef) keep, "a"), NULL) == 1);
    for (int i = 0; i < 10; i++) JSValueUnprotect(c, heap[i]); free(heap);
    JSStringRef j = JSValueCreateJSONString(c, E(c, "({a:[1,2],b:'x'})", &e), 0, NULL); JSStringGetUTF8CString(j, buf, 99); OK(!strcmp(buf, "{\"a\":[1,2],\"b\":\"x\"}")); JSValueRef back = JSValueMakeFromJSONString(c, j); OK(JSValueIsArray(c, G(c, (JSObjectRef) back, "a"))); JSStringRelease(j);
    JSPropertyNameArrayRef names = JSObjectCopyPropertyNames(c, (JSObjectRef) back); OK(JSPropertyNameArrayGetCount(names) == 2); JSPropertyNameArrayRelease(names);
    JSObjectRef ta = JSObjectMakeTypedArray(c, kJSTypedArrayTypeFloat32Array, 8, NULL); float *fp = JSObjectGetTypedArrayBytesPtr(c, ta, NULL); fp[3] = 1.5f; OK(JSObjectGetTypedArrayLength(c, ta, NULL) == 8 && JSObjectGetTypedArrayByteLength(c, ta, NULL) == 32); OK(JSValueToNumber(c, JSObjectGetPropertyAtIndex(c, ta, 3, NULL), NULL) == 1.5); OK(JSValueGetTypedArrayType(c, ta, NULL) == kJSTypedArrayTypeFloat32Array);
    e = NULL; OK(!E(c, "function r(){r()} r()", &e) && e); puts(T(c, e));
    e = NULL; E(c, "var p=0;Promise.resolve(5).then(function(v){p=v})", &e); OK(JSValueToNumber(c, G(c, go, "p"), NULL) == 5);
    JSStringRef part = S("äöü"); char small[4]; OK(JSStringGetUTF8CString(part, small, 4) == 3 && !strcmp(small, "ä")); JSStringRelease(part);
    pthread_t t[4]; int bad2 = 0; for (int i = 0; i < 4; i++) pthread_create(&t[i], NULL, other, &bad2); for (int i = 0; i < 4; i++) pthread_join(t[i], NULL); OK(!bad2);
    JSClassRelease(hook); JSClassRelease(noteClass); JSClassRelease(global);
    JSGlobalContextRelease(c); JSContextGroupRelease(g); printf("made %d finalized %d\n", made, finalized); OK(made == finalized);
    printf("%d checks, %d failed\n", checks, fails); return fails != 0;
}
