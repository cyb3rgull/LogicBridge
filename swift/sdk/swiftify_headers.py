#!/usr/bin/env python3
"""LogicBridge: make Objective-C framework headers import into Swift the way Apple's SDK headers do.

darling-foundation (and darling-cocotron) headers declare most accessors as plain methods
(`- (NSUInteger)count;`, `- (void)setName:(NSString *)name;`), where Apple's SDK declares
properties. Swift imports a method as `count()` and a property as `count`; code written
for Apple's SDK (the Swift overlays, Logic's Swift) expects the latter. This tool rewrites
the declarations of the copied headers in place:

  * a no-argument, non-void instance method that names a value becomes a readonly property;
    with a matching one-argument `-set<Name>:` it becomes a readwrite property;
  * a no-argument class method returning a specific type (not `instancetype`/`id`) becomes
    a class property.

Methods that do things keep their form (verbs: copy, remove, invalidate, ...). The Objective-C
selectors, and so the ABI, are the same either way.

Usage: swiftify_headers.py <header>...   (rewrites the files)
"""
import re
import sys

VERBS = ('init', 'copy', 'mutableCopy', 'retain', 'release', 'autorelease', 'dealloc', 'alloc', 'new', 'remove',
         'add', 'close', 'open', 'run', 'start', 'stop', 'cancel', 'invalidate', 'resume', 'suspend', 'lock',
         'unlock', 'try', 'wait', 'synchronize', 'flush', 'finish', 'reset', 'clear', 'sort', 'perform', 'make',
         'load', 'unload', 'read', 'write', 'enumerate', 'schedule', 'fire', 'post', 'begin', 'end', 'undo', 'redo',
         'sync', 'decode', 'encode', 'generate', 'increment', 'decrement', 'poll', 'abort', 'notify', 'discard',
         'update', 'process', 'handle', 'accept', 'reject', 'register', 'unregister', 'become', 'resign', 'next',
         'object Enumerator', 'raise', 'detach', 'exit', 'terminate', 'disable', 'enable', 'activate', 'deactivate',
         'save', 'restore', 'push', 'pop', 'display', 'draw', 'print', 'show', 'hide', 'set', 'get', 'reload',
         'compute', 'evaluate', 'validate', 'archive', 'unarchive', 'scan', 'parse', 'resolve', 'connect',
         'disconnect', 'send', 'receive', 'removeAll', 'abortEditing', 'commit', 'rollback', 'refresh', 'retry',
         'pause', 'play', 'click', 'select', 'deselect', 'toggle', 'center', 'order', 'make', 'zoom', 'miniaturize',
         'deminiaturize', 'close', 'performClose', 'release', 'hash_', 'self')
KEEP_METHODS = {'objectEnumerator', 'reverseObjectEnumerator', 'keyEnumerator', 'nextObject', 'anyObject',
                'class', 'superclass', 'zone', 'self', 'retainCount', 'isProxy', 'copy', 'mutableCopy', 'init',
                'new', 'alloc', 'dealloc', 'allocWithZone', 'load', 'initialize', 'autorelease', 'release', 'retain',
                'invalidate', 'description' if False else '', 'cancel', 'start', 'main', 'run', 'stop', 'lock',
                'unlock', 'wait', 'signal', 'broadcast', 'tryLock', 'nonretainedObjectValue', 'pointerValue',
                'lastObject' if False else '', 'removeLastObject', 'removeAllObjects', 'removeAllItems',
                'drain', 'fileDescriptor', 'threadDictionary' if False else ''}
KEEP_METHODS.discard('')

