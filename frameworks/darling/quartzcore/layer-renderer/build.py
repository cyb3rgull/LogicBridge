"""Build the compatible GPU module without installing it. Run from LogicBridge.
python -B darling/quartzcore/layer-renderer/build.py ../../work/<new-dir>
"""
from pathlib import Path
import hashlib,os,re,subprocess,sys
sources=Path(__file__).resolve().parent
repo=Path.cwd()
work=(repo/'../../work').resolve()
here=Path(sys.argv[1]).resolve()
if here.parent!=work: raise ValueError('Choose an isolated child of the work directory')
if here.exists() and any(here.iterdir()): raise ValueError('Use a new empty staging directory')
here.mkdir(exist_ok=True)
sys.argv[1:]=sys.argv[2:]
prefix=repo/'prefix-objc4'
fw=prefix/'System/Library/Frameworks'
pf=prefix/'System/Library/PrivateFrameworks'
sdk=work/'LBMacSDK'
src=work/'r122/src/darling-cocotron'
old=work/'r289/build'
orig=old/'liblbappkitcompat.dylib'
name='liblbappkitcompat.dylib'
active=prefix/'usr/lib'/name
qc=fw/'QuartzCore.framework/Versions/A/QuartzCore'
def verify(p,sha):
    if hashlib.sha256(p.read_bytes()).hexdigest().upper()!=sha:
        raise RuntimeError(f'not the verified baseline: {p}')
stable='8A6A056D0524F6857086D60EDF14B8B9BC3D845606639888E9B83ECE42494A44'
active_before=hashlib.sha256(active.read_bytes()).hexdigest().upper()
for f in [orig,work/'r379/snapshot'/name]:verify(f,stable)
for f in [qc,fw/'QuartzCore.framework/QuartzCore']:
    verify(f,'B38405A5802F70F9BD77D125E9C62EF1D652EDB2FCE6A02F4464024C2D7AC865')
verify(old/'lb_appkit_compat.o','52A20F233CEA7D158A05C602B2C57697CF915A9E4CC98D3A72B5F47C69140680')
verify(old/'lb_menu_event.o','727AD4AEAD9CB93F3F2BA5492ECEE863E9CF9E292C4002ABADEB5E52F81257A0')
for f in [prefix/'usr/lib/libobjc.A.dylib',old/'libobjc.dylib']:
    verify(f,'059A85E1B363FC3B1D82FF3E1D147345CA1998650FC7CDED8691B1BEE4C4097E')
for f in [fw/'CoreGraphics.framework/CoreGraphics',old/'libCoreGraphics.dylib']:
    verify(f,'F4BB5F54F0B2C3E26C6F56DDB50C7AD63CF89571BB66AAC31461D0897EFA64B4')
subprocess.run([sys.executable,'-B',sources/'prepare_renderer.py',here],check=True)
(here/'renderer.m').write_bytes((sources/'renderer.m').read_bytes())
if sys.argv[1:]==['--stage-only']:
    print('staged',here/'gpu.inc')
    raise SystemExit(0)
if sys.argv[1:] not in ([],['--syntax-only']): raise SystemExit('unsupported arguments')
flags=['-target','x86_64-apple-macos13.0','-isysroot',sdk,'-idirafter',sdk/'usr/include','-iframework',sdk/'System/Library/Frameworks','-fblocks','-fconstant-cfstrings','-fexceptions','-fobjc-exceptions','-fvisibility=hidden','-DLOGICBRIDGE=1','-DDARLING=1','-DOBJC_OLD_DISPATCH_PROTOTYPES=1','-DDEPLOYMENT_TARGET_MACOSX=1','-D__CONSTANT_CFSTRINGS__=1']
for p in [src/'CoreGraphics/include',src/'QuartzCore',src/'QuartzCore/include',src/'CoreText',work/'appkit-build-3juw9mu_/include',src,src/'Onyx2D/include',src/'CoreText/include']:flags.extend(['-I',p])
for h in ['math.h','stdlib.h','CoreFoundation/CoreFoundation.h','Foundation/Foundation.h']: flags.extend(['-include',h])
flags+=['-idirafter',work/'r271/includes','-idirafter',work/'apple/shim','-Wno-nullability-completeness','-Wno-deprecated-objc-pointer-introspection','-Wno-missing-selector-name']
env=dict(os.environ,ZIG_LOCAL_CACHE_DIR=str(here/'zig-local'),ZIG_GLOBAL_CACHE_DIR=str(here/'zig-global'),TEMP=str(here),TMP=str(here))
def run(command):
    subprocess.run(command,cwd=here,env=env,check=True)
if sys.argv[1:]:
    run(['clang',*flags,'-x','objective-c','-fsyntax-only','renderer.m'])
    raise SystemExit(0)
run(['clang',*flags,'-x','objective-c','-O2','-g0','-c','renderer.m','-o','renderer.o'])
command=[work/'zig/ziglang/zig.exe','cc','-target','x86_64-macos.13.0','-isysroot',sdk,'-O2','-g0','-dynamiclib','-o',name,
    old/'lb_appkit_compat.o',old/'lb_menu_event.o','renderer.o',old/'libobjc.dylib',old/'libCoreGraphics.dylib',
    '-F',fw,'-F',pf]
for framework in ['Foundation','CoreFoundation','QuartzCore','Onyx2D']:
    command.extend(['-framework',framework])
command+=['-Wl,-install_name,/usr/lib/'+name]
run(command)
def symbols(path,flags):
    out=subprocess.check_output(['llvm-nm',flags,path]).decode(errors='replace')
    return {line.split()[-1] for line in out.splitlines() if line.strip()}
def deps(path):
    out=subprocess.check_output(['llvm-objdump','--macho','--dylibs-used',path]).decode(errors='replace')
    return {line.strip().split(' (compatibility')[0] for line in out.splitlines()[1:] if line.strip()}
built=here/name
for label,fn in [('exports',lambda f:symbols(f,'-gU')),('imports',lambda f:symbols(f,'-gu')),('deps',deps)]:
    a,b=fn(orig),fn(built)
    diff='\n'.join(['- '+v for v in sorted(a-b)]+['+ '+v for v in sorted(b-a)])
    (here/(label+'.txt')).write_text(diff,encoding='utf-8',newline='\n')
    print(label,'old',len(a),'new',len(b),'removed',len(a-b),'added',len(b-a))
    if a-b or (label=='exports' and a!=b):
        raise RuntimeError('lost existing ABI or additional public symbols: '+label)
    if label=='deps' and not b-a<={'/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation','/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation','/System/Library/Frameworks/QuartzCore.framework/Versions/A/QuartzCore','/System/Library/PrivateFrameworks/Onyx2D.framework/Versions/A/Onyx2D'}:
        raise RuntimeError('unexpected dependency')
verify(active,active_before)
print('Verified build',built,hashlib.sha256(built.read_bytes()).hexdigest())

