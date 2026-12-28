"""Makes the test packages for the installer: a small app that has the shape of Logic Pro and nothing of Apple's in it (random content), as folder, as a
folder that travelled on an exFAT stick, as disk images (own HFS+ and UDIF writer), and the broken or wrong ones that the installer has to refuse.
packages.py <folder> [files] [MB]"""
import base64, hashlib, json, os, plistlib, random, struct, sys, unicodedata, zlib
out = sys.argv[1]; count = int(sys.argv[2]) if len(sys.argv) > 2 else 1500; mb = int(sys.argv[3]) if len(sys.argv) > 3 else 80
rnd = random.Random(13); sha = lambda b: hashlib.sha256(b).digest()

def bundle(files, base, links):  # adds _CodeSignature/CodeResources for everything below base
	seal = {}
	for n, b in files.items():
		if n.startswith(base) and n != base + 'Info.plist' and not n.startswith(base + '_CodeSignature/') and not n.startswith(base + 'MacOS/'): seal[n[len(base):]] = {'hash2': sha(b)}
	for n, t in links.items():
		if n.startswith(base): seal[n[len(base):]] = {'symlink': t}
	files[base + '_CodeSignature/CodeResources'] = plistlib.dumps({'files': {}, 'files2': seal, 'rules2': {'^.*': True}})

def macho(kind=0x01000007): return struct.pack('<IIIIIIII', 0xFEEDFACF, kind, 3, 2, 0, 0, 0, 0) + rnd.randbytes(60000)
shader = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'shader.metallib') # (made by shader.py from a line of our own)
program = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../../../../work/setup/app/program.macho') # (built from program.m)
kit = os.path.join(os.path.dirname(program), 'kit.dylib') # (a framework of its own, loaded with it)
def app(ident='com.apple.logic10', version='13.0.1', quick=True):
	files, links = {}, {}; c = 'Contents/'
	info = {'CFBundleIdentifier': ident, 'CFBundleShortVersionString': version, 'CFBundleVersion': '6111', 'CFBundleExecutable': 'Logic Pro', 'CFBundleName': 'Logic Pro', 'NSMicrophoneUsageDescription': 'Tr\u00e4umer \u2013 \u97f3\u697d'} # (a text beyond ASCII, as in the real one)
	files[c + 'MacOS/Logic Pro'] = open(program, 'rb').read() if os.path.isfile(program) else macho(); f = c + 'Frameworks/Test.framework/'; v = f + 'Versions/A/'
	files[v + 'Test'] = open(kit, 'rb').read() if os.path.isfile(kit) else macho(); files[v + 'Resources/Info.plist'] = plistlib.dumps({'CFBundleIdentifier': 'test.kit'}); files[v + 'Resources/de.lproj/Main.strings'] = b'"a" = "\xc3\xa4";\n' * 50
	links.update({f + 'Versions/Current': 'A', f + 'Test': 'Versions/Current/Test', f + 'Resources': 'Versions/Current/Resources'})
	odd = ['Patches/Bass & Drums <1>/Tr\u00e4umer: Pad?.patch', 'Patches/Folder with space at the end /inside.txt', 'Patches/Quote " and * star | pipe.txt', 'Patches/\u97f3\u697d/\u30ac\u30a4\u30c9.txt', 'Patches/back\\slash.txt', 'Patches/dot at the end./x.bin', 'Patches/con.txt', 'Patches/' + 'long name ' * 20 + 'end.txt', 'empty.bin']
	for n in odd: files[c + 'Resources/' + n] = b'' if n == 'empty.bin' else rnd.randbytes(rnd.randint(1, 9000))
	left = mb << 20
	for i in range(count): k = min(left, int(rnd.lognormvariate(8.5, 2.2))) if i < count - 3 else left // (count - i); left -= k; files[f'{c}Resources/Library/{i % 40:02d}/Item {i}.bin'] = rnd.randbytes(max(1, k))
	links[c + 'Resources/Library/again'] = '05'; links[c + 'Resources/again.bin'] = 'Library/05/Item 5.bin'
	files[c + 'Resources/Library.bundle/Projects/Templates/Quickstart.logicx/Alternatives/000/ProjectData'] = b'an empty song'
	if quick:
		q = c + 'Resources/Library.bundle/Projects/Templates/Quickstart.logicx/Alternatives/000/'; U = plistlib.UID; buttons = [30, 53, 7]
		files[q + 'DisplayState.plist'] = plistlib.dumps({'screensetDictArray': [{'layoutDictArray': [{'docwWindowState': {'transportLayoutDict': {'CLgTransportBtnsModus': buttons}}}]}]})
		files[q + 'DisplayStateArchive'] = plistlib.dumps({'$version': 100000, '$archiver': 'NSKeyedArchiver', '$top': {'root': U(1)}, '$objects': ['$null', {'NS.keys': [U(2)], 'NS.objects': [U(3)]}, 'CLgTransportBtnsModus', {'NS.objects': [U(4), U(5), U(6)]}, *buttons]}, fmt=plistlib.FMT_BINARY)
		png = lambda w: b'\x89PNG\r\n\x1a\n' + b''.join(struct.pack('>I', len(d)) + k + d + struct.pack('>I', zlib.crc32(k + d)) for k, d in ((b'IHDR', struct.pack('>IIBBBBB', w, w, 8, 2, 0, 0, 0)), (b'IDAT', zlib.compress((b'\0' + b'\x1b\x72\x7b' * w) * w)), (b'IEND', b'')))
		for n in ('AppIcon', 'Song'): b = b''.join(t + struct.pack('>I', len(png(w)) + 8) + png(w) for t, w in ((b'ic07', 128), (b'ic08', 256), (b'ic11', 32))); files[c + 'Resources/' + ('de.lproj/' if n == 'Song' else '') + n + '.icns'] = b'icns' + struct.pack('>I', len(b) + 8) + b
		info.update({'CFBundleIconFile': 'AppIcon', 'CFBundleDocumentTypes': [{'CFBundleTypeExtensions': ['logicx'], 'CFBundleTypeIconFile': 'Song.icns'}]})
		if os.path.isfile(shader): files[v + 'Resources/default.metallib'] = open(shader, 'rb').read()
	files[v + '_CodeSignature/CodeResources'] = b''; bundle(files, v, {}); files[c + 'Info.plist'] = plistlib.dumps(info, fmt=plistlib.FMT_BINARY); bundle(files, c, links); return files, links

