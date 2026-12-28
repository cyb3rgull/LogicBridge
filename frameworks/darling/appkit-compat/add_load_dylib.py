#!/usr/bin/env python3
# LogicBridge: add an LC_LOAD_DYLIB to a small dylib without moving its contents, by reusing the space of load
# commands a dylib does not need (LC_LOAD_DYLINKER, LC_SOURCE_VERSION, an empty LC_DATA_IN_CODE).
# LB_DROP_FUNCTION_STARTS=1 also frees LC_FUNCTION_STARTS (16 bytes; debugger data, the Wintosh loader does not read
# it - checked in loader/darling_windows_macho.cpp; its LINKEDIT bytes stay where they are).
# Usage: add_load_dylib.py <in> <out> <install name> [reexport]   (reexport: LC_REEXPORT_DYLIB instead of LC_LOAD_DYLIB)
import struct,sys,os
src,dst,name=sys.argv[1],sys.argv[2],sys.argv[3].encode()
NEW=0x8000001f if len(sys.argv)>4 and sys.argv[4]=='reexport' else 0xc
d=bytearray(open(src,'rb').read())
magic,cpu,sub,ftype,ncmds,sizeofcmds,flags,res=struct.unpack_from('<IiiIIIII',d,0)
assert magic==0xfeedfacf and ftype==6, 'not a 64-bit dylib'
LC_LOAD_DYLIB,LC_LOAD_DYLINKER,LC_SOURCE_VERSION,LC_DATA_IN_CODE=0xc,0xe,0x2a,0x29
off=32; keep=[]; freed=0
for _ in range(ncmds):
    cmd,size=struct.unpack_from('<II',d,off); body=bytes(d[off:off+size])
    if cmd in (LC_LOAD_DYLIB,0x8000001f) and body[24:].split(b'\0')[0]==name: sys.exit('already present')
    drop=cmd in (LC_LOAD_DYLINKER,LC_SOURCE_VERSION) or (cmd==0x26 and os.environ.get('LB_DROP_FUNCTION_STARTS')=='1') or (cmd==LC_DATA_IN_CODE and struct.unpack_from('<II',body,8)[1]==0)
    if drop: freed+=size
    else: keep.append(body)
    off+=size
need=(24+len(name)+1+7)&~7
assert freed>=need, 'only %d bytes free, need %d'%(freed,need)
lc=struct.pack('<IIIIII',NEW,freed,24,2,0x10000,0x10000)+name
lc+=b'\0'*(freed-len(lc))
cmds=b''.join(keep)+lc
assert len(cmds)==sizeofcmds
d[32:32+sizeofcmds]=cmds
struct.pack_into('<I',d,16,len(keep)+1)
open(dst,'wb').write(d)
print('added',name.decode(),'load commands',ncmds,'->',len(keep)+1)
