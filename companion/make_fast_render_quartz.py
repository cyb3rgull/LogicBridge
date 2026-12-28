"""Writes fast_render_quartz.inc: the parts of QuartzCore's CARenderer.m (Darling, GPL-3.0) that fast_render.m uses unchanged.
Usage: python make_fast_render_quartz.py <CARenderer.m of the LogicBridge QuartzCore build of 18.12.2026>"""
import sys
L = open(sys.argv[1], encoding='utf-8').read().split('\n')
cut = lambda a, b: '\n'.join(L[a - 1:b])
# comparing depths, interpolation of animated values, gravity, damage rectangles, sublayers by depth
parts = [cut(48, 58), cut(199, 554), cut(1052, 1098), cut(1951, 2004), cut(1590, 1636)]
open('fast_render_quartz.inc', 'w', encoding='utf-8').write(
    '// Generated from QuartzCore/CARenderer.m by make_fast_render_quartz.py: unchanged parts used by fast_render.m.\n\n' + '\n\n'.join(parts) + '\n')