# ---- as folders
bad = {ord(x): 0xF000 + ord(x) for x in ':*?"<>|\\'}
stick = {ord(x): 0xF020 + i for i, x in enumerate('"*:<>?\\|')}
def folder(name, files, links, how=bad, xsym=False):
	made = set()
	def put(n, b):
		p = os.path.join(out, name, 'Logic Pro.app', *[x.translate(how) for x in n.split('/')]); d = os.path.dirname(p)
		if d not in made: os.makedirs(d, exist_ok=True); made.add(d)
		open(p, 'wb').write(b)
	for n, b in files.items(): put(n, b)
	if xsym:
		for n, t in links.items(): t = t.encode(); put(n, (b'XSym\n%04d\n%s\n%s\n' % (len(t), hashlib.md5(t).hexdigest().encode(), t)).ljust(1067))

# ---- HFS+ (only what a reader needs) and the compressed image around it
B = 4096
def hfs(path, tree, links, label='Logic Pro'):
	data = open(path, 'w+b'); nextid = [16]; blocks = [0]; recs = []; now = 3850000000; dirs = {'': 2}; valence = {2: 0}; nf = nd = 0
	def ext(b):
		n = -(-len(b) // B); s = blocks[0]; blocks[0] += n; data.seek(s * B); data.write(b.ljust(n * B, b'\0')); return struct.pack('>QII', len(b), 0, n) + (struct.pack('>II', s, n) if n else b'').ljust(64, b'\0')
	blocks[0] = 1; none = bytes(80); u = lambda s: unicodedata.normalize('NFD', s).replace(':', '/').encode('utf-16-be')
	def rec(parent, name, body): k = struct.pack('>I', parent) + struct.pack('>H', len(name) // 2) + name; recs.append(((parent, name.decode('utf-16-be').lower()), struct.pack('>H', len(k)) + k + body))
	head = lambda kind, a, i, mode: struct.pack('>HHII', kind, 2, a, i) + struct.pack('>IIIII', *[now] * 5) + struct.pack('>IIBBHI', 501, 20, 0, 0, mode, 1) + bytes(40)
	def folderof(p):
		if p in dirs: return dirs[p]
		up = folderof(p.rpartition('/')[0]); i = nextid[0]; nextid[0] += 1; dirs[p] = i; valence[i] = 0; valence[up] += 1; rows.append((up, p.rpartition('/')[2], i)); return i
	rows = []
	for n, b in list(tree.items()) + [(n, t.encode()) for n, t in links.items()]:
		link = n in links; up = folderof(n.rpartition('/')[0]); valence[up] += 1; i = nextid[0]; nextid[0] += 1; name = u(n.rpartition('/')[2]); nf += 1
		rec(up, name, head(2, 0, i, 0o120755 if link else 0o100644) + ext(b) + none); rec(i, b'', struct.pack('>HHIH', 4, 0, up, len(name) // 2) + name)
	for up, name, i in rows: nd += 1; name = u(name); rec(up, name, head(1, valence[i], i, 0o40755)); rec(i, b'', struct.pack('>HHIH', 3, 0, up, len(name) // 2) + name)
	name = u(label); rec(1, name, head(1, valence[2], 2, 0o40755)); rec(2, b'', struct.pack('>HHIH', 3, 0, 1, len(name) // 2) + name); recs.sort(key=lambda r: r[0]); N = 8192
	def node(f, b, kind, h, rs): body = struct.pack('>IIbBHH', f, b, kind, h, len(rs), 0); offs = []; 
	def node(f, b, kind, h, rs):
		body = struct.pack('>IIbBHH', f, b, kind, h, len(rs), 0); offs = []
		for r in rs: offs.append(len(body)); body += r + b'\0' * (len(r) & 1)
		offs.append(len(body)); tail = b''.join(struct.pack('>H', o) for o in reversed(offs)); return body.ljust(N - len(tail), b'\0') + tail
	def tree_of(rs, key, kind):
		level, groups, h = [r for _, r in rs], [], 1; nodes = [None]; first = last = root = 0
		while level:
			packs, cur, size = [], [], 14 + 2
			for r in level:
				if size + len(r) + 3 > N: packs.append(cur); cur, size = [], 16
				cur.append(r); size += len(r) + (len(r) & 1) + 2
			packs.append(cur); base = len(nodes); nxt = []
			for j, pk in enumerate(packs): nodes.append(node(base + j + 1 if j + 1 < len(packs) else 0, base + j - 1 if j else 0, -1 if h == 1 else 0, h, pk)); kl = struct.unpack('>H', pk[0][:2])[0]; nxt.append(pk[0][:2 + kl] + struct.pack('>I', base + j))
			if h == 1: first, last = base, len(nodes) - 1
			root = base
			if len(packs) == 1: break
			level = nxt; h += 1
		total = len(nodes); hd = struct.pack('>HIIIIHHIIHIBBI', h if rs else 0, root, len(rs), first, last, N, key, total, 0, 0, N, 0, 0xCF, 6 if kind else 2) + bytes(64)
		used = bytearray(N - 14 - 106 - 128 - 8)
		for i in range(min(total, len(used) * 8)): used[i >> 3] |= 0x80 >> (i & 7)
		nodes[0] = node(0, 0, 1, 0, [hd, bytes(128), bytes(used)]); return b''.join(nodes)
	cat = ext(tree_of(recs, 516, True)); ex = ext(tree_of([], 10, False)); mapn = blocks[0] // (8 * B) + 1; total = blocks[0] + mapn + 1; bits = bytearray(mapn * B)
	for i in range(total): bits[i >> 3] |= 0x80 >> (i & 7)
	al = ext(bytes(bits)); vh = struct.pack('>HHI4sIIIIIIIIIIIIIIIQ', 0x482B, 4, 0x100, b'10.0', 0, now, now, 0, now, nf, nd, B, total, 0, 0, B, B, nextid[0], 1, 1) + bytes(32) + al + ex + cat + none + none
	assert len(vh) == 512; data.seek(1024); data.write(vh); data.seek(total * B - 1024); data.write(vh); data.truncate(total * B); data.close()
def dmg(raw, path):
	size = os.path.getsize(raw); chunks = b''; at = n = 0; step = 1 << 20
	with open(raw, 'rb') as i, open(path, 'wb') as o:
		while at < size:
			b = i.read(step); s = len(b) // 512
			if not any(b): chunks += struct.pack('>IIQQQQ', 2, 0, at // 512, s, o.tell(), 0)
			else: z = zlib.compress(b, 1); chunks += struct.pack('>IIQQQQ', 0x80000005, 0, at // 512, s, o.tell(), len(z)); o.write(z)
			at += len(b); n += 1
		end = o.tell(); chunks += struct.pack('>IIQQQQ', 0xFFFFFFFF, 0, size // 512, 0, end, 0); n += 1
		mish = struct.pack('>4sIQQQII24xII128xI', b'mish', 1, 0, size // 512, 0, 2056, 0, 0, 0, n) + chunks
		pl = plistlib.dumps({'resource-fork': {'blkx': [{'Attributes': '0x0050', 'CFName': 'disk image (Apple_HFS : 0)', 'Data': mish, 'ID': '0', 'Name': 'disk image (Apple_HFS : 0)'}], 'plst': []}}); o.write(pl)
		o.write(struct.pack('>4sIIIQQQQQII16xII128xQQ120xII128xIQ12x', b'koly', 4, 512, 1, 0, 0, end, 0, 0, 1, 1, 0, 0, end, len(pl), 0, 0, 1, size // 512))

os.makedirs(out, exist_ok=True); files, links = app(); pre = lambda t, a='Logic Pro.app/': {a + n: b for n, b in t.items()}
json.dump({'files': {unicodedata.normalize('NFC', n): hashlib.sha256(b).hexdigest() for n, b in files.items()}, 'links': links}, open(f'{out}/expected.json', 'w'))
folder('folder/Downloads/some folder', files, links); folder('stick', files, links, stick, True)
hfs(f'{out}/raw.img', pre(files), pre(links)); dmg(f'{out}/raw.img', f'{out}/good.dmg'); os.makedirs(f'{out}/with image', exist_ok=True); dmg(f'{out}/raw.img', f'{out}/with image/Logic Pro 13.dmg')
few = lambda t, keep: {n: b for i, (n, b) in enumerate(t.items()) if keep(n)}; gone = 'Contents/Resources/Library/07/Item 7.bin'
lost = few(files, lambda n: n != gone); folder('incomplete', lost, links); hfs(f'{out}/incomplete.img', pre(lost), pre(links))
wrong = dict(files); wrong[gone] = files[gone][:-1] + bytes([files[gone][-1] ^ 1]); folder('altered', wrong, links)
small = lambda **k: {n: b for n, b in app(**k)[0].items() if '/Library/' not in n and 'Patches' not in n}
folder('other app', small(ident='com.apple.garageband10'), {}); folder('old version', small(version='12.3.1'), {})
os.makedirs(f'{out}/no app/Pictures', exist_ok=True); open(f'{out}/no app/Pictures/a.jpg', 'wb').write(b'x' * 1000); open(f'{out}/broken.dmg', 'wb').write(rnd.randbytes(300000))
b = open(f'{out}/good.dmg', 'rb').read(); open(f'{out}/cut.dmg', 'wb').write(b[:len(b) // 2]); print(len(files), 'files', sum(map(len, files.values())) >> 20, 'MB')
