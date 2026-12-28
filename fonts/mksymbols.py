"""mksymbols.py <Framework7 svg folder> <symbole.json> <Inter-Medium.ttf> <out.otf>

Builds LBSymbols-Regular: the free stand-in for the symbol font of macOS, which this program may not carry.
Every drawing comes from Framework7 Icons 5.0.5 (MIT, Copyright 2016 Vladimir Kharlampidi), from a letter of Inter
(OFL 1.1), or is put together here from simple shapes. symbole.json holds, for each symbol name, the code point under
which the runtime asks for it and the measures of its place (left, bottom, right, top in thousandths), so that nothing
in a window moves; no outline of Apple's is read or used.
Needs fontTools, picosvg and skia-pathops.
"""
import json, os, re, sys, math
import pathops
from pathops import Path, op, PathOp, LineCap, LineJoin
from picosvg.svg import SVG
from fontTools.ttLib import TTFont
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.t2CharStringPen import T2CharStringPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.boundsPen import BoundsPen

svgs, table, letters, out = sys.argv[1:5]
T = json.load(open(table, encoding='utf-8'))
have = {f[:-4] for f in os.listdir(svgs) if f.endswith('.svg')}
inter = TTFont(letters); letterset = inter.getGlyphSet(); lettermap = inter.getBestCmap()

# ---- shapes: everything in a field of 56 x 56, y upwards
def bounds(p):
    b = BoundsPen(None); p.draw(b); return b.bounds
def turned(p, m):
    q = Path(); p.draw(TransformPen(q.getPen(), m)); return q
def move(p, x, y): return turned(p, (1, 0, 0, 1, x, y))
def zoom(p, s, cx=28, cy=28): return turned(p, (s, 0, 0, s, cx - s * cx, cy - s * cy))
def rot(p, deg):
    c, s = math.cos(math.radians(deg)), math.sin(math.radians(deg))
    return turned(p, (c, s, -s, c, 28 - c * 28 + s * 28, 28 - s * 28 - c * 28))
def mirror(p): return turned(p, (-1, 0, 0, 1, 56, 0))
def clean(p):
    q = Path(p); q.simplify(fix_winding=True); return q
def add(*ps):
    r = ps[0]
    for p in ps[1:]: r = op(r, p, PathOp.UNION, fix_winding=True)
    return r
def cut(a, *ps):
    for p in ps: a = op(a, p, PathOp.DIFFERENCE, fix_winding=True)
    return a
def centre(p, cx=28, cy=28):
    b = bounds(p); return move(p, cx - (b[0] + b[2]) / 2, cy - (b[1] + b[3]) / 2)
def fit(p, w, h, cx=28, cy=28):
    b = bounds(p); s = min(w / (b[2] - b[0]), h / (b[3] - b[1]))
    return turned(p, (s, 0, 0, s, cx - s * (b[0] + b[2]) / 2, cy - s * (b[1] + b[3]) / 2))
def line(points, w=3, closed=False, cap=LineCap.ROUND_CAP, join=LineJoin.ROUND_JOIN):
    p = Path(); n = p.getPen(); n.moveTo(points[0])
    for a in points[1:]: n.lineTo(a)
    n.closePath() if closed else n.endPath()
    p.stroke(w, cap, join, 4); p.convertConicsToQuads(); return clean(p)
def lines(*ls, w=3): return add(*[line(l, w) for l in ls])
def box(x0, y0, x1, y1, r=0):
    p = Path(); n = p.getPen(); k = r * .4477
    if not r:
        n.moveTo((x0, y0)); n.lineTo((x1, y0)); n.lineTo((x1, y1)); n.lineTo((x0, y1)); n.closePath(); return p
    n.moveTo((x0 + r, y0)); n.lineTo((x1 - r, y0)); n.curveTo((x1 - k, y0), (x1, y0 + k), (x1, y0 + r)); n.lineTo((x1, y1 - r))
    n.curveTo((x1, y1 - k), (x1 - k, y1), (x1 - r, y1)); n.lineTo((x0 + r, y1)); n.curveTo((x0 + k, y1), (x0, y1 - k), (x0, y1 - r))
    n.lineTo((x0, y0 + r)); n.curveTo((x0, y0 + k), (x0 + k, y0), (x0 + r, y0)); n.closePath(); return p
