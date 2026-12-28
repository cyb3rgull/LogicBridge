import struct,glob,os,sys,numpy as np
d=os.path.expanduser('$LOGICBRIDGE/work/r509/dsp-output-tap/captures/'); 
for f in sorted(glob.glob(d+sys.argv[1])):
    b=open(f,'rb').read(); rate=struct.unpack_from('<d',b,16)[0]; ch=struct.unpack_from('<I',b,40)[0]; q=64; out=[]
    while q+40<=len(b):
        cyc,fr,qpc,n,fl,by,_=struct.unpack_from('<QQQIIII',b,q); q+=40
        if fl&2: break
        out.append(np.frombuffer(b,'<f4',by//4,q) if by else np.zeros(n*ch,'f4')); q+=by
    x=np.concatenate(out).reshape(-1,ch); r=x[:,1]; j=np.abs(np.diff(r)); print(os.path.basename(f)[-7:],round(len(x)/rate,2),'s peak',abs(x).max(0).round(4),'steps > .012:',[(round(i/rate,3),round(float(j[i]),3)) for i in np.nonzero(j>.012)[0][:6]])