METHOD = re.compile(r'^(\s*)([-+])\s*\(([^()]*(?:\([^()]*\)[^()]*)*)\)\s*([A-Za-z_][A-Za-z0-9_]*)\s*((?:[A-Z_][A-Za-z0-9_]*(?:\([^()]*\))?\s*)*);\s*(//.*)?$')
SETTER = re.compile(r'^\s*-\s*\(\s*void\s*\)\s*set([A-Z][A-Za-z0-9_]*)\s*:\s*\(([^()]*(?:\([^()]*\)[^()]*)*)\)\s*[A-Za-z_][A-Za-z0-9_]*\s*((?:[A-Z_][A-Za-z0-9_]*(?:\([^()]*\))?\s*)*);')


def is_verb(name):
    if name in KEEP_METHODS:
        return True
    for verb in VERBS:
        if name == verb or (name.startswith(verb) and len(name) > len(verb) and name[len(verb)].isupper()):
            return True
    return False


def norm(t):
    return re.sub(r'\s+', ' ', t.replace('_Nullable', '').replace('_Nonnull', '').replace('nullable', '')
                  .replace('__kindof', '').strip())


NON_OBJECT = {'NSZone', 'char', 'void', 'unichar', 'NSRange', 'NSPoint', 'NSSize', 'NSRect', 'FILE', 'Class'}


def is_object(t):
    if t == 'id' or t.startswith('id<') or t.startswith('id <'):
        return True
    m = re.match(r'^(?:const\s+)?([A-Z][A-Za-z0-9_]*)\s*(<.*>)?\s*\*$', t)
    return bool(m) and m.group(1) not in NON_OBJECT and not m.group(1).endswith('Ref') and not m.group(1).startswith('CF')


def attributes(type_text, readonly, cls):
    attrs = ['nonatomic']
    if cls:
        attrs.insert(0, 'class')
    if readonly:
        attrs.append('readonly')
    raw = type_text.strip()
    for q in ('nullable', 'nonnull', 'null_unspecified'):
        if re.match(r'^%s\b' % q, raw):
            attrs.append(q)
    t = norm(type_text)
    if is_object(t):
        if re.match(r'^(NSString|NSArray|NSDictionary|NSSet|NSData|NSAttributedString|NSURL|NSIndexSet|NSOrderedSet|NSNumber|NSDate|NSCharacterSet|NSPredicate)\b', t):
            attrs.append('copy')
        elif not readonly:
            attrs.append('strong')
    elif not readonly:
        attrs.append('assign')
    return ', '.join(attrs)


def clean_type(type_text):
    return re.sub(r'^(nullable|nonnull|null_unspecified)\s+', '', type_text.strip())


mutable_block = False


