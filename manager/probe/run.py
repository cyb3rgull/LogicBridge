"""run.py <component under Library/Audio/Plug-Ins/Components> [nowindow] [K=V…]: aucheck in the test installation, on a desktop nobody sees"""
import ctypes, glob, os, subprocess, sys, time
from ctypes import wintypes as w
here=os.path.dirname(os.path.abspath(__file__)); to=os.path.join(os.environ['TEMP'],r'lb73\Windows\Local\Programs\Logic Pro'); data=os.path.join(os.environ['TEMP'],r'lb73\Windows\Local\Logic Pro'); rt=to+r'\Runtime'
name=sys.argv[1]; words=[a for a in sys.argv[2:] if '=' not in a]; user=os.path.basename(glob.glob(data+r'\Users\*')[0]); comp='/Library/Audio/Plug-Ins/Components/'+name; base=rt+r'\prefix-objc4'+comp.replace('/','\\')
env=dict(os.environ,LB_DATA_HOME=data,LB_AU_IMAGES=';'.join(glob.glob(base+r'\Contents\MacOS\*')),LOGICBRIDGE_GUEST_OBJC='1',HOME='/Users/'+user,TMPDIR=f'/Users/{user}/tmp/',LB_NO_VST3='1',LB_INSERT_LIBRARIES=rt+r'\prefix-objc4\System\Library\Frameworks\CoreServices.framework\Frameworks\LaunchServices.framework\LaunchServices'); env.update(a.split('=',1) for a in sys.argv[2:] if '=' in a)
u=ctypes.WinDLL('user32'); u.CreateDesktopW.restype=w.HANDLE; d=u.CreateDesktopW('LBCheckTest',None,None,0,0x10000000,None)
si=subprocess.STARTUPINFO(); 
class SI(ctypes.Structure): _fields_=[('cb',w.DWORD),('r',w.LPWSTR),('desktop',w.LPWSTR),('title',w.LPWSTR),*[(n,w.DWORD) for n in 'x y xs ys xc yc fill flags'.split()],('show',w.WORD),('r2',w.WORD),('r3',ctypes.c_void_p),('i',w.HANDLE),('o',w.HANDLE),('e',w.HANDLE)]
class PI(ctypes.Structure): _fields_=[('p',w.HANDLE),('t',w.HANDLE),('pid',w.DWORD),('tid',w.DWORD)]
import msvcrt
o=open(here+r'\o.txt','wb'); e=open(here+r'\e.txt','wb'); [os.set_handle_inheritable(msvcrt.get_osfhandle(f.fileno()),True) for f in (o,e)]
s=SI(); p=PI(); s.cb=ctypes.sizeof(s); s.desktop='LBCheckTest'; s.flags=0x100; s.o=msvcrt.get_osfhandle(o.fileno()); s.e=msvcrt.get_osfhandle(e.fileno())
line=f'"{rt}\\bin\\LogicPro.exe" --tolerate-missing --prefix "{rt}\\prefix-objc4" --arch x86_64 "{here}\\build\\aucheck" "{comp}" '+' '.join(words); block=''.join(f'{a}={b}\0' for a,b in sorted(env.items(),key=lambda x:x[0].upper()))+'\0'
k=ctypes.WinDLL('kernel32',use_last_error=True); t=time.time()
assert k.CreateProcessW(None,ctypes.create_unicode_buffer(line),None,None,True,0x08000400,ctypes.create_unicode_buffer(block,len(block)+1),to,ctypes.byref(s),ctypes.byref(p)),ctypes.get_last_error()
r=k.WaitForSingleObject(p.p,90000); c=w.DWORD(); 
if r: k.TerminateProcess(p.p,99)
k.GetExitCodeProcess(p.p,ctypes.byref(c)); print('exit',hex(c.value),'%.1f s'%(time.time()-t),'TIMEOUT' if r else '')
print(''.join(l for l in open(here+r'\o.txt',encoding='utf-8',errors='replace') if l.startswith('LBAU')))
