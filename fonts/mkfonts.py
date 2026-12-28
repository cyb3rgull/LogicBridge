"""mkfonts.py: stand-ins for three fonts of macOS that Logic's plug-ins name (Futura, Avenir, Optima), from free ones (SIL OFL 1.1; Jost, Nunito Sans, Marcellus from @fontsource 6.0.0).
They get names of their own, the line heights of the originals and, for Futura, advances that fit the labels Logic's own nibs lay out for it (fit.py's list)."""
from fontTools.ttLib import TTFont
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.pens.recordingPen import DecomposingRecordingPen
import ctypes, freetype, numpy as np, os, shutil
src=open('fit.py').read(); ns={}; exec(src.split('import sys')[0],ns); D=ns['D']
os.makedirs('out',exist_ok=True)
def flat(t):  # no composites, so that advances and outlines can change glyph by glyph
    gs=t.getGlyphSet(); g=t['glyf']; new={}
    for n in t.getGlyphOrder():
        if g[n].isComposite(): p=TTGlyphPen(None); q=DecomposingRecordingPen(gs); gs[n].draw(q); q.replay(p); new[n]=p.glyph()
    for n,x in new.items(): g[n]=x
def shift(t,n,left,wide): # room left of the outline, and in all
    g=t['glyf'][n]; a,l=t['hmtx'][n]
    if g.numberOfContours>0: g.coordinates.translate((left,0)); g.recalcBounds(t['glyf']); l=g.xMin
    t['hmtx'][n]=(a+wide,l)
def finish(t,family,style,ps,weight,asc,desc,gap,out):
    u=t['head'].unitsPerEm; h=t['hhea']; o=t['OS/2']
    h.ascent=round(asc*u); h.descent=-round(desc*u); h.lineGap=round(gap*u); o.sTypoAscender,o.sTypoDescender,o.sTypoLineGap=h.ascent,h.descent,h.lineGap; o.usWinAscent,o.usWinDescent=h.ascent,-h.descent; o.usWeightClass=weight
    nm=t['name']; keep={i:nm.getDebugName(i) for i in (0,13,14)}; nm.names=[]
    for i,v in {**keep,1:f'{family} {style}' if style not in('Regular','Bold') else family,2:style if style in('Regular','Bold') else 'Regular',3:f'LogicBridge {ps}',4:f'{family} {style}',5:'Version 1.0',6:ps,16:family,17:style}.items():
        if v: nm.setName(v,i,3,1,0x409); nm.setName(v,i,1,0,0)
    for k in ('fpgm','prep','cvt ','gasp','hdmx','VDMX','LTSH','STAT','meta'):
        if k in t: del t[k]
    for g in t['glyf'].glyphs.values():
        g.expand(t['glyf']); g.removeHinting()
    t.flavor=None; t.save('out/'+out); print(out,os.path.getsize('out/'+out))
def fit(t,D,size,pad,lam=2.0): # advances that make the texts of D as wide as their labels, less pad
    cm=t.getBestCmap(); u=t['head'].unitsPerEm; cs=sorted({c for s,_ in D for c in s}); A=np.array([[s.count(c) for c in cs] for s,_ in D],float)
    base=np.array([t['hmtx'][cm[ord(c)]][0]/u*size for c in cs]); y=np.array([b for _,b in D])-pad
    print('wide by %.3f'%(np.sum(A@base)/np.sum(y)))
    d=np.linalg.solve(A.T@A+lam*np.eye(len(cs)),A.T@(y-A@base)); r=y-A@(base+d); print('left over rms %.2f worst %.2f'%(r.std(),r.min()),{c:round(x/size,3) for c,x in zip(cs,d)})
    for c,x in zip(cs,d): w=round(x/size*u); shift(t,cm[ord(c)],w//2,w)
def scale(t,k): # all of a font smaller or larger
    for n in t.getGlyphOrder():
        g=t['glyf'][n]; a,l=t['hmtx'][n]
        if g.numberOfContours>0: g.coordinates.scale((k,k)); g.coordinates.toInt(); g.recalcBounds(t['glyf']); l=g.xMin
        t['hmtx'][n]=(round(a*k),l)
O='''A# & B ONLY 68;CURRENT 51;DRY 23;EXTENDED BASS 91;HARDWARE CONTROLLER 138;HARMONIC 62;MIDI CONTROLLER 102;MODE 34;MOTOR CONTROL 97;OFF 21;ON 18;PERCUSSION 76;POST 27;PRE 19;RANGE 38;ROTOR 38;SPEED MIDI CONTROL 119;SWEEP MIDI CTRL 94;TYPE 25;ULTRA BASS 61;VOLUME 51'''
O=[(x.rsplit(' ',1)[0],float(x.rsplit(' ',1)[1])) for x in O.split(';')]
# Futura Medium
t=TTFont('jost/package/files/jost-latin-500-normal.woff2'); flat(t); fit(t,D,13,1.0)
finish(t,'LB Geometric','Medium','LBGeometric-Medium',500,1.039,.260,.029,'LBGeometric-Medium.ttf')
# Avenir
for w,s in ((300,'Light'),(400,'Roman'),(500,'Medium')):
    t=TTFont(f'nunito-sans/package/files/nunito-sans-latin-{w}-normal.woff2'); flat(t); finish(t,'LB Humanist',s,'LBHumanist-'+s,w,1.0,.366,0,f'LBHumanist-{s}.ttf')
# Optima Bold: Marcellus has one weight, its outlines grow by 1/24 em
t=TTFont('marcellus/package/files/marcellus-latin-400-normal.woff2'); flat(t); t.flavor=None; t.save('/tmp/fonts/m.ttf'); f=freetype.Face('/tmp/fonts/m.ttf'); u=t['head'].unitsPerEm; grow=u//24
for i,n in enumerate(t.getGlyphOrder()):
    g=t['glyf'][n]; a,l=t['hmtx'][n]
    if g.numberOfContours<=0: continue
    f.load_glyph(i,freetype.FT_LOAD_NO_SCALE|freetype.FT_LOAD_NO_HINTING); o=f.glyph.outline; e=freetype.FT_Outline_Embolden(ctypes.byref(o._FT_Outline),grow); assert e==0
    pts=o.points; assert len(pts)==len(g.coordinates),n
    for k,(x,yy) in enumerate(pts): g.coordinates[k]=(x,yy-grow//2)
    g.recalcBounds(t['glyf']); t['hmtx'][n]=(a+grow,g.xMin)
scale(t,.965); fit(t,O,11,1.0,60.0)
finish(t,'LB Flared','Bold','LBFlared-Bold',700,.919,.268,.024,'LBFlared-Bold.ttf')
for p,n in (('jost','Jost'),('nunito-sans','NunitoSans'),('marcellus','Marcellus')): shutil.copy(f'{p}/package/LICENSE',f'out/OFL-{n}.txt')
