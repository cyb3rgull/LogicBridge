#!/usr/bin/env python3
"""LogicBridge: source edits to the Swift 5.3.3 Foundation overlay (copies in work/swift-overlay-gen/Foundation)
where darling-foundation's API differs from Apple's in ways a header note cannot express."""
import os, sys
G = sys.argv[1]
def patch(name, pairs):
    p = os.path.join(G, name); s = open(p).read()
    for a, b in pairs:
        if a not in s: print('patch miss', name, a[:60])
        s = s.replace(a, b)
    open(p, 'w').write(s)
patch('NSCoder.swift', [('self.failWithError(error)', 'self.failWithError(error as NSError)')])
patch('NSObject.swift', [('let kind = NSKeyValueChange(rawValue: rawKind)!', 'let kind = NSKeyValueChange(rawValue: rawKind)')])
patch('NSSet.swift', [('self.init(objects: valueBufferForInit, count: numElems)', 'self.init(objects: UnsafePointer(valueBufferForInit), count: numElems)')])
patch('Data.swift', [('return NSFoundationVersionNumber <= Double(NSFoundationVersionNumber10_11_Max)', 'return false // LogicBridge: target is macOS 13 API level')])
# darling-foundation has no -[NSDateComponents isValidDate(InCalendar:)]; drop the two wrappers instead of calling a missing selector.
import re
q = os.path.join(G, 'DateComponents.swift'); t = open(q).read()
t2 = re.sub(r'\n    ///[^\n]*\n(    ///[^\n]*\n)*    @available[^\n]*\n    public var isValidDate: Bool \{.*?\n    \}\n', '\n', t, count=1, flags=re.S)
t2 = re.sub(r'\n    ///[^\n]*\n(    ///[^\n]*\n)*    @available[^\n]*\n    public func isValidDate\(in calendar: Calendar\) -> Bool \{.*?\n    \}\n', '\n', t2, count=1, flags=re.S)
print('isValidDate removed' if 'isValidDate' not in t2 else 'isValidDate still present')
open(q, 'w').write(t2)
patch('DateComponents.swift', [('return NSDateComponentUndefined }', 'return Int(NSDateComponentUndefined) }')])
def drop_member(name, marker, why):
    """Remove every member declaration (depth 1) whose text contains marker, with its doc comment and attributes."""
    q = os.path.join(G, name); L = open(q).read().split('\n')
    dep = []; d = 0
    for x in L:
        dep.append(d); t = x.split('//')[0]; d += t.count('{') - t.count('}')
    kill = set(); i = 0
    while i < len(L):
        if dep[i] == 1 and L[i].strip() and not L[i].strip().startswith(('//', '@', '#')) and not L[i].lstrip().startswith('}'):
            e = i; seen = False
            while e < len(L) - 1:
                if '{' in L[e].split('//')[0]: seen = True
                if seen and dep[e + 1] <= 1: break
                if not seen and dep[e + 1] == 1 and (not L[e + 1].strip() or L[e + 1].strip().startswith(('@', '//', '#', 'public', 'private', 'internal', 'fileprivate', 'func', 'var', 'let', 'init', 'static'))): break
                e += 1
            if marker in '\n'.join(L[i:e + 1]):
                s0 = i
                while s0 > 0 and L[s0 - 1].strip().startswith(('@', '///')): s0 -= 1
                kill.update(range(s0, e + 1))
            i = e + 1
        else: i += 1
    print('drop %s %r: %d lines (%s)' % (name, marker, len(kill), why))
    open(q, 'w').write('\n'.join(x for k, x in enumerate(L) if k not in kill))
drop_member('NSStringAPI.swift', 'NSLinguisticTag', 'no NSLinguisticTagger in darling-foundation')
drop_member('URL.swift', 'ubiquitousSharedItemCurrentUser', 'macOS 10.13 iCloud sharing keys absent')
drop_member('URL.swift', 'resolvingAliasFileAt', 'no URLByResolvingAliasFileAtURL in darling-foundation')
drop_member('TimeZone.swift', 'NSTimeZone.abbreviationDictionary = newValue', 'no setAbbreviationDictionary: in darling-foundation')
print('overlay patched')
# Without DarwinPrivate the overlay's RecursiveLock (Publishers+Locking.swift) passes a zero-filled pthread_mutexattr_t that
# pthread_mutexattr_init never set up: settype and pthread_mutex_init reject it (EINVAL), the mutex stays the uninitialized
# bytes of allocate(), and pthread_mutex_destroy in the deinit of every NotificationCenter / KVO / Timer publisher
# subscription then works on garbage (heap corruption). Initialize and destroy the attributes as POSIX requires.
patch('Publishers+Locking.swift', [('''        var attr = pthread_mutexattr_t()
        pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE)
        pthread_mutex_init(lockPtr, &attr)''', '''        var attr = pthread_mutexattr_t()
        pthread_mutexattr_init(&attr)
        pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE)
        pthread_mutex_init(lockPtr, &attr)
        pthread_mutexattr_destroy(&attr)''')])