def frame(x0, y0, x1, y1, r, w=3): return cut(box(x0, y0, x1, y1, r), box(x0 + w, y0 + w, x1 - w, y1 - w, max(.1, r - w)))
def disc(x, y, r): return box(x - r, y - r, x + r, y + r, r)
def ring(x, y, r, w=3): return cut(disc(x, y, r), disc(x, y, r - w))
def text(s, h=None, w=None):
    p = Path(); x = 0
    for c in s:
        g = lettermap[ord(c)]; letterset[g].draw(TransformPen(p.getPen(glyphSet=letterset), (1, 0, 0, 1, x, 0))); x += letterset[g].width
    p = clean(p); b = bounds(p); H = (lambda q: q[3] - q[1])(bounds_of('H'))
    s = h / H if h else 1
    if w: s = min(s, w / (b[2] - b[0]))
    return centre(turned(p, (s, 0, 0, s, 0, 0)))
def bounds_of(c):
    b = BoundsPen(letterset); letterset[lettermap[ord(c)]].draw(b); return b.bounds

def svg(name):
    s = SVG.parse(os.path.join(svgs, name + '.svg')).topicosvg()
    p = Path()
    for shape in s.shapes():
        q = shape.as_path(); one = Path(); n = one.getPen(); open_ = False
        for cmd, a in q.explicit_lines().absolute().arcs_to_cubics().expand_shorthand().as_cmd_seq():
            if cmd == 'M':
                if open_: n.closePath()
                n.moveTo((a[0], 56 - a[1])); open_ = True
            elif cmd == 'L': n.lineTo((a[0], 56 - a[1]))
            elif cmd == 'C': n.curveTo(*[(a[i], 56 - a[i + 1]) for i in (0, 2, 4)])
            elif cmd == 'Q': n.qCurveTo(*[(a[i], 56 - a[i + 1]) for i in (0, 2)])
            elif cmd == 'Z': n.closePath(); open_ = False
            else: raise ValueError(cmd)
        if open_: n.closePath()
        p = one if not len(list(p)) else add(p, one)
    return clean(p)

# ---- from the name of a symbol to a drawing
ALIAS = {'magnifyingglass': 'search', 'magnifyingglass.circle': 'search_circle', 'plus.magnifyingglass': 'zoom_in', 'minus.magnifyingglass': 'zoom_out',
  'questionmark': 'question', 'questionmark.circle': 'question_circle', 'questionmark.square': 'question_square', 'questionmark.diamond': 'question_diamond',
  'message': 'chat_bubble', 'mappin': 'map_pin', 'mappin.and.ellipse': 'map_pin_ellipse', 'mappin.slash': 'map_pin_slash', 'safari': 'compass',
  'line.3.horizontal.decrease': 'line_horizontal_3_decrease', 'line.3.horizontal.decrease.circle': 'line_horizontal_3_decrease_circle',
  'display': 'device_desktop', 'doc.text.magnifyingglass': 'doc_text_search', 'app.gift': 'gift_alt',
  'square.and.arrow.down.on.square': 'square_arrow_down_on_square', 'square.and.arrow.up.on.square': 'square_arrow_up_on_square',
  'icloud.and.arrow.down': 'cloud_download', 'icloud.and.arrow.up': 'cloud_upload', 'infinity': 'infinite', 'text.viewfinder': 'doc_text_viewfinder',
  'arrow.up.forward.app': 'arrow_up_right_square', 'square.2.stack.3d': 'layers', 'scissors.badge.ellipsis': 'scissors'}
WORDS = [('gearshape', 'gear_alt'), ('icloud', 'cloud'), ('video', 'videocam'), ('backward', 'left'), ('forward', 'right'), ('leading', 'left'),
  ('trailing', 'right'), ('snowflake', 'snow'), ('wave.1', '1'), ('wave.2', '2'), ('wave.3', '3')]
SIGNS = dict(dollarsign='$', centsign='¢', sterlingsign='£', yensign='¥', eurosign='€', florinsign='ƒ', wonsign='₩', dongsign='₫', sheqelsign='₪', liraSign='₤',
  lirasign='₤', turkishlirasign='₺', rublesign='₽', rupeesign='₨', indianrupeesign='₹', bitcoinsign='₿', francsign='₣', nairasign='₦', pesosign='₱', pesetasign='₧',
  kipsign='₭', tugriksign='₮', hryvniasign='₴', guaranisign='₲', cedisign='₵', coloncurrencysign='₡', cruzeirosign='₢', australsign='₳', tengesign='₸', millsign='₥',
  bahtsign='฿', larisign='₾', manatsign='₼')
