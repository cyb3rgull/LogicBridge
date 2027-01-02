// LogicBridge: the particles of a CAEmitterLayer (part of fast_render.m). QuartzCore here had the layer's properties and drew nothing.
//
// A layer that emits is stepped once for every picture, by the time that has passed: the particles there are move and fade, new ones are born
// as the cells say. Each is one quad for the GPU. While there are any, or some are to come, the next picture is asked for; after that the
// layer costs nothing. Written from Apple's description of CAEmitterLayer and CAEmitterCell:
//  - a cell gives a mean value and a range about it: here the mean, and up to half the range to either side;
//  - the emission longitude is an angle in the layer's plane. For a line it counts from the line's normal (0 at y < 0, so that pi sends
//    particles towards larger y), for a circle or sphere from the direction away from the middle, otherwise from the x axis;
//  - "additive": the colours are added to what is below (a quad without alpha of its own; the host blends premultiplied).
// QUIRK: no perspective and no depth (z counts only in so far as it takes speed out of the plane), cells inside of cells give nothing.
typedef struct { float x, y, vx, vy, scale, angle, spin, color[4], age, life; unsigned cell; } LBParticle;
typedef struct { // what a cell says, read once for every step
    id contents; CGColorRef color; CGRect part;
    double birthRate, lifetime, lifetimeRange, latitude, longitude, range, velocity, velocityRange, ax, ay, scale, scaleRange, scaleSpeed, spin, spinRange, colorRange[4], colorSpeed[4], wide, high;
} LBCell;
@interface LBParticles : NSObject { @public LBParticle *at; size_t count, room; LBCell *cells; double *due; unsigned cellCount; NSArray *list; double last; uint64_t random; CGRect reach; BOOL started; } @end
@implementation LBParticles
- (void) dealloc { free(at); free(cells); free(due); [list release]; [super dealloc]; }
@end
@interface NSObject (LBEmitter)
- (NSArray *) emitterCells; - (CGPoint) emitterPosition; - (CGSize) emitterSize; - (NSString *) emitterShape; - (NSString *) emitterMode; - (NSString *) renderMode; - (BOOL) isEnabled;
@end
enum { LB_MOST_PARTICLES = 8192 };
static char sParticlesKey;
static Class sEmitterLayer;
static double of(id object, const char *name) { return ((double (*)(id, SEL)) objc_msgSend)(object, sel_registerName(name)); }
static double off(id object, const char *name) { return ((float (*)(id, SEL)) objc_msgSend)(object, sel_registerName(name)); } // (a float)
static double chance(LBParticles *p) { // 0 to 1
    p->random ^= p->random << 13; p->random ^= p->random >> 7; p->random ^= p->random << 17;
    return (p->random >> 11) / 9007199254740992.0;
}
static double about(LBParticles *p, double mean, double range) { return range != 0 ? mean + (chance(p) - 0.5) * range : mean; }
static void readCells(LBParticles *p, CALayer *layer) {
    NSArray *list = [(id) layer emitterCells];
    if (list != p->list) { // others: those there are stay as they were made, as long as their cell is still one of them
        unsigned n = (unsigned) [list count];
        double *due = calloc(n + 1, sizeof *due);
        for (unsigned i = 0; i < n; i++) {
            NSUInteger was = p->list ? [p->list indexOfObjectIdenticalTo: [list objectAtIndex: i]] : NSNotFound;
            due[i] = was == NSNotFound ? 1 : p->due[was]; // (the first one comes at once)
        }
        size_t kept = 0;
        for (size_t i = 0; i < p->count; i++) {
            NSUInteger now = [list indexOfObjectIdenticalTo: [p->list objectAtIndex: p->at[i].cell]];
            if (list == nil || now == NSNotFound) continue;
            p->at[kept] = p->at[i]; p->at[kept++].cell = (unsigned) now;
        }
        p->count = kept;
        free(p->due); p->due = due;
        free(p->cells); p->cells = calloc(n + 1, sizeof *p->cells);
        p->cellCount = n;
        [p->list release]; p->list = [list retain];
    }
    for (unsigned i = 0; i < p->cellCount; i++) {
        id cell = [p->list objectAtIndex: i];
        LBCell *c = &p->cells[i];
        c->contents = ((id (*)(id, SEL)) objc_msgSend)(cell, @selector(contents));
        c->color = (CGColorRef) ((id (*)(id, SEL)) objc_msgSend)(cell, sel_registerName("color"));
        c->part = ((CGRect (*)(id, SEL)) objc_msgSend_stret)(cell, @selector(contentsRect));
        c->birthRate = [cell isEnabled] ? off(cell, "birthRate") : 0;
        c->lifetime = off(cell, "lifetime"); c->lifetimeRange = off(cell, "lifetimeRange");
        c->latitude = of(cell, "emissionLatitude"); c->longitude = of(cell, "emissionLongitude"); c->range = of(cell, "emissionRange");
        c->velocity = of(cell, "velocity"); c->velocityRange = of(cell, "velocityRange"); c->ax = of(cell, "xAcceleration"); c->ay = of(cell, "yAcceleration");
        c->scale = of(cell, "scale"); c->scaleRange = of(cell, "scaleRange"); c->scaleSpeed = of(cell, "scaleSpeed"); c->spin = of(cell, "spin"); c->spinRange = of(cell, "spinRange");
        c->colorRange[0] = off(cell, "redRange"); c->colorRange[1] = off(cell, "greenRange"); c->colorRange[2] = off(cell, "blueRange"); c->colorRange[3] = off(cell, "alphaRange");
        c->colorSpeed[0] = off(cell, "redSpeed"); c->colorSpeed[1] = off(cell, "greenSpeed"); c->colorSpeed[2] = off(cell, "blueSpeed"); c->colorSpeed[3] = off(cell, "alphaSpeed");
        double unit = of(cell, "contentsScale");
        if (!(unit > 0)) unit = 1;
        c->wide = c->high = 0;
        if (c->contents != nil && CFGetTypeID((CFTypeRef) c->contents) == CGImageGetTypeID()) {
            c->wide = CGImageGetWidth((CGImageRef) c->contents) * fabs(c->part.size.width) / unit;
            c->high = CGImageGetHeight((CGImageRef) c->contents) * fabs(c->part.size.height) / unit;
        }
    }
}
// Where a new one starts, and the direction its longitude counts from.
static void startOf(LBParticles *p, NSString *shape, NSString *mode, CGSize size, double *x, double *y, double *from) {
    BOOL points = [mode isEqualToString: @"points"], outline = [mode isEqualToString: @"outline"];
    *x = *y = *from = 0;
    if ([shape isEqualToString: @"line"]) {
        *x = points ? (chance(p) < 0.5 ? -0.5 : 0.5) * size.width : (chance(p) - 0.5) * size.width;
        *from = -M_PI_2;
    } else if ([shape isEqualToString: @"rectangle"] || [shape isEqualToString: @"cuboid"]) {
        *x = (chance(p) - 0.5) * size.width; *y = (chance(p) - 0.5) * size.height;
        if (points || outline) {
            double along = chance(p) * (fabs(size.width) + fabs(size.height));
            BOOL level = along < fabs(size.width);
            if (points || !level) *x = copysign(size.width / 2, *x);
            if (points || level) *y = copysign(size.height / 2, *y);
        }
    } else if ([shape isEqualToString: @"circle"] || [shape isEqualToString: @"sphere"]) {
        BOOL sphere = [shape isEqualToString: @"sphere"];
        double r = points ? 0 : outline ? 1 : sqrt(chance(p));
        if (sphere && !points) { // on the ball, seen from above
            double z = 2 * chance(p) - 1;
            r = sqrt(1 - z * z) * ([mode isEqualToString: @"volume"] ? cbrt(chance(p)) : 1);
        }
        *from = chance(p) * 2 * M_PI;
        *x = cos(*from) * r * size.width; *y = sin(*from) * r * size.width;
        if (points) *from = 0;
    }
}
static void move(LBParticle *q, const LBCell *c, double dt) {
    q->x += q->vx * dt + c->ax * dt * dt / 2; q->y += q->vy * dt + c->ay * dt * dt / 2;
    q->vx += c->ax * dt; q->vy += c->ay * dt;
    q->scale += c->scaleSpeed * dt; q->angle += q->spin * dt; q->age += dt;
    for (int i = 0; i < 4; i++) q->color[i] += c->colorSpeed[i] * dt;
}
// Goes on to `now` (once for a picture). YES: there is something to see, or there will be. reach: what the particles cover, in the layer's coordinates.
static BOOL stepParticles(CALayer *layer, double now, BOOL animated, CGRect *reach) {
    LBParticles *p = objc_getAssociatedObject(layer, &sParticlesKey);
    *reach = CGRectNull;
    NSArray *list = [(id) layer emitterCells];
    double rate = off(layer, "birthRate"), longest = off(layer, "lifetime");
    if (animated) LBAnimatedNumbers(layer, "birthRate", LBNumber, now, &rate);
    if (p == nil) {
        if ([list count] == 0 || !(rate > 0)) return NO;
        p = [[LBParticles alloc] init];
        unsigned seed = ((unsigned (*)(id, SEL)) objc_msgSend)(layer, sel_registerName("seed"));
        p->random = 0x9E3779B97F4A7C15ull ^ ((uint64_t) (seed ? seed : arc4random()) << 20 | 1);
        objc_setAssociatedObject(layer, &sParticlesKey, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [p release];
    }
    double dt = p->started ? now - p->last : 0;
    if (dt > 1) { p->count = 0; dt = 0; for (unsigned i = 0; i < p->cellCount; i++) p->due[i] = 1; } // (was hidden, or not drawn, meanwhile)
    if (p->started && dt <= 0 && list == p->list && p->count) { *reach = p->reach; return YES; } // the same picture once more
    p->started = YES; p->last = now;
    readCells(p, layer);
    size_t kept = 0;
    for (size_t i = 0; i < p->count; i++) {
        LBParticle *q = &p->at[i];
        move(q, &p->cells[q->cell], dt);
        if (q->age < q->life) p->at[kept++] = *q;
    }
    p->count = kept;
    CGPoint middle = [(id) layer emitterPosition];
    CGSize size = [(id) layer emitterSize];
    if (animated) { LBAnimatedNumbers(layer, "emitterPosition", LBPair, now, &middle.x); LBAnimatedNumbers(layer, "emitterSize", LBPair, now, &size.width); }
    NSString *shape = [(id) layer emitterShape], *mode = [(id) layer emitterMode];
    double speed = off(layer, "velocity"), larger = off(layer, "scale"), turning = off(layer, "spin");
    BOOL more = NO;
    for (unsigned i = 0; i < p->cellCount; i++) {
        const LBCell *c = &p->cells[i];
        double each = c->birthRate * rate;
        if (!(each > 0) || !(c->lifetime * longest > 0) || c->wide <= 0 || c->high <= 0) { p->due[i] = 1; continue; }
        more = YES;
        p->due[i] += each * dt;
        while (p->due[i] >= 1) {
            p->due[i] -= 1;
            if (p->count >= LB_MOST_PARTICLES) continue;
            LBParticle q = {.cell = i};
            double x, y, from;
            startOf(p, shape, mode, size, &x, &y, &from);
            q.x = middle.x + x; q.y = middle.y + y;
            double way = from + about(p, c->longitude, c->range), v = about(p, c->velocity, c->velocityRange) * speed * cos(c->latitude);
            q.vx = cos(way) * v; q.vy = sin(way) * v;
            q.scale = about(p, c->scale, c->scaleRange); q.spin = about(p, c->spin, c->spinRange) * turning;
            q.life = about(p, c->lifetime, c->lifetimeRange) * longest;
            size_t n = c->color ? CGColorGetNumberOfComponents(c->color) : 0;
            const CGFloat *k = n ? CGColorGetComponents(c->color) : NULL;
            for (int j = 0; j < 4; j++) q.color[j] = about(p, k == NULL ? 1 : j == 3 ? k[n - 1] : n >= 4 ? k[j] : k[0], c->colorRange[j]);
            move(&q, c, MIN(dt, p->due[i] / each)); // born a part of a picture ago
            if (q.age >= q.life) continue;
            if (p->count == p->room) { p->room = p->room ? p->room * 2 : 64; p->at = realloc(p->at, p->room * sizeof *p->at); }
            p->at[p->count++] = q;
        }
    }
    static int trace = -1; // LB_TRACE_PARTICLES=1
    if (trace < 0) trace = getenv("LB_TRACE_PARTICLES") != NULL;
    if (trace) {
        fprintf(stderr, "LB_PARTICLES %p (%s) %zu of %u cells, %s %s, at %g,%g size %g,%g rate %g dt %.4f\n", layer, [layer delegate] ? object_getClassName([layer delegate]) : "-", p->count, p->cellCount, [shape UTF8String], [mode UTF8String], middle.x, middle.y, size.width, size.height, rate, dt);
        if (p->count < 2) for (unsigned i = 0; i < p->cellCount; i++) fprintf(stderr, "LB_PARTICLES cell %u: rate %g life %g scale %g speed %g picture %s %gx%g\n", i, p->cells[i].birthRate, p->cells[i].lifetime, p->cells[i].scale, p->cells[i].velocity, p->cells[i].contents ? object_getClassName(p->cells[i].contents) : "-", p->cells[i].wide, p->cells[i].high);
    }
    for (size_t i = 0; i < p->count; i++) {
        const LBParticle *q = &p->at[i];
        double half = hypot(p->cells[q->cell].wide, p->cells[q->cell].high) / 2 * fabs(MAX(0, q->scale) * larger);
        CGRect one = CGRectMake(q->x - half, q->y - half, 2 * half, 2 * half);
        *reach = CGRectIsNull(*reach) ? one : CGRectUnion(*reach, one);
    }
    p->reach = *reach;
    if (!more && p->count == 0) { p->started = NO; for (unsigned i = 0; i < p->cellCount; i++) p->due[i] = 1; } // (at rest)
    return more || p->count != 0;
}

// The properties of the layer were stored without a picture being asked for.
static IMP sEmitterSetters[16];
#define LB_EMITTER_SETTERS(X) X(0, id, setEmitterCells:) X(1, float, setBirthRate:) X(2, float, setLifetime:) X(3, CGPoint, setEmitterPosition:) X(4, CGSize, setEmitterSize:) \
    X(5, id, setEmitterShape:) X(6, id, setEmitterMode:) X(7, id, setRenderMode:) X(8, float, setVelocity:) X(9, float, setScale:) X(10, float, setSpin:)
#define X(n, type, sel) static void LBEmitterSet##n(CALayer *self, SEL cmd, type value) { ((void (*)(id, SEL, type)) sEmitterSetters[n])(self, cmd, value); [self _startContextTimer]; }
LB_EMITTER_SETTERS(X)
#undef X
// "emitterCells.<name of a cell>.<value>", the documented way to change a cell of a layer.
static id namedCell(CALayer *layer, NSString *path, NSString **rest) {
    if (![path hasPrefix: @"emitterCells."]) return nil;
    NSRange dot = [path rangeOfString: @"." options: 0 range: NSMakeRange(13, [path length] - 13)];
    if (dot.location == NSNotFound) return nil;
    NSString *name = [path substringWithRange: NSMakeRange(13, dot.location - 13)];
    *rest = [path substringFromIndex: dot.location + 1];
    for (id cell in [(id) layer emitterCells]) if ([((id (*)(id, SEL)) objc_msgSend)(cell, @selector(name)) isEqual: name]) return cell;
    return nil;
}
static void (*sSetPath)(id, SEL, id, id);
static id (*sPath)(id, SEL, id);
static void LBEmitterSetPath(CALayer *self, SEL cmd, id value, NSString *path) {
    NSString *rest = nil;
    id cell = namedCell(self, path, &rest);
    if (cell == nil) { sSetPath(self, cmd, value, path); return; }
    [cell setValue: value forKeyPath: rest];
    [self _startContextTimer];
}
static id LBEmitterPath(CALayer *self, SEL cmd, NSString *path) {
    NSString *rest = nil;
    id cell = namedCell(self, path, &rest);
    return cell != nil ? [cell valueForKeyPath: rest] : sPath(self, cmd, path);
}
static void installParticles(void) {
    if (getenv("LB_NO_PARTICLES") != NULL || (sEmitterLayer = objc_getClass("CAEmitterLayer")) == Nil) { sEmitterLayer = Nil; return; }
    #define X(n, type, sel) { Method m = class_getInstanceMethod(sEmitterLayer, @selector(sel)); if (m == NULL) { sEmitterLayer = Nil; return; } }
    LB_EMITTER_SETTERS(X)
    #undef X
    #define X(n, type, sel) { Method m = class_getInstanceMethod(sEmitterLayer, @selector(sel)); sEmitterSetters[n] = method_setImplementation(m, (IMP) LBEmitterSet##n); }
    LB_EMITTER_SETTERS(X)
    #undef X
    Method set = class_getInstanceMethod(sEmitterLayer, @selector(setValue:forKeyPath:)), get = class_getInstanceMethod(sEmitterLayer, @selector(valueForKeyPath:));
    sSetPath = (void *) method_getImplementation(set); sPath = (void *) method_getImplementation(get);
    class_addMethod(sEmitterLayer, @selector(setValue:forKeyPath:), (IMP) LBEmitterSetPath, method_getTypeEncoding(set));
    class_addMethod(sEmitterLayer, @selector(valueForKeyPath:), (IMP) LBEmitterPath, method_getTypeEncoding(get));
}
