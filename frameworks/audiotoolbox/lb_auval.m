// LogicBridge: what macOS has around Audio Units for programs that scan them (part of lb_audiounits.m).
//
// * AVAudioUnitComponentManager and AVAudioUnitComponent: the list of components as objects.
// * auval, the validation tool (/usr/bin/auval, /usr/bin/auvaltool, also through /usr/bin/arch). There is no such program here. An NSTask
//   that would start it runs the host's own check of the plug-in instead (lbv3_validate, in a process of its own like auval) and reports as
//   auval does: exit status 0 for a unit that passed, the version for -vers. Units a program registered itself pass when they open.
#define VERSION "1.10.0"
static char sComponentKey;
static ComponentRef refOf(id self) { return (ComponentRef) [(NSValue *) objc_getAssociatedObject(self, &sComponentKey) pointerValue]; }
static id objectFor(ComponentRef c) { id o = [[[objc_getClass("AVAudioUnitComponent") alloc] init] autorelease]; objc_setAssociatedObject(o, &sComponentKey, [NSValue valueWithPointer: c], OBJC_ASSOCIATION_RETAIN); return o; }
static NSArray *components(BOOL (^want)(ComponentRef)) {
    NSMutableArray *a = [NSMutableArray array]; findPlugIns();
    pthread_mutex_lock(&sLock); int n = sCount; pthread_mutex_unlock(&sLock); // (entries are only added)
    for (int i = 0; i < n; i++) if (!want || want(sComponents[i])) [a addObject: objectFor(sComponents[i])];
    return a;
}
static id sharedManager(id self, SEL cmd) { static id one; static dispatch_once_t once; dispatch_once(&once, ^{ one = [[self alloc] init]; }); return one; }
static id matchingDescription(id self, SEL cmd, Description d) { return components(^BOOL(ComponentRef c) { return matches(&d, &c->about); }); }
static id matchingPredicate(id self, SEL cmd, NSPredicate *p) { return p ? [components(nil) filteredArrayUsingPredicate: p] : components(nil); }
static id passingTest(id self, SEL cmd, BOOL (^test)(id component, BOOL *stop)) {
    NSMutableArray *a = [NSMutableArray array]; BOOL stop = NO;
    for (id c in components(nil)) { if (test(c, &stop)) [a addObject: c]; if (stop) break; }
    return a;
}
static id noNames(id self, SEL cmd) { return @[]; }
static NSString *part(ComponentRef c, int which) { NSString *n = (NSString *) c->name; NSRange r = [n rangeOfString: @": "]; return r.location == NSNotFound ? (which ? n : @"") : which ? [n substringFromIndex: r.location + 2] : [n substringToIndex: r.location]; }
static id cName(id self, SEL cmd) { return part(refOf(self), 1); }
static id cMaker(id self, SEL cmd) { return part(refOf(self), 0); }
static id cType(id self, SEL cmd) { switch (refOf(self)->about.type) { case 'aufx': return @"Effect"; case 'aumu': return @"Music Device"; case 'aumf': return @"Music Effect"; case 'augn': return @"Generator"; case 'aumi': return @"MIDI Processor"; case 'aumx': return @"Mixer"; } return @"Audio Unit"; }
static id cVersionString(id self, SEL cmd) { UInt32 v = refOf(self)->version; return [NSString stringWithFormat: @"%u.%u.%u", (unsigned) (v >> 16), (unsigned) (v >> 8 & 0xFF), (unsigned) (v & 0xFF)]; }
static NSUInteger cVersion(id self, SEL cmd) { return refOf(self)->version; }
static id cURL(id self, SEL cmd) { return (id) refOf(self)->where; }
static id cArchitectures(id self, SEL cmd) { return @[@0x01000007]; }
static BOOL cYes(id self, SEL cmd) { return YES; }
static BOOL cNo(id self, SEL cmd) { return NO; }
static BOOL cMidiIn(id self, SEL cmd) { OSType t = refOf(self)->about.type; return t == 'aumu' || t == 'aumf' || t == 'aumi'; }
static ComponentRef cRef(id self, SEL cmd) { return refOf(self); }
static Description cDescription(id self, SEL cmd) { return refOf(self)->about; }
static id cNil(id self, SEL cmd) { return nil; }
static id cInfo(id self, SEL cmd) { return @{}; }
static BOOL cChannels(id self, SEL cmd, NSInteger in, NSInteger out) { return in <= 2 && out <= 2; }
static void put(Class c, const char *selector, IMP imp, const char *types) { if (c && !class_getInstanceMethod(c, sel_registerName(selector))) class_addMethod(c, sel_registerName(selector), imp, types); }