def file_of(n):
    n = n.lstrip('/'); full = n.endswith('.fill'); b = n[:-5] if full else n
    if b in ALIAS: return next((f for f in ([ALIAS[b] + '_fill'] if full else [ALIAS[b]]) if f in have), None)
    m = n
    for a, c in WORDS: m = m.replace(a, c)
    for c in ('_'.join(n.split('.')), '_'.join(w for w in n.split('.') if w not in ('and', 'on')), '_'.join(w for w in m.split('.') if w not in ('and', 'on'))):
        if c in have: return c
def badge(base, sign, r=10.5, x=45, y=11, solid=True):
    'a sign on a disc in the lower right corner, free of the base'
    d = cut(disc(x, y, r), fit(sign, r * 1.15, r * 1.15, x, y)) if solid else fit(sign, r * 2, r * 2, x, y)
    return add(cut(base, disc(x, y, r + 3)), d)
def slashed(p): return add(cut(p, line([(9, 53), (53, 9)], 5)), line([(6, 51), (50, 7)], 3))
def own(n):
    'drawings of our own'
    if n == 'chevron.up.chevron.down':
        t = T['codes'][n]['box']; h = 34 * (t[3] - t[1]) / (t[2] - t[0]) / 2 - 2.4
        return lines([(12.7, 28 + h - 14), (28, 28 + h), (43.3, 28 + h - 14)], [(12.7, 28 - h + 14), (28, 28 - h), (43.3, 28 - h + 14)], w=4.7)
    D = [(28, 53), (53, 28), (28, 3), (3, 28)]
    if n == 'diamond': return line([(28, 50), (50, 28), (28, 6), (6, 28)], 5, True)
    if n == 'diamond.fill': return add(clean(poly(D)), line(D, 5, True))
    if n in ('octagon', 'octagon.fill'):
        P = [(28 + 25 * math.cos(math.radians(22.5 + 45 * i)), 28 + 25 * math.sin(math.radians(22.5 + 45 * i))) for i in range(8)]
        return line(P, 3.2, True) if n == 'octagon' else add(clean(poly(P)), line(P, 3.2, True))
    if n == 'clock.arrow.circlepath': c = cut(ring(31, 28, 23, 3.4), box(0, 21, 14, 28)); h = clean(poly([(1, 30), (17, 30), (9, 20)])); return add(cut(c, line([(1, 30), (17, 30), (9, 20)], 3, True)), h, line([(1, 30), (17, 30), (9, 20)], 1, True), line([(31, 41), (31, 27.5), (39, 19.5)], 3.2))
    if n == 'pianokeys':
        return cut(box(3, 9, 53, 47, 5), *[line([(x, 8), (x, 26)], 2) for x in (15.5, 28, 40.5)], *[box(x - 3.6, 24, x + 3.6, 48, 1.2) for x in (15.5, 28, 40.5)])
    if n in ('ruler', 'ruler.fill'):
        t = lines(*[[(x, 38), (x, 32 if i % 2 else 28.5)] for i, x in enumerate((12, 20, 28, 36, 44))], w=2.8)
        return add(frame(1, 17, 55, 39, 4), t) if n == 'ruler' else cut(box(1, 17, 55, 39, 4), t)
    if n in ('scroll', 'scroll.fill'):
        body = [(15, 11), (15, 45), (19, 49), (44, 49), (41, 45), (41, 11)]
        t = lines([(21, 38), (35, 38)], [(21, 31), (35, 31)], [(21, 24), (31, 24)], w=2.6)
        roll = add(frame(8, 6, 48, 16, 5), line([(44, 49), (49, 45), (49, 39), (41, 39)], 3))
        return add(line(body[:4], 3), line([(41, 46), (41, 14)], 3), line([(44, 49), (41, 45)], 3), roll, t) if n == 'scroll' else cut(add(clean(poly(body)), line(body, 3), box(8, 6, 48, 16, 5), roll), t)
    if n in ('square.grid.3x3', 'square.grid.3x3.fill'):
        return add(*[(frame if n.endswith('3') else box)(4 + 17 * i, 4 + 17 * j, 18 + 17 * i, 18 + 17 * j, 3) for i in range(3) for j in range(3)])
    if n == 'square.grid.3x3.square': return add(get('square'), *[box(15 + 10 * i, 15 + 10 * j, 21 + 10 * i, 21 + 10 * j, 1.4) for i in range(3) for j in range(3)])
    if n == 'circle.grid.2x2.fill': return add(*[disc(16 + 24 * i, 16 + 24 * j, 9.5) for i in (0, 1) for j in (0, 1)])
    if n == 'circle.grid.2x2': return add(*[ring(16 + 24 * i, 16 + 24 * j, 9.5) for i in (0, 1) for j in (0, 1)])
    if n == 'text.magnifyingglass':
        return add(get('magnifyingglass'), line([(15, 38), (31, 38)], 3.2), line([(18, 30), (28, 30)], 3.2))
    if n in ('waveform.slash',): return slashed(get('waveform'))
    if n in ('icloud.slash', 'icloud.slash.fill'): return slashed(get('icloud' + n[12:]))
    if n in ('video.slash', 'video.slash.fill'): return slashed(get('video' + n[11:]))
    if n.startswith('person.fill.'): return add(move(get('person.fill'), -8, 0), add(*[move(fit(get(n[12:]), 21, 21, 48, 34), a, b) for a in (0, .8) for b in (0, .8)]))
    if n in ('gearshape.2', 'gearshape.2.fill'):
        g = get('gearshape' + n[11:]); return add(fit(g, 33, 33, 18, 35), fit(g, 26, 26, 42, 15))
    if n in ('menubar.arrow.down.rectangle', 'menubar.arrow.up.rectangle'):
        up = 'up' in n; a = lines([(28, 13), (28, 30)], [(21, 20), (28, 13), (35, 20)])
        return add(frame(3, 5, 53, 51, 7), cut(box(3, 38, 53, 51, 7), box(3, 30, 53, 38)), box(3, 38, 53, 44), rot_at(a, 180, 28, 21.5) if up else a)
    if n.startswith('keyboard.chevron.compact.left'): return add(move(fit(get('keyboard'), 44, 44), 6, 0), line([(4, 34), (1, 28), (4, 22)], 3))
    if n in ('rectangle.portrait', 'rectangle.portrait.fill'): return rot(get('rectangle' + n[18:]), 90)
    if n == 'slider.vertical.3': return rot(get('slider.horizontal.3'), 90)
    if n == 'ellipsis.rectangle': return add(get('rectangle'), *[disc(x, 28, 3) for x in (17, 28, 39)])
    if n == 'ellipsis.rectangle.fill': return cut(get('rectangle.fill'), *[disc(x, 28, 3) for x in (17, 28, 39)])
    if n.startswith('list.bullet.rectangle'):
        up = 'portrait' in n; full = n.endswith('fill'); b = get('rectangle' + ('.portrait' if up else '') + ('.fill' if full else ''))
        x0, x1 = (18, 38) if up else (13, 43); ys = (38, 28, 18) if up else (35, 28, 21)
        t = add(*[add(disc(x0 + 1, y, 2), line([(x0 + 7, y), (x1, y)], 2.8)) for y in ys]); return (cut if full else add)(b, t)
    if n == 'macwindow.badge.plus': return badge(get('macwindow'), get('plus'))
    if n in ('terminal', 'terminal.fill'):
        t = lines([(13, 37), (21, 30), (13, 23)], [(24, 23), (34, 23)]); f = n.endswith('fill')
        return (cut if f else add)((box if f else frame)(3, 8, 53, 48, 7), t)
    if n in ('cpu', 'memorychip'):
        legs = lines(*[l for v in (20, 28, 36) for l in ([(v, 1.5), (v, 10)], [(v, 46), (v, 54.5)])], w=2.8)
        if n == 'cpu': legs = add(legs, rot(legs, 90)); return add(cut(legs, box(9, 9, 47, 47, 6)), frame(9, 9, 47, 47, 6), frame(18, 18, 38, 38, 3))
        return add(cut(legs, box(3, 9, 53, 47, 6)), frame(3, 9, 53, 47, 6), ring(12, 17, 3, 2))
    if n in ('text.book.closed', 'text.book.closed.fill', 'book.closed', 'book.closed.fill'):
        f = n.endswith('fill'); b = add((box if f else frame)(9, 4, 47, 52, 6)); s = line([(12, 13), (45, 13)], 2.8)
        t = lines([(20, 41), (36, 41)], [(20, 34), (36, 34)], w=2.8) if n.startswith('text') else None
        b = (cut if f else add)(b, s); return b if t is None else (cut if f else add)(b, t)
    if n.startswith('square.3.stack.3d') or n.startswith('square.2.stack.3d.'):
        k = int(n[7]); part = n.split('.')[4] if len(n.split('.')) > 4 else ''; r = None
        names = ['bottom', 'middle', 'top'] if k == 3 else ['bottom', 'top']
        for i, w in enumerate(names):
            y = 17 + i * (11 if k == 3 else 16); d = [(28, y + 13), (52, y), (28, y - 13), (4, y)]; full = add(clean(poly(d)), line(d, 3, True))
            r = full if r is None and w == part else line(d, 3, True) if r is None else add(cut(r, add(full, line(d, 7, True))), full if w == part else line(d, 3, True))
        return r
    if n in ('speaker.plus', 'speaker.minus', 'speaker.plus.fill', 'speaker.minus.fill'):
        w = n.split('.'); return add(move(get('speaker' + ('.fill' if w[-1] == 'fill' else '')), -5, 0), fit(get(w[1]), 14, 14, 47, 28))
    if n == 'plus.square.dashed':
        return add(cut(get('square'), *[box(a, 0, a + 5, 56) for a in (14, 25.5, 37)], *[box(0, a, 56, a + 5) for a in (14, 25.5, 37)]), fit(get('plus'), 24, 24))
    if n.startswith('livephoto') and n == 'livephoto': return add(disc(28, 28, 6), ring(28, 28, 14), *[disc(28 + 24 * math.cos(t * math.pi / 15), 28 + 24 * math.sin(t * math.pi / 15), 1.4) for t in range(30)])
    if n == 'atom': return add(disc(28, 28, 4), *[rot(oval(24, 9), a) for a in (30, 90, 150)])
    if n in ('paintbrush.pointed', 'paintbrush.pointed.fill'): return get('paintbrush' + n[18:])
    if n in ('delete.backward', 'delete.forward', 'delete.backward.fill', 'delete.forward.fill'): return svg(n.replace('backward', 'left').replace('forward', 'right').replace('.', '_'))
    if n.startswith('hand.point.up'): return mirror(rot(get('hand.point.left' + n[13:]), -90))
    if n in ('tag', 'tag.fill'): return mirror(svg(n.replace('.', '_')))
    if n == 'network': return rot(get('globe'), 25)
    if n == '1.magnifyingglass': return add(get('magnifyingglass'), move(text('1', 17), -5, 5))
    if n == 'x.squareroot': return add(line([(3, 26), (9, 30), (17, 8), (26, 48), (53, 48)], 3), fit(text('x', 20), 20, 18, 39, 22))
    if n == 'aspectratio': return add(frame(3, 9, 53, 47, 6), line([(3, 34), (33, 34), (33, 9)], 3))
    if n == 'aspectratio.fill': return cut(box(3, 9, 53, 47, 6), line([(3, 34), (33, 34), (33, 9)], 3))
    if n in ('flip.horizontal', 'flip.horizontal.fill'):
        l = [(22, 46), (22, 10), (4, 10)]; f = n.endswith('fill'); a = add(clean(poly(l)), line(l, 3, True)) if f else line(l, 3, True); return add(a, mirror(line(l, 3, True)), line([(28, 52), (28, 4)], 2.6))
