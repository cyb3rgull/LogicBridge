import os,re,subprocess,shutil,sys
SRC=os.path.expanduser('~/src'); RT=SRC+'/objc4/runtime'; SHIM=os.path.expanduser('~/src/shim')
os.makedirs(SHIM,exist_ok=True)
repos=['libplatform','libpthread','dyld','libclosure','libdispatch','Libc','libmalloc','xnu']
index={}
for r in repos:
    for root,_,files in os.walk(os.path.join(SRC,r)):
        for f in files:
            if f.endswith('.h') or f.endswith('.modulemap'):
                p=os.path.join(root,f); index.setdefault(f,[]).append(p)
def find(rel):
    base=os.path.basename(rel); cands=[p for p in index.get(base,[]) if p.endswith('/'+rel)]
    if not cands: return None
    # prefer private/include over internal source copies
    cands.sort(key=lambda p:(('private' not in p and '/include/' not in p), len(p)))
    return cands[0]
files=sys.argv[1:] or [f for f in os.listdir(RT) if f.endswith(('.mm','.m'))]
missing_unresolved=set(); copied=[]
for f in files:
    for it in range(60):
        cmd=['python3','-m','ziglang','c++' if f.endswith('.mm') else 'cc','-target','x86_64-macos.12.0','-fsyntax-only','-x','objective-c++' if f.endswith('.mm') else 'objective-c',
             '-Wno-everything','-I',SHIM,'-I',RT,'-I',SRC+'/objc4','-include',SHIM+'/lb_objc_prefix.h','-DOBJC_IS_DEBUG_BUILD=0','-fobjc-runtime=macosx-12.0']+(['-std=c++20'] if f.endswith('.mm') else [])+[os.path.join(RT,f)]
        out=subprocess.run(cmd,capture_output=True,text=True).stderr
        m=re.search(r"fatal error: '([^']+)' file not found",out)
        if not m: break
        rel=m.group(1); src=find(rel)
        if not src: missing_unresolved.add(rel); 
        dst=os.path.join(SHIM,rel); os.makedirs(os.path.dirname(dst),exist_ok=True)
        if src: shutil.copy(src,dst); copied.append((rel,src.replace(SRC+'/','')))
        else: open(dst,'w').write('#pragma once\n/* LogicBridge: header not available in Apple OSS; intentionally empty */\n')
    errs=[l for l in out.splitlines() if ' error:' in l]
    print(f, 'errors:',len(errs), (errs[0][:200] if errs else ''))
print('copied',len(copied)); [print('  ',r,'<-',s) for r,s in copied]
print('unresolved',sorted(missing_unresolved))
