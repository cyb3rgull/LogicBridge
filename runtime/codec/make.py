import hashlib,urllib.request,tarfile,subprocess as sp,os,shutil
from pathlib import Path
src=Path(__file__).resolve().parent
base=src.parent
work=base.parents[1]/'work'
tmp=work/'codec'
tmp.mkdir(exist_ok=True)
os.environ.update(ZIG_GLOBAL_CACHE_DIR=str(work/'cache'),ZIG_LOCAL_CACHE_DIR=str(work/'local'))
cc=[work/'zig/ziglang/zig.exe','cc','-target','x86_64-macos','-O2','-fno-stack-protector']
libs=[]
includes=[]
def build(name,url,digest,folder,soname,sources,*flags):
 archive=tmp/(name+'.tar.gz')
 if not archive.exists():archive.write_bytes(urllib.request.urlopen(url,timeout=30).read())
 if hashlib.sha256(archive.read_bytes()).hexdigest()!=digest:raise ValueError(name)
 root=tmp/folder
 if not root.exists():
  with tarfile.open(archive) as tf:tf.extractall(tmp,filter='data')
 if name=='bzip2':shutil.copy2(root/'LICENSE',src/'bzip2-license.txt')
 else:(src/'zlib-license.txt').write_text((root/'zlib.h').read_text().split('*/')[0]+'*/'+chr(10))
 out=tmp/soname
 sp.run([*cc,'-shared',*flags,*[n+'.c' for n in sources.split()],'-Wl,-install_name,/usr/lib/'+soname,'-o',out],cwd=root,check=True)
 libs.append(out)
 includes.append('-I'+str(root))
build('zlib','https://zlib.net/fossils/zlib-1.3.1.tar.gz','9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23','zlib-1.3.1','libz.1.dylib','adler32 compress crc32 deflate infback inffast inflate inftrees trees uncompr zutil')
build('bzip2','https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz','ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269','bzip2-1.0.8','libbz2.1.0.dylib','blocksort huffman crctable randtable compress decompress bzlib','-DBZ_NO_STDIO',src/'panic.c')
sp.run([*cc,*includes,src/'probe.c',*libs,'-o',tmp/'probe.macho'],check=True)
stage=tmp/'stage'
dest=stage/'usr/lib'
dest.mkdir(exist_ok=True,parents=True)
for path in libs:shutil.copy2(path,dest/path.name)
runtime=base/'bin/LogicPro.exe'
for eager in [False,True]:
 env=os.environ.copy()
 if eager:env['WINTOSH_FORCE_EAGER_BIND']='1'
 else:env.pop('WINTOSH_FORCE_EAGER_BIND',None)
 rc=sp.run([runtime,'--prefix',stage,tmp/'probe.macho'],timeout=5,env=env).returncode
 print('codec eager',eager,'expected 77 actual',rc)
 if rc!=77:raise SystemExit(1)
target=base/'prefix/usr/lib'
target.mkdir(exist_ok=True,parents=True)
for path in libs:shutil.copy2(path,target/path.name)
shutil.copy2(tmp/'probe.macho',base/'bin/codec.macho')