// ---- auval
static char sRunKey;
@interface LBValidation : NSObject { @public volatile BOOL running; int status; id output; int number; BOOL version; } @end
@implementation LBValidation
- (void) dealloc { [output release]; [super dealloc]; }
- (void) run {
    @autoreleasepool {
        if (version) { @try { [(NSFileHandle *) output writeData: [@VERSION "\n" dataUsingEncoding: NSUTF8StringEncoding]]; } @catch (id e) { TRACE("auval: no output (%s)\n", [[e description] UTF8String]); } }
        else if (number < 0) status = 1;
        else {
            ComponentRef c = sComponents[number]; int r = 1;
            if (c->entry >= 0) r = lbv3_validate(c->entry);
            else { Unit u = NULL; r = AudioComponentInstanceNew(c, &u) == noErr ? 0 : 1; if (u) AudioComponentInstanceDispose(u); }
            status = r == 0 ? 0 : r == 3 ? 11 : 1;
        }
        TRACE("auval %d%s -> %d\n", number, version ? " -vers" : "", status);
        @try { [output closeFile]; } @catch (id e) {}
        running = NO;
    }
}
@end
static LBValidation *validationOf(id task) { return objc_getAssociatedObject(task, &sRunKey); }
static OSType typeOf(NSString *s) { const char *c = [s UTF8String]; return strlen(c) == 4 ? (OSType) ((UInt8) c[0] << 24 | (UInt8) c[1] << 16 | (UInt8) c[2] << 8 | (UInt8) c[3]) : 0; }
static LBValidation *validationFor(NSTask *task) { // nil: another program
    NSString *path = [task launchPath]; NSMutableArray *words = [NSMutableArray arrayWithObjects: path ?: @"", nil]; [words addObjectsFromArray: [task arguments] ?: @[]];
    if ([path isEqual: @"/usr/bin/arch"]) { [words removeObjectAtIndex: 0]; while ([words count] && [[words objectAtIndex: 0] hasPrefix: @"-"]) [words removeObjectAtIndex: 0]; }
    if (![words count] || !([[words objectAtIndex: 0] isEqual: @"/usr/bin/auval"] || [[words objectAtIndex: 0] isEqual: @"/usr/bin/auvaltool"])) return nil;
    LBValidation *v = [[[LBValidation alloc] init] autorelease]; v->number = -1; v->running = YES;
    v->version = [words containsObject: @"-vers"];
    id out = [task standardOutput]; if ([out isKindOfClass: [NSPipe class]]) out = [out fileHandleForWriting];
    v->output = out == [NSFileHandle fileHandleWithNullDevice] || ![out isKindOfClass: [NSFileHandle class]] ? nil : [out retain];
    NSUInteger at = [words indexOfObject: @"-v"];
    if (at != NSNotFound && at + 3 < [words count]) {
        Description d = {typeOf([words objectAtIndex: at + 1]), typeOf([words objectAtIndex: at + 2]), typeOf([words objectAtIndex: at + 3]), 0, 0}; findPlugIns();
        for (int i = 0; i < sCount; i++) if (d.type == sComponents[i]->about.type && d.subtype == sComponents[i]->about.subtype && d.maker == sComponents[i]->about.maker) v->number = i;
    }
    return v;
}
static IMP sLaunch, sRunning, sStatus, sTerminate, sWait, sPid, sReason;
static void taskLaunch(NSTask *self, SEL cmd) {
    LBValidation *v = validationFor(self);
    if (v == nil) { ((void (*)(id, SEL)) sLaunch)(self, cmd); return; }
    objc_setAssociatedObject(self, &sRunKey, v, OBJC_ASSOCIATION_RETAIN);
    // What the last check said is there at once; so is the version. (Logic looks after a running task ten times a second.)
    char about[8]; const int entry = v->number >= 0 ? sComponents[v->number]->entry : -1;
    if (v->version || (entry >= 0 && lbv3_about(entry, about, -1) == 1)) { [v run]; return; }
    [NSThread detachNewThreadSelector: @selector(run) toTarget: v withObject: nil];
}
static BOOL taskRunning(id self, SEL cmd) { LBValidation *v = validationOf(self); return v ? v->running : ((BOOL (*)(id, SEL)) sRunning)(self, cmd); }
static int taskStatus(id self, SEL cmd) { LBValidation *v = validationOf(self); return v ? v->status : ((int (*)(id, SEL)) sStatus)(self, cmd); }
static NSInteger taskReason(id self, SEL cmd) { LBValidation *v = validationOf(self); return v ? (v->status == 11 ? 2 : 1) : ((NSInteger (*)(id, SEL)) sReason)(self, cmd); }
static void taskTerminate(id self, SEL cmd) { if (!validationOf(self)) ((void (*)(id, SEL)) sTerminate)(self, cmd); }
static void taskWait(id self, SEL cmd) { LBValidation *v = validationOf(self); if (!v) { ((void (*)(id, SEL)) sWait)(self, cmd); return; } while (v->running) [NSThread sleepForTimeInterval: 0.02]; }
static int taskPid(id self, SEL cmd) { return validationOf(self) ? getpid() : ((int (*)(id, SEL)) sPid)(self, cmd); }
static IMP replace(Class c, SEL s, IMP imp) { Method m = class_getInstanceMethod(c, s); return m ? method_setImplementation(m, imp) : NULL; }
extern int getpid(void);
__attribute__((constructor)) static void installAuval(void) {
    Class task = objc_getClass("NSConcreteTask") ?: objc_getClass("NSTask");
    if (!task) return;
    sLaunch = replace(task, @selector(launch), (IMP) taskLaunch); sRunning = replace(task, @selector(isRunning), (IMP) taskRunning); sStatus = replace(task, @selector(terminationStatus), (IMP) taskStatus);
    sReason = replace(task, @selector(terminationReason), (IMP) taskReason); sTerminate = replace(task, @selector(terminate), (IMP) taskTerminate); sWait = replace(task, @selector(waitUntilExit), (IMP) taskWait); sPid = replace(task, @selector(processIdentifier), (IMP) taskPid);
}
static void makeManager(void) {
    static BOOL done; if (done) return;
    Class manager = objc_getClass("AVAudioUnitComponentManager"), component = objc_getClass("AVAudioUnitComponent");
    if (!manager || !component) return; // (AVFAudio is not there yet)
    done = YES;
    put(object_getClass(manager), "sharedAudioUnitComponentManager", (IMP) sharedManager, "@16@0:8");
    put(manager, "componentsMatchingDescription:", (IMP) matchingDescription, "@36@0:8{AudioComponentDescription=IIIII}16"); put(manager, "componentsMatchingPredicate:", (IMP) matchingPredicate, "@24@0:8@16"); put(manager, "componentsPassingTest:", (IMP) passingTest, "@24@0:8@?16");
    put(manager, "tagNames", (IMP) noNames, "@16@0:8"); put(manager, "standardLocalizedTagNames", (IMP) noNames, "@16@0:8");
    put(component, "name", (IMP) cName, "@16@0:8"); put(component, "manufacturerName", (IMP) cMaker, "@16@0:8"); put(component, "typeName", (IMP) cType, "@16@0:8"); put(component, "localizedTypeName", (IMP) cType, "@16@0:8");
    put(component, "version", (IMP) cVersion, "Q16@0:8"); put(component, "versionString", (IMP) cVersionString, "@16@0:8"); put(component, "componentURL", (IMP) cURL, "@16@0:8"); put(component, "availableArchitectures", (IMP) cArchitectures, "@16@0:8");
    put(component, "isSandboxSafe", (IMP) cYes, "c16@0:8"); put(component, "sandboxSafe", (IMP) cYes, "c16@0:8"); put(component, "passesAUVal", (IMP) cYes, "c16@0:8"); put(component, "hasCustomView", (IMP) cYes, "c16@0:8"); put(component, "hasMIDIInput", (IMP) cMidiIn, "c16@0:8"); put(component, "hasMIDIOutput", (IMP) cNo, "c16@0:8");
    put(component, "audioComponent", (IMP) cRef, "^v16@0:8"); put(component, "audioComponentDescription", (IMP) cDescription, "{AudioComponentDescription=IIIII}16@0:8"); put(component, "allTagNames", (IMP) noNames, "@16@0:8"); put(component, "userTagNames", (IMP) noNames, "@16@0:8");
    put(component, "icon", (IMP) cNil, "@16@0:8"); put(component, "iconURL", (IMP) cNil, "@16@0:8"); put(component, "configurationDictionary", (IMP) cInfo, "@16@0:8"); put(component, "supportsNumberInputChannels:outputChannels:", (IMP) cChannels, "c32@0:8q16q24");
}
