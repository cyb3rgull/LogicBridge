# strip_stubs.py <darling Accelerate dir> <lb_vdsp_logicbridge.c>: comments out Darling's empty stubs
# ("void* NAME(void) { if (verbose) puts("STUB: NAME called"); return NULL; }") for every function the
# LogicBridge file defines, so that only the real implementation is linked. Idempotent.
import re,sys,glob,os
root,impl=sys.argv[1],sys.argv[2]
src=open(impl).read()
names=set(re.findall(r'^(?:void|void \*|void\*)\s*\*?\s*(\w+)\s*\(',src,re.M))|set(re.findall(r'^LB_\w+\((\w+),',src,re.M))|set(re.findall(r'^(?!static)[A-Za-z_][\w ]*?[ *](\w+)\s*\(',src,re.M))
pat=re.compile(r'(?<!/\* LogicBridge: implemented in lb_vdsp_logicbridge.c\n)^void\*\s*(\w+)\(void\)\n\{\n[^{}]*?STUB: \1 called[^{}]*?\}\n',re.M)
for f in glob.glob(os.path.join(root,'**/*.c'),recursive=True):
    if '/tests/' in f: continue
    t=open(f).read()
    spans=[(c.start(),c.end()) for c in re.finditer(r'/\*.*?\*/',t,re.S)]
    def inside(i): return any(a<=i<b for a,b in spans)
    def rep(m): return m.group(0) if inside(m.start()) else '/* LogicBridge: implemented in lb_vdsp_logicbridge.c\n'+m.group(0)+'*/\n' if m.group(1) in names else m.group(0)
    u=pat.sub(rep,t)
    if u!=t: open(f,'w').write(u); print(f,t.count('STUB:')-u.count('STUB:')+ (u.count('LogicBridge: implemented')))