def poly(ps):
    p = Path(); n = p.getPen(); n.moveTo(ps[0]); [n.lineTo(a) for a in ps[1:]]; n.closePath(); return p
def oval(a, b, w=2.8):
    f = lambda a, b: turned(disc(0, 0, 1), (a, 0, 0, b, 28, 28)); return cut(f(a, b), f(a - w, b - w))
def rot_at(p, d, x, y): return move(rot(move(p, 28 - x, 28 - y), d), x - 28, y - 28)

made = {}
def get(n):
    if n in made: return made[n]
    made[n] = None; r = own(n)
    if r is None:
        f = file_of(n); r = svg(f) if f else combine(n)
    made[n] = r; return r
def combine(n):
    n = n.lstrip('/'); w = n.split('.')
    for shape in ('circle', 'square', 'diamond'):
        for tail in ('.' + shape, '.' + shape + '.fill'):
            if not n.endswith(tail) or n == tail[1:]: continue
            what = n[:-len(tail)]; full = tail.endswith('fill'); room = 27 if shape != 'diamond' else 21
            alt = what.endswith('.alt'); key = what[:-4] if alt else what
            if re.fullmatch(r'\d\d?|[a-z]', key): s = text(key.upper(), 24 if len(key) == 1 else 21, 32)
            elif key in SIGNS and ord(SIGNS[key]) in lettermap: s = text(SIGNS[key], 25, 30)
            else:
                s = get(key + '.fill') if key in ('forward', 'backward', 'playpause', 'message', 'video', 'speaker') and full or key == 'star' else get(key)
                if s is None: return None
                s = fit(s, room + 3, room)
            return cut(get(shape + '.fill'), s) if full else add(get(shape), s)
    if '.badge.' in n:
        a, b = n.split('.badge.'); full = b.endswith('.fill'); b = b[:-5] if full else b; base = get(a + ('.fill' if full else '')); s = get(b)
        if base is None or s is None: return None
        if a.startswith('folder'): return badge(base, get(b + '.fill') if b == 'gearshape' else s, 12, 49, 44, solid=b != 'gearshape')
        return badge(base, s, 13 if b in ('magnifyingglass', 'mic') else 10.5, solid=b not in ('gearshape', 'mic', 'magnifyingglass'))
    if '.icloud' in n:
        a, b = n.split('.icloud'); s = get(a); c = get('icloud' + b); s = s and fit(s, 17, 17, 28, 26)
        return s and (cut if b else add)(c, s)
    return None

