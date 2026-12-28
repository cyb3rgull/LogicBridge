#!/usr/bin/env python3
# LogicBridge: install darling-cocotron AppKit's resources (the AppKit_resources list of its CMakeLists: images, nibs,
# key bindings, localized strings, substitute symbol artwork) into the guest prefix. Without them AppKit finds none of
# its own images (checkbox, radio button, pop-up arrows, alert icon, symbol substitutes) and none of its panels' nibs.
# The framework has no symlinks on this file system, so both Resources directories get the files.
import os,re,shutil,sys
C=os.path.expanduser('~/src/darling-cocotron/AppKit')
P=os.path.expanduser('$LOGICBRIDGE/outputs/LogicBridge/prefix-objc4/System/Library/Frameworks/AppKit.framework')
s=re.sub(r'#[^\n]*','',open(C+'/CMakeLists.txt').read())
items=re.search(r'set\(\s*AppKit_resources\b(.*?)\)',s,re.S).group(1).split()
n=0; missing=[]
for dst,src in zip(items[0::2],items[1::2]):
    if dst=='Info.plist': continue
    sp=os.path.join(C,src)
    if not os.path.exists(sp): missing.append(src); continue
    for root in ('Versions/C/Resources','Resources'):
        dp=os.path.join(P,root,dst)
        if os.path.isdir(sp):
            os.makedirs(dp,exist_ok=True)
            for f in os.listdir(sp): shutil.copyfile(os.path.join(sp,f),os.path.join(dp,f))
        else:
            os.makedirs(os.path.dirname(dp),exist_ok=True); shutil.copyfile(sp,dp)
    n+=1
# LogicBridge's additional symbol substitutes (Tabler icons, MIT) and the name map NSImageSymbolGlyphs.m reads.
import tarfile
t=os.path.join(os.path.dirname(os.path.abspath(__file__)),'lb-symbols.tgz')
if os.path.exists(t):
    for root in ('Versions/C/Resources','Resources'):
        tarfile.open(t).extractall(os.path.join(P,root,'SystemSymbols'))
print('installed',n,'missing',missing)
