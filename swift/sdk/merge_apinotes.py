#!/usr/bin/env python3
"""LogicBridge: merge Apple's open-source Foundation.apinotes (apple/swift tag swift-4.0-RELEASE, Apache-2.0)
with the LogicBridge additions (SwiftBridge etc.). LogicBridge scalar values win (deliberate overrides); lists of members are united.
Usage: merge_apinotes.py apple.apinotes lb.apinotes out.apinotes"""
import sys, yaml
a = yaml.safe_load(open(sys.argv[1])); b = yaml.safe_load(open(sys.argv[2]))
def key(e): return (e.get('Name') or e.get('Selector'), e.get('MethodKind'))
def merge_list(x, y):
    idx = {key(e): e for e in x}
    for e in y:
        k = key(e)
        if k in idx: merge_entry(idx[k], e)
        else: x.append(e); idx[k] = e
    return x
def merge_entry(x, y):
    for k, v in y.items():
        if k not in x or not isinstance(v, list): x[k] = v
        elif isinstance(v, list) and isinstance(x[k], list): merge_list(x[k], v)
for k, v in b.items():
    if k in ('Name', 'SwiftVersions'): continue
    if k not in a: a[k] = v
    elif isinstance(v, list): merge_list(a[k], v)
yaml.safe_dump(a, open(sys.argv[3], 'w'), sort_keys=False, width=1000)
print('merged', {k: len(v) for k, v in a.items() if isinstance(v, list)})
