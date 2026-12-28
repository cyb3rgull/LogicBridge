#!/usr/bin/env python3
# LogicBridge: AttributedString for the guest Foundation (Logic Pro 13 imports ~105 AttributedString/AttributeScopes
# symbols). Copies Apple's open-source implementation - swift-foundation (Sources/FoundationEssentials/AttributedString)
# and the BigString/Rope it is built on (swift-collections Sources/RopeModule + InternalCollectionsUtilities) - into
# work/swift-overlay-gen/FoundationAS, where they are compiled into the Foundation overlay module (module name
# Foundation, as in Apple's Foundation.framework, so the mangled names match). Compile with
#   -D FOUNDATION_FRAMEWORK -D COLLECTIONS_SINGLE_MODULE
# Only mechanical edits: module imports removed (one module now), availability macros spelled out.
# Usage: port_attributedstring.py <swift-foundation checkout> <swift-collections checkout> <out dir>
import sys, os, re, shutil, glob
sf, sc, out = sys.argv[1:4]
# The project folder forbids deleting: an earlier port is moved aside (into <project>/work/_to_delete).
if os.path.isdir(out):
    trash = os.path.join(os.path.dirname(os.path.dirname(out)), '_to_delete')
    os.makedirs(trash, exist_ok=True)
    i = 0
    while os.path.exists(os.path.join(trash, os.path.basename(out) + '.%d' % i)): i += 1
    shutil.move(out, os.path.join(trash, os.path.basename(out) + '.%d' % i))
os.makedirs(out)
AVAIL = {'FoundationPreview 6.0.2': 'macOS 15, iOS 18, tvOS 18, watchOS 11',
         'FoundationPreview 6.1': 'macOS 15, iOS 18, tvOS 18, watchOS 11',
         'FoundationPreview 6.2': 'macOS 15, iOS 18, tvOS 18, watchOS 11',
         'FoundationAttributedString 5.5': 'macOS 12, iOS 15, tvOS 15, watchOS 8'}
DROP = re.compile(r'^\s*(@_spi\([^)]*\)\s*)?(internal |package |public )?import (InternalCollectionsUtilities|CollectionsInternal|_RopeModule|_FoundationCollections|Foundation_Private[.\w]*|ReflectionInternal|MachO\.dyld|os|FoundationEssentials)\b.*$')
# Attributes of FoundationAttributes whose value types live in the closed-source part of Apple's Foundation
# (grammar agreement/inflection, PresentationIntent, Markdown source positions, list delimiters). They are kept in the
# file but compiled only with -D LB_APPLE_CLOSED_FOUNDATION_TYPES, once those types exist here. Logic Pro 13 uses
# none of them (it uses link, replacementIndex, inlinePresentationIntent - see work/r67/inventory13.tsv).
CLOSED = ['AgreementConcept', 'AgreementArgument', 'ReferentConcept', 'Morphology', 'InflectionRule',
          'AssumedFallbackInflection', 'InflectionAlternative', 'PresentationIntent', 'MarkdownSourcePosition',
          'ListItemDelimiter']
CLOSED_TYPES = r'(AttributedString\.MarkdownSourcePosition|\bPresentationIntent\b|\bMorphology\b|\bInflectionRule\b|\bInflectionConcept\b|\bTermOfAddress\b)'
def guard_closed(s, foundation_attributes):
    names = '|'.join(CLOSED)
    out, i, lines = [], 0, s.split('\n')
    def block_end(j):
        depth, started = 0, False
        while j < len(lines):
            depth += lines[j].count('{') - lines[j].count('}')
            if '{' in lines[j]: started = True
            if started and depth <= 0: return j
            j += 1
        return j
    def open_guard():
        k = 0   # every attribute line (@frozen, @available, @_spi ...) right before the declaration goes inside
        while k < len(out) and out[len(out) - 1 - k].strip().startswith('@'): k += 1
        out.insert(len(out) - k, '#if LB_APPLE_CLOSED_FOUNDATION_TYPES')
    while i < len(lines):
        l = lines[i]
        prop = foundation_attributes and re.match(r'\s*public let \w+\s*:\s*(%s)Attribute\s*$' % names, l)
        blk = (foundation_attributes and re.match(r'\s*(public enum (%s)Attribute\b|extension AttributeScopes\.FoundationAttributes\.(%s)Attribute\b)' % (names, names), l)) \
              or (re.match(r'\s*(public |internal |fileprivate |private )?(static )?(init\??|func \w+|subscript)\b', l) and re.search(CLOSED_TYPES, l))
        if prop:
            open_guard(); out += [l, '#endif']; i += 1; continue
        if blk:
            open_guard(); end = block_end(i)
            out += lines[i:end + 1] + ['#endif']; i = end + 1; continue
        out.append(l); i += 1
    return '\n'.join(out)
