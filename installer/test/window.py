"""Builds nothing, starts window.exe (window.cpp) on a desktop nobody sees: window.py <window.exe> <packages> <folder for pictures>"""
import ctypes, glob, os, shutil, sys, tempfile
from ctypes import wintypes as w
here = os.path.dirname(os.path.abspath(__file__)); src = open(here + r'\start.py', encoding='utf-8').read(); exe, pk, out = [os.path.abspath(a) for a in sys.argv[1:4]]; import subprocess, time
os.makedirs(out, exist_ok=True); top = tempfile.mkdtemp(prefix='lbwindow-'); box = top + r'\Windows'; os.makedirs(box); k = ctypes.WinDLL('kernel32', use_last_error=True); u = ctypes.WinDLL('user32', use_last_error=True)
exec(src[src.index('env = {'):src.index('def check')] + src[src.index('def start('):src.index('r = subprocess.run([exe')])
code = end(start(f'"{exe}" "{pk}" "{out}"', top), 150); print(open(out + r'\window.txt', encoding='utf-8').read(), 'exit', code)
from PIL import Image
for f in glob.glob(out + r'\*.bmp'): Image.open(f).convert('RGB').save(f[:-4] + '.png')
shutil.rmtree(top, ignore_errors=True)
