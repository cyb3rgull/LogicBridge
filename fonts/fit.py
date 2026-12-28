from fontTools.ttLib import TTFont
import numpy as np
D="""1 8;2 8;3 8;4 8;Add 26;As Played 59;Cycle Length 75;Delay 34;Destination 65;Event Type 64;From Grid 61;Input Event 66;Input Range 72;LFO 25;MIDI Controller 92;Make Up 55;Mod Wheel 70;Mode 35;Multi 29;Note Length 73;Output Offset 82;Pitch Bend 61;Process 43;Random 49;Range 38;Rate 27;Ratio 31;Re-Assign To 74;Repeats 47;Root 28;Scale 32;Single 36;Smoothing 63;Steps per ENV Pass 116;Steps per LFO Cycle 121;Sustain 42;Swing 36;Threshold 56;To 14;Transpose 59;Trigger 42;Value 34;Variation 55;Velocity Ramp 85;Velocity 47"""
D=[(x.rsplit(' ',1)[0],float(x.rsplit(' ',1)[1])) for x in D.split(';')]
import sys
for f in ('jost/package/files/jost-latin-400-normal.woff2','jost/package/files/jost-latin-500-normal.woff2'):
    t=TTFont(f); u=t['head'].unitsPerEm; cm=t.getBestCmap(); hm=t['hmtx']; o=t['OS/2']; h=t['hhea']
    print(f,u,'cap',o.sCapHeight,'x',o.sxHeight,'asc',h.ascent,h.descent,h.lineGap,len(cm), 'kern' in t,'GPOS' in t)
    w=np.array([sum(hm[cm[ord(c)]][0] for c in s)/u*13 for s,_ in D]); y=np.array([b for _,b in D])
    k,c=np.linalg.lstsq(np.c_[w,np.ones_like(w)],y,rcond=None)[0]; r=y-(k*w+c); print('k %.3f c %.2f rms %.2f'%(k,c,r.std())); print(sorted((round(float(e),1),s) for e,(s,_) in zip(r,D))[:6],sorted((round(float(e),1),s) for e,(s,_) in zip(r,D))[-6:])
for f in ('nunito-sans/package/files/nunito-sans-latin-400-normal.woff2','nunito-sans/package/files/nunito-sans-latin-500-normal.woff2','marcellus/package/files/marcellus-latin-400-normal.woff2'):
    t=TTFont(f); u=t['head'].unitsPerEm; o=t['OS/2']; h=t['hhea']; print(f,u,'cap',o.sCapHeight,'x',o.sxHeight,'asc',h.ascent,h.descent,h.lineGap,len(t.getBestCmap()),t.sfntVersion)