def port(src, dst):
    s = open(src, encoding='utf-8').read()
    if '/AttributedString/' in src.replace('\\', '/'): s = guard_closed(s, os.path.basename(src) == 'FoundationAttributes.swift')
    # swift-foundation builds as a SwiftPM package; inside the single Foundation module `package` equals `internal`.
    s = re.sub(r'(^|(?<=\s))package (?=(extension|func|var|let|struct|enum|init|static|class|final|typealias|subscript|mutating|protocol|convenience|required)\b)', 'internal ', s, flags=re.M)
    if os.path.basename(src) == 'AttributeScope.swift':
        # ReflectionInternal (Apple-private) is replaced by _LBReflectedType (FoundationLB, stdlib field reflection);
        # MachO.dyld's _dyld_image_count by a direct libdyld binding.
        s = re.sub(r'(?<![A-Za-z_.])Type\(', '_LBReflectedType(', s); s = s.replace('[Type :', '[_LBReflectedType :').replace('_dyld_image_count()', '_lb_dyld_image_count()')
    if os.path.basename(src) == 'LockedState.swift':
        # Apple's Darwin build locks with os_unfair_lock through a private module (C.os.lock); here the portable
        # pthread_mutex branch of the same file is used (pthreads come from Darwin).
        s = s.replace('#if canImport(os)', '#if false').replace('canImport(Bionic) || canImport(Glibc) || canImport(Musl)', 'true')
        s = s.replace('#elseif canImport(WinSDK)', '#elseif false').replace('#elseif canImport(Bionic)', '#elseif true\nimport Darwin\n#elseif false')
    s = '\n'.join('// LB-removed: ' + l.strip() if DROP.match(l) else l for l in s.split('\n'))
    for k, v in AVAIL.items(): s = s.replace('@available(%s, *)' % k, '@available(%s, *)' % v)
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    open(dst, 'w', encoding='utf-8').write(s)
n = 0
for f in sorted(glob.glob(os.path.join(sf, 'Sources/FoundationEssentials/AttributedString/*.swift'))):
    # String.Index+ABI.swift: the same extension ships with RopeModule (Utilities); one copy per module
    if os.path.basename(f) == 'String.Index+ABI.swift': continue
    port(f, os.path.join(out, 'AttributedString', os.path.basename(f).replace(' ', '_'))); n += 1
# General swift-foundation pieces the AttributedString sources use.
for rel in ('LockedState.swift', 'CodableWithConfiguration.swift', 'String/StringBlocks.swift'):
    port(os.path.join(sf, 'Sources/FoundationEssentials', rel), os.path.join(out, 'Essentials_' + rel.replace('/', '_'))); n += 1
for sub in ('RopeModule', 'InternalCollectionsUtilities'):
    for f in sorted(glob.glob(os.path.join(sc, 'Sources', sub, '**', '*.swift'), recursive=True)):
        rel = os.path.relpath(f, os.path.join(sc, 'Sources'))
        port(f, os.path.join(out, rel.replace('/', '_').replace(' ', '_'))); n += 1
open(os.path.join(out, 'UPSTREAM.txt'), 'w').write(
    'swift-foundation swift-6.2-RELEASE a1c611f6ecc0164b5a489f23013e5c637e9e5cd1 Sources/FoundationEssentials/AttributedString\n'
    'swift-collections 1.1.4 671108c96644956dddcd89dd59c203dcdb36cec7 Sources/RopeModule, Sources/InternalCollectionsUtilities\n'
    'Both Apache-2.0 with Runtime Library Exception. Generated by outputs/LogicBridge/swift/sdk/port_attributedstring.py\n')
print('ported', n, 'files')