if __name__ == '__main__':
    glyphs, names, seen, misfit, lost = {'.notdef': Path()}, {}, {}, [], []
    for n, e in sorted(T['codes'].items(), key=lambda x: (x[1]['code'], x[0].startswith('/'), x[0])):
        if e['code'] in seen or not e['box']: continue
        try: p = get(n)
        except Exception as x: print('!!', n, repr(x)); p = None
        if p is None or not bounds(p): lost.append(n); continue
        b, t = bounds(p), e['box']; sx, sy = (t[2] - t[0]) / (b[2] - b[0]), (t[3] - t[1]) / (b[3] - b[1])
        if max(sx, sy) / min(sx, sy) > 1.16: misfit.append((n, round(sx / sy, 2))); sx = sy = min(sx, sy)
        cx, cy = (t[0] + t[2]) / 2, (t[1] + t[3]) / 2
        g = 'u%X' % e['code']; seen[e['code']] = g; names[g] = n
        glyphs[g] = clean(turned(p, (sx, 0, 0, sy, cx - sx * (b[0] + b[2]) / 2, cy - sy * (b[1] + b[3]) / 2)))
    order = list(glyphs); fb = FontBuilder(1000, isTTF=False); fb.setupGlyphOrder(order); fb.setupCharacterMap({c: g for c, g in seen.items()})
    cs, metrics = {}, {}
    for g, p in glyphs.items():
        b = bounds(p) if g != '.notdef' else (0, 0, 500, 0); w = round(b[2] + max(0, b[0])); pen = T2CharStringPen(w, None); p.draw(pen)
        cs[g] = pen.getCharString(); metrics[g] = (w, round(b[0]))
    info = dict(FullName='LBSymbols Regular', FamilyName='LBSymbols', Weight='Regular', Notice='Framework7 Icons (MIT, Copyright 2016 Vladimir Kharlampidi), letters from Inter (OFL 1.1), own drawings')
    fb.setupCFF('LBSymbols-Regular', info, cs, {}); fb.setupHorizontalMetrics(metrics); fb.setupHorizontalHeader(ascent=950, descent=-250)
    fb.setupNameTable(dict(familyName='LBSymbols', styleName='Regular', uniqueFontIdentifier='LBSymbols-Regular 1.0', fullName='LBSymbols Regular', psName='LBSymbols-Regular', version='Version 1.0',
        copyright=info['Notice'], licenseDescription='MIT and SIL Open Font License 1.1, see licenses/')); fb.setupOS2(sTypoAscender=950, sTypoDescender=-250, usWinAscent=950, usWinDescent=250); fb.setupPost(); fb.save(out)
    print(len(seen), 'glyphs,', os.path.getsize(out), 'bytes; not drawn', len(lost), lost)
    print('other proportions', len(misfit), misfit)
    json.dump(names, open(out + '.names.json', 'w'))
