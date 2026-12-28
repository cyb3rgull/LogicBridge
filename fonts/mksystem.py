"""mksystem.py <folder with Inter's static .ttf> <folder with the system font as Apple gives it> <out>: a stand-in for the system font of macOS, from Inter 4.1 (SIL OFL 1.1).
As with Liberation and Arial: letters of another design, but as wide and as tall as the originals, so that every text of Logic keeps its place. Only the
advances and the line height are measured from the original; no outline of it is used. The faces get names of their own; fonts.conf lets them answer when the original is not installed."""
import glob, os, sys
from fontTools.ttLib import TTFont, newTable
from fontTools.ttLib.tables._t_r_a_k import TrackData, TrackTableEntry
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.pens.recordingPen import DecomposingRecordingPen
inter, apple, out = sys.argv[1:4]; os.makedirs(out, exist_ok=True)
W = {'Thin': ('Ultralight', 100), 'ExtraLight': ('Thin', 200), 'Light': ('Light', 300), 'Regular': ('Regular', 400), 'Medium': ('Medium', 500), 'SemiBold': ('Semibold', 600), 'Bold': ('Bold', 700), 'ExtraBold': ('Heavy', 800), 'Black': ('Black', 900)}
def track(t, o): # how much wider or closer together text is set at each size (the runtime reads the table: companion/font_tracking.m)
	f = t['head'].unitsPerEm / o['head'].unitsPerEm; k = t['trak'] = newTable('trak'); k.version, k.format, k.reserved, k.horizData, k.vertData = 1.0, 0, 0, TrackData(), TrackData(); named = o['trak'].horizData; lowest = max([r.nameID for r in t['name'].names if r.nameID >= 256] + [255]) + 1
	for i, (value, e) in enumerate(sorted(named.items())): t['name'].setName({-1.0: 'Tight', 0.0: 'Normal', 2.0: 'Loose'}.get(value, str(value)), lowest + i, 1, 0, 0); k.horizData[value] = TrackTableEntry({size: round(v * f) for size, v in e.items()}, nameIndex=lowest + i)
def make(source, family, style, weight, original, name):
	t = TTFont(source); o = TTFont(original, lazy=True); u = t['head'].unitsPerEm; k = o['OS/2'].sCapHeight / o['head'].unitsPerEm * u / t['OS/2'].sCapHeight
	gs, g = t.getGlyphSet(), t['glyf']; new = {}
	for n in t.getGlyphOrder():
		if g[n].isComposite(): p = TTGlyphPen(None); q = DecomposingRecordingPen(gs); gs[n].draw(q); q.replay(p); new[n] = p.glyph()
	for n, x in new.items(): g[n] = x
	want = {}; oc, tc, m = o.getBestCmap(), t.getBestCmap(), o['hmtx']; f = u / o['head'].unitsPerEm
	for c, n in tc.items():
		if c in oc: want.setdefault(n, round(m[oc[c]][0] * f))
	for n in t.getGlyphOrder():
		x = g[n]; a, l = t['hmtx'][n]; a = a * k
		if x.numberOfContours > 0: x.coordinates.scale((k, k)); x.coordinates.toInt()
		wide = want.get(n, round(a))
		if x.numberOfContours > 0: # the letter itself a little narrower or wider, the rest of the difference beside it
			s = max(.94, min(1.06, wide / a)) if a else 1; x.coordinates.scale((s, 1)); x.coordinates.translate(((wide - a * s) / 2, 0)); x.coordinates.toInt(); x.recalcBounds(g); l = x.xMin
		t['hmtx'][n] = (wide, l)
	h, s2, oh = t['hhea'], t['OS/2'], o['hhea']; h.ascent, h.descent, h.lineGap = [round(v * f) for v in (oh.ascent, oh.descent, oh.lineGap)]; s2.sTypoAscender, s2.sTypoDescender, s2.sTypoLineGap = h.ascent, h.descent, h.lineGap; s2.usWinAscent, s2.usWinDescent = h.ascent, -h.descent; s2.usWeightClass = weight; s2.sCapHeight = round(o['OS/2'].sCapHeight * f); s2.sxHeight = round(s2.sxHeight * k)
	for tag in ('fpgm', 'prep', 'cvt ', 'gasp', 'hdmx', 'VDMX', 'LTSH', 'STAT', 'meta', 'DSIG'):
		if tag in t: del t[tag]
	for x in g.glyphs.values(): x.expand(g); x.removeHinting()
	italic = 'Italic' in style; nm = t['name']; keep = {i: nm.getDebugName(i) for i in (0, 13, 14)}; nm.names = []; plain = style in ('Regular', 'Bold', 'Italic', 'Bold Italic'); ps = f"{family.replace(' ', '')}-{style.replace(' ', '')}"
	for i, v in {**keep, 1: family if plain else f"{family} {style.replace(' Italic', '')}", 2: style if plain else 'Italic' if italic else 'Regular', 3: f'LogicBridge {ps}', 4: f'{family} {style}', 5: 'Version 1.0', 6: ps, 16: family, 17: style}.items():
		if v: nm.setName(v, i, 3, 1, 0x409); nm.setName(v, i, 1, 0, 0)
	if 'GSUB' in t: # (Inter turns -> into an arrow and lifts colons between digits: the original does not)
		for r in t['GSUB'].table.FeatureList.FeatureRecord:
			if r.FeatureTag == 'calt': r.Feature.LookupListIndex = []; r.Feature.LookupCount = 0
	track(t, o); t['OS/2'].fsSelection = (t['OS/2'].fsSelection & ~0x61) | (1 if italic else 0) | (0x20 if style.startswith('Bold') else 0) | (0x40 if style == 'Regular' else 0)
	t.save(os.path.join(out, name)); return k, len(want)
n = 0
for cut, family, original in (('Inter', 'LB System Text', 'SF-Pro-Text'), ('InterDisplay', 'LB System Display', 'SF-Pro-Display')):
	for w, (theirs, weight) in W.items():
		for italic in ('', 'Italic'):
			source = f"{inter}/{cut}-{(w if w != 'Regular' or not italic else '') + italic}.ttf"; first = f'{apple}/{original}-{theirs}{italic if theirs != "Regular" or not italic else "Italic"}.otf'
			if theirs == 'Regular' and italic: first = f'{apple}/{original}-RegularItalic.otf'
			style = 'Italic' if theirs == 'Regular' and italic else theirs + (' Italic' if italic else ''); k = make(source, family, style, weight, first, f"{family.replace(' ', '')}-{style.replace(' ', '')}.ttf"); n += 1; print(style, family, 'scale %.4f' % k[0], k[1], 'advances')
print(n, 'faces')
