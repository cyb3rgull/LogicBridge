#!/usr/bin/env python3
"""LogicBridge: error-driven pruning of Swift overlay sources.
Reads swiftc output, and for every error inside a member declaration (indented, inside an extension/type)
removes that whole declaration (with its attributes and doc comment) from the generated copy.
Errors at top level (indent 0) are reported, not pruned. Every removal is appended to the log file.
Usage: prune_overlay.py <swiftc-output> <gen-dir> <logfile>"""
import re, sys, os, collections
out, gen, log = sys.argv[1:4]
errs = collections.defaultdict(set)
for l in open(out, errors='replace'):
    m = re.search(r'[\\/]([^\\/]+\.swift):(\d+):\d+: error:', l)
    if m: errs[m.group(1)].add(int(m.group(2)))
DECL = re.compile(r'^(\s+)((@\w+(\([^)]*\))?\s+)*)(public |open |internal |private |fileprivate )?(static |class |final |override |mutating |nonmutating |convenience |required |@objc |@inlinable |@discardableResult )*(func|var|let|init|subscript|typealias|case|struct|enum|class|extension|deinit)\b')
def strip(l):
    l = re.sub(r'"(\\.|[^"\\])*"', '""', l)
    return l.split('//')[0]
report = []
with open(log, 'a') as LG:
    for f, lines_ in errs.items():
        p = os.path.join(gen, f)
        if not os.path.exists(p): report.append('missing %s' % f); continue
        L = open(p).read().split('\n')
        kill = set()
        dep = []; d = 0
        for x in L:
            dep.append(d); t = strip(x); d += t.count('{') - t.count('}')
        for ln in sorted(lines_):
            i = ln - 1
            j = i
            while j >= 0 and not (dep[j] == 1 and DECL.match(L[j])): j -= 1
            if j < 0 or dep[i] < 1:
                report.append('top-level %s:%d' % (f, ln)); continue
            s = j
            while s > 0 and dep[s-1] == 1 and (L[s-1].strip().startswith('@') or L[s-1].strip().startswith('///')):
                s -= 1
            e = j; seen = False
            while e < len(L) - 1:
                t = strip(L[e])
                if '{' in t: seen = True
                if seen and dep[e+1] <= 1: break
                if not seen and dep[e+1] == 1 and (DECL.match(L[e+1]) or L[e+1].strip().startswith(('@', '//', '#')) or not L[e+1].strip()):
                    break
                e += 1
            if e < i: report.append('unbracketed %s:%d' % (f, ln)); continue
            for k in range(s, e + 1): kill.add(k)
            LG.write('%s:%d-%d %s\n' % (f, s + 1, e + 1, L[j].strip()[:120]))
        if kill:
            L = [x for k, x in enumerate(L) if k not in kill]
            open(p, 'w').write('\n'.join(L))
print('pruned files:', len([f for f in errs]), 'notes:', len(report))
for r in report[:40]: print(r)
