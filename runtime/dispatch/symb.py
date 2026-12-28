import lief,sys,re,bisect
# usage: symb.py report.txt image=path ...
imgs={}
for a in sys.argv[2:]:
    k,v=a.split('=',1); b=lief.MachO.parse(v).at(0)
    syms=sorted((s.value,s.name) for s in b.symbols if s.value)
    imgs[k]=( [x for x,_ in syms], syms)
for line in open(sys.argv[1],errors='replace'):
    m=re.match(r'LB_GUEST_FRAME\[(\d+)\]=(\S+)\+0x([0-9A-F]+)',line.strip())
    if not m: continue
    name,off=m.group(2),int(m.group(3),16)
    if name in imgs:
        keys,syms=imgs[name]; i=bisect.bisect_right(keys,off)-1
        print(m.group(1),name,hex(off),syms[i][1] if i>=0 else '?','+',hex(off-keys[i]) if i>=0 else '')
    else: print(m.group(1),name,hex(off))
