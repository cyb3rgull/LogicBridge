"""Build a private GPU companion from the checked Cocotron renderer and our cumulative patch.

The software renderer and upload provider remain in the installed frameworks.
Extraction ranges are valid only for the exact hashes verified below.
"""
from pathlib import Path
import hashlib
import subprocess
import sys

repo=Path.cwd()
here=Path(sys.argv[1]).resolve()
here.mkdir(exist_ok=True,parents=True)
src=(repo/'../../work/r122/src/darling-cocotron').resolve()
orig=src/'QuartzCore/CARenderer.m'
patch=repo/'darling/quartzcore/CARenderer-gpu-quads.patch'
staged=here/'CARenderer.m'
def verify(p,digest):
    if hashlib.sha256(p.read_bytes()).hexdigest().upper()!=digest:raise ValueError(p)
if not staged.exists():
    verify(orig,'597C3F098C7898229B5268E963C415FBC68E8920CDBB21865F77B1F024808D50')
    verify(patch,'9CF0FFD343F91D3BD57183DA019462FD01CEF1A010EE51E09D0145942BA305CF')
    staged.write_bytes(orig.read_bytes())
    subprocess.run(['C:/Program Files/Git/usr/bin/patch.exe','--batch','--forward','--fuzz=0','--no-backup-if-mismatch','--reject-file=-','CARenderer.m','-i',patch],cwd=here,check=True)
verify(staged,'1F559A6E5571F68AECD17BD9A9CA184DA2D2AD33EF01D714AB038E906149AB6F')
base=staged.read_text(encoding='utf-8')
def change(s,a,b,n=1):
    if s.count(a)!=n: raise ValueError((s.count(a),a))
    return s.replace(a,b)
def optimize(s):
    # No cached class dispatch. A subclass may provide synthetic animation keys
    # or KVC values. Recheck dispatch at point of use before taking direct reads.
    pos='static inline BOOL lbStill(CALayer *layer) {'
    s=change(s,pos,'''static BOOL lbDirectInherited(CALayer *layer, SEL sel) {
    return class_getMethodImplementation(object_getClass(layer), sel) ==
           class_getMethodImplementation([CALayer class], sel);
}
static BOOL lbDirectHasAnimations(CALayer *layer) {
    if (!lbDirectInherited(layer, @selector(animationKeys)) ||
        !lbDirectInherited(layer, @selector(_lbHasAnimations)))
        return [[layer animationKeys] count] > 0;
    // CALayer.animationKeys normally allocates allKeys under the same lock.
    @synchronized (layer) { return [layer _lbHasAnimations]; }
}
static BOOL lbDirectDirect(CALayer *layer) {
    return lbDirectInherited(layer, @selector(valueForKey:)) &&
           lbDirectInherited(layer, @selector(animationForKey:)) &&
           lbDirectInherited(layer, @selector(_lbHasAnimations)) &&
           ![layer _lbHasAnimations];
}
'''+pos)
    s=change(s,'BOOL animating = [[layer animationKeys] count] > 0;','BOOL animating = lbDirectHasAnimations(layer);')
    s=change(s,'CGFloat depth = interpolateFloatInLayerKey(child, @"zPosition", currentTime);',
             '''// Preserve the original floatValue rounding before comparing depths.
    CGFloat depth = lbDirectDirect(child) ? (CGFloat)(float)child.zPosition :
                    interpolateFloatInLayerKey(child, @"zPosition", currentTime);''')
    s=change(s,'CGRect part = interpolateRectInLayerKey(layer, @"contentsRect", currentTime);',
             '''CGRect part = lbDirectDirect(layer) ? layer.contentsRect :
                          interpolateRectInLayerKey(layer, @"contentsRect", currentTime);''')
    # Never key off rendered pixels. Keep all geometry, contents, visibility,
    # animation and dirty-extent checks. The private byte storage is only reused
    # within this renderer, and the previous record is read before visiting children.
    s=change(s,'NSValue *old = [records objectForKey: (id) layer];',
             '''NSMutableData *old = [records objectForKey: (id) layer];
    LBSoftRecord before = {0};
    if (old) memcpy(&before, [old bytes], sizeof(before));''')
    s=change(s,'        LBSoftRecord before;\n        [old getValue: &before];\n','')
    s=change(s,'        LBSoftRecord previous;\n        [old getValue: &previous];','        LBSoftRecord previous = before;')
    s=change(s,'        LBSoftRecord previous = {.signature = 0};\n        if (old != nil)\n            [old getValue: &previous];','        LBSoftRecord previous = before;')
    s=change(s,'    [records setObject: [NSValue valueWithBytes: &record objCType: @encode(LBSoftRecord)] forKey: (id) layer];',
             '''    if (!old) {
        old = [NSMutableData dataWithLength: sizeof(record)];
        if (!old) return subtree;
        [records setObject: old forKey: (id) layer];
    }
    memcpy([old mutableBytes], &record, sizeof(record));''')
    s=change(s,'[[records objectForKey: key] getValue: &previous];','memcpy(&previous, [[records objectForKey: key] bytes], sizeof(previous));')
    s=change(s,'NSValue *known = [pass->records objectForKey: (id) layer];','NSData *known = [pass->records objectForKey: (id) layer];')
    s=change(s,'[known getValue: &record];','memcpy(&record, [known bytes], sizeof(record));')
    # A pure zPosition change must dirty the reordered image even when no
    # position, color or contents change. Selection order remains stable.
    s=change(s,'    h = lbMixFloat(h, opacity);','    h = lbMixFloat(h, opacity);\n    h = lbMixFloat(h, layer.zPosition);')
    return s
lines=base.splitlines(keepends=True)
def blocks(*ranges):
    return ''.join(''.join(lines[a-1:b])+'\n' for a,b in ranges)
headers=blocks((1,1),(3,4),(7,9),(13,45))
body=blocks((51,58),(199,554),(646,648),(1057,1098),(1592,1635),(1869,1897),(1954,2004),(2084,2255),(2597,2652),(2695,2707),(2710,2724),(2726,3059),(3064,3097))
body=change(body,'- (BOOL) _softDamage: (LBDamage *) result scale: (CGFloat) scale size: (CGSize) size full: (BOOL) full {',
'''static BOOL measureLayerDamage(CARenderer *self, LBDamage *result, CGFloat scale, CGSize size, BOOL full) {''')
body=change(body,'- (void) _lbGpuQuads: (NSMutableData *) quads scale: (CGFloat) scale size: (CGSize) size {',
'''static void emitLayerQuads(CARenderer *self, NSMutableData *quads, CGFloat scale, CGSize size) {''')
body=change(body,'NS_EXTRA(CARenderer, self)->_rootLayer','[self layer]',2)
body=body.replace('LBGpuTextureEntry','LBDirectTextureEntry')
# Keep the companion texture IDs separate from the original QuartzCore namespace.
body=body.replace('LBGpuTextureHooks.', 'LBCompanionHooks.')
body=change(body,'@interface LBDirectTextureEntry','static LBGpuHooks *liveHooks;\n#define LBCompanionHooks (*liveHooks)\n__attribute__((visibility("hidden")))\n@interface LBDirectTextureEntry')
fast=change(optimize(body),'(++nextTag & 0x7F)','(0x80u | (++nextTag & 0x7F))')
(here/'gpu.inc').write_bytes((headers+fast).encode('utf-8'))