def transform(text):
    global mutable_block
    lines = text.split('\n')
    in_interface = False
    # Collect setters per block.
    out = []
    block = []
    def flush_block(block_lines):
        setters = {}
        for l in block_lines:
            m = SETTER.match(l)
            if m:
                setters[m.group(1)] = (norm(m.group(2)), l)
        used_setters = set()
        result = []
        declared = set()
        for l in block_lines:
            pm = re.match(r'^\s*@property\s*(\([^)]*\))?.*?([A-Za-z_][A-Za-z0-9_]*)\s*(?:[A-Z_][A-Za-z0-9_]*(?:\([^()]*\))?\s*)*;', l)
            if pm:
                declared.add(pm.group(2))
        for l in block_lines:
            m = METHOD.match(l)
            if not m:
                result.append(l)
                continue
            indent, kind, rtype, name, trailing, comment = m.groups()
            rt = norm(rtype)
            if (rt == 'void' or rt == 'IBAction' or is_verb(name) or name.startswith('_') or 'instancetype' in rt
                    or '^' in rt or '(' in rt or name in declared):
                result.append(l)
                continue
            if kind == '+':
                if rt in ('instancetype', 'id') or name in ('class', 'superclass', 'new', 'alloc'):
                    result.append(l)
                    continue
                result.append('%s@property (%s) %s %s%s;%s' % (indent, attributes(rtype, True, True), clean_type(rtype),
                              name, (' ' + trailing.strip()) if trailing.strip() else '', (' ' + comment) if comment else ''))
                continue
            cap = name[0].upper() + name[1:]
            setter = setters.get(cap)
            readonly = not (setter and setter[0] == rt)
            if not readonly:
                used_setters.add(setter[1])
            result.append('%s@property (%s) %s %s%s;%s' % (indent, attributes(rtype, readonly, False), clean_type(rtype),
                          name, (' ' + trailing.strip()) if trailing.strip() else '', (' ' + comment) if comment else ''))
        result = [l for l in result if l not in used_setters]
        # In a mutable subclass (NSMutableX), a setter without a getter makes the superclass' readonly
        # property readwrite, as Apple's headers redeclare it.
        if mutable_block:
            final = []
            for l in result:
                m = SETTER.match(l)
                if m and not m.group(3).strip():
                    raw = m.group(1); name = raw if raw[:2].isupper() else raw[0].lower() + raw[1:]
                    if name not in declared and not is_verb(name):
                        t = m.group(2)
                        final.append('@property (%s) %s %s;' % (attributes(t, False, False), clean_type(t), name))
                        continue
                final.append(l)
            result = final
        return result

    for line in lines:
        stripped = line.strip()
        if stripped.startswith('@interface') or stripped.startswith('@protocol') and not stripped.endswith(';'):
            if in_interface:
                out.extend(flush_block(block)); block = []
            in_interface = True
            mutable_block = bool(re.match(r'@interface\s+NSMutable', stripped))
            out.append(line)
            continue
        if stripped.startswith('@end') and in_interface:
            out.extend(flush_block(block)); block = []
            in_interface = False
            out.append(line)
            continue
        if in_interface:
            block.append(line)
        else:
            out.append(line)
    if block:
        out.extend(flush_block(block))
    return '\n'.join(out)


def assume_nonnull(text):
    """Apple's headers are audited for nullability (NS_ASSUME_NONNULL); declarations
    that can be nil say so. Mark the copied headers the same way so Swift imports plain
    pointers as non-optional; the declarations already marked nullable stay optional."""
    if re.search(r'assume_nonnull|NS_ASSUME_NONNULL|NS_HEADER_AUDIT|API_ASSUME', text) or '@interface' not in text:
        return text
    lines = text.split('\n')
    includes = [i for i, l in enumerate(lines) if re.match(r'\s*#\s*(import|include)\b', l)]
    begin = (includes[-1] + 1) if includes else 0
    # Skip conditional blocks that close right after the last include.
    stripped = [l.strip() for l in lines]
    guard = any(re.match(r'#\s*ifndef\s+\w+', x) for x in stripped[:15])
    end = len(lines)
    if guard:
        last_endif = max((i for i, x in enumerate(stripped) if x.startswith('#endif')), default=None)
        if last_endif is not None and last_endif > begin and all(not x or x.startswith('//') or x.startswith('/*') or x.startswith('*') for x in stripped[last_endif + 1:]):
            end = last_endif
    # Never open the region inside an #if that is still open at `begin`.
    depth = 0
    for x in stripped[:begin]:
        if re.match(r'#\s*if', x): depth += 1
        elif x.startswith('#endif'): depth -= 1
    if depth > (1 if guard else 0):
        return text
    lines.insert(end, '#pragma clang assume_nonnull end')
    lines.insert(begin, '#pragma clang assume_nonnull begin')
    return '\n'.join(lines)


def main():
    changed = 0
    for path in [a for a in sys.argv[1:] if not a.startswith('--')]:
        text = open(path, encoding='utf-8', errors='surrogateescape').read()
        new = assume_nonnull(transform(text)) if '--nonnull' in sys.argv else transform(text)
        if new != text:
            open(path, 'w', encoding='utf-8', errors='surrogateescape').write(new)
            changed += 1
    print('swiftified', changed, 'of', len(sys.argv) - 1)


if __name__ == '__main__':
    main()
