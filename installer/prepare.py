"""What the setup makes from the user's own Logic Pro, once, on the user's computer: prepare.py <Logic Pro.app> <Runtime folder>

  metal/<sha1>/      the app's shaders, translated for Direct3D (tools/air2hlsl.py); without them the playhead and the meters stay invisible
  icons/             the icons of the app and of its projects as Windows icons
None of it is part of the setup itself. Prints "done total" for each step; the exit code tells what did not work: 1 shaders, 2 the projects' icon (they get the app's), 4 the app's icon."""
import hashlib, os, plistlib, shutil, struct, subprocess, sys, traceback
from pathlib import Path
app, root = Path(sys.argv[1]), Path(sys.argv[2]); here = Path(__file__).resolve().parent; resources = app / 'Contents/Resources'
long = lambda p: Path('\\\\?\\' + os.path.abspath(p)) if os.name == 'nt' and not str(p).startswith('\\\\') else p


def libraries():  # each one once: the same file answers under several names
    seen = {}
    for folder, dirs, files in os.walk(long(app)):
        dirs[:] = [d for d in dirs if not os.path.isjunction(os.path.join(folder, d))]
        for f in files:
            if f.endswith('.metallib'): p = os.path.join(folder, f); seen.setdefault(hashlib.sha1(open(p, 'rb').read()).hexdigest(), p)
    return sorted(seen.items())


def icons(source, target, name):
    d = open(long(source), 'rb').read(); i, pngs = 8, {}
    if d[:4] != b'icns': raise ValueError('no icns: ' + str(source))
    while i + 8 <= len(d):
        n = struct.unpack('>I', d[i + 4:i + 8])[0]
        if n < 8: break
        b = d[i + 8:i + n]; i += n
        if b[:4] == b'\x89PNG': w, h = struct.unpack('>II', b[16:24]); (w <= 256 and w == h) and pngs.setdefault(w, b)
    if not pngs: raise ValueError('no pictures in ' + str(source))
    at, head, body = 6 + 16 * len(pngs), b'', b''
    for w, b in sorted(pngs.items(), reverse=True): head += struct.pack('<BBBBHHII', w & 255, w & 255, 0, 0, 1, 32, len(b), at + len(body)); body += b
    target.mkdir(exist_ok=True); (target / name).write_bytes(struct.pack('<HHH', 0, 1, len(pngs)) + head + body)


def project_icon(info):
    for kind in info.get('CFBundleDocumentTypes', []):
        if 'logicx' in kind.get('CFBundleTypeExtensions', []) and kind.get('CFBundleTypeIconFile'): return kind['CFBundleTypeIconFile']
    for key in ('UTExportedTypeDeclarations', 'UTImportedTypeDeclarations'):
        for kind in info.get(key, []):
            if 'logicx' in str(kind.get('UTTypeTagSpecification', {}).get('public.filename-extension', '')) and kind.get('UTTypeIconFile'): return kind['UTTypeIconFile']
    raise ValueError('no icon for projects is named')


def main():
    failed, libs = 0, libraries(); total = len(libs) + 1; done = 0; found = 0
    def step():
        nonlocal done; done += 1; print(done, total, flush=True)
    for name, lib in libs:
        r = subprocess.run([sys.executable, '-I', '-B', str(here / 'air2hlsl.py'), lib, str(root / 'metal')], capture_output=True, text=True, creationflags=0x08000000 if os.name == 'nt' else 0)
        made = root / 'metal' / name
        if r.returncode or not made.is_dir(): print('shaders', lib, r.stdout[-300:], r.stderr[-600:], file=sys.stderr)
        elif not any(made.glob('*.hlsl')): print('shaders', lib, 'nothing translated', r.stdout[-300:], file=sys.stderr)
        else: found += 1
        step()
    if libs and not found or not libs: failed |= 1
    info = {}
    def picture(n):  # (the one of the projects lies in the folders of the languages)
        n = n if n.endswith('.icns') else n + '.icns'; places = [resources, resources / 'en.lproj', *sorted(resources.glob('*.lproj'))]
        return next((q / n for q in places if long(q / n).is_file()), resources / n)
    try: info = plistlib.loads((app / 'Contents/Info.plist').read_bytes()); icons(picture(info.get('CFBundleIconFile') or 'AppIcon'), root / 'icons', 'app.ico')
    except Exception: traceback.print_exc(); failed |= 4
    try: icons(picture(project_icon(info)), root / 'icons', 'project.ico')
    except Exception:
        traceback.print_exc(); failed |= 2
        if not failed & 4: shutil.copyfile(root / 'icons/app.ico', root / 'icons/project.ico')
    step(); return failed


if __name__ == '__main__': sys.exit(main())
