#!/bin/bash
# LogicBridge: link darling-corefoundation (objects from dcfbuild.sh) into the guest CoreFoundation.
# Replaces linker features zig lacks: -alias_list (constructor copies), -sectcreate (.incbin),
# -alias ___CFConstantStringClassReference (assembly .set in NSConstantString's own object).
set -e
PFX=$1; DST=$2
T=$(mktemp -d)
# 1. ___CFConstantStringClassReference = OBJC_CLASS_$___NSCFConstantString (same object file).
source $(dirname $0)/dcfflags.sh; CFL="$CFLAGS"
cd $SRC
python3 -m ziglang cc $CFL -x objective-c -S NSConstantString.m -o $T/NSConstantString.s
printf '\n.globl ___CFConstantStringClassReference\n.set ___CFConstantStringClassReference, _OBJC_CLASS_$___NSCFConstantString\n' >> $T/NSConstantString.s
python3 -m ziglang cc -target x86_64-macos.13.0 -c $T/NSConstantString.s -o $OUT/NSConstantString.o
# 2. Symbol aliases (all data): exported variables filled before any client code runs.
python3 - "$SRC/SymbolAliases" "$OUT" > $T/lb_aliases.c <<'PY'
import sys, glob, lief
lief.logging.disable()
defined=set()
for o in glob.glob(sys.argv[2]+'/*.o'):
    b=lief.MachO.parse(o)
    if b is None: continue
    defined |= {x.name for x in b.at(0).symbols if x.value or x.type != 0}
pairs=[l.split() for l in open(sys.argv[1]) if l.strip() and not l.startswith('#')]
pairs=[(alias,orig) for orig,alias in pairs if alias not in defined]
print('/* generated from SymbolAliases */')
for a,o in pairs: print('extern const void *const %s __asm__("%s");' % ('o_'+o[1:], o))
for a,o in pairs: print('__attribute__((visibility("default"))) const void *%s __asm__("%s");' % ('a_'+a[1:], a))
print('__attribute__((constructor(101))) static void lb_cf_aliases(void) {')
for a,o in pairs: print('  a_%s = o_%s;' % (a[1:], o[1:]))
print('}')
PY
python3 -m ziglang cc -target x86_64-macos.13.0 -O1 -c $T/lb_aliases.c -o $T/lb_aliases.o
# 3. Unicode tables in __UNICODE (CFUniChar reads them with getsectiondata).
cat > $T/lb_unicode.s <<ASM
.section __UNICODE,__csbitmaps
.incbin "$SRC/CFCharacterSetBitmaps.bitmap"
.section __UNICODE,__properties
.incbin "$SRC/CFUniCharPropertyDatabase.data"
.section __UNICODE,__data
.incbin "$SRC/CFUnicodeData-L.mapping"
ASM
python3 -m ziglang cc -target x86_64-macos.13.0 -c $T/lb_unicode.s -o $T/lb_unicode.o
python3 -m ziglang cc -target x86_64-macos.13.0 -O2 -c $HOME/src/dcf-shim/lb_tsd.c -o $T/lb_tsd.o
for f in libobjc.A.dylib libicucore.A.dylib system/libdispatch.dylib; do cp $PFX/usr/lib/$f $T/; done
python3 -m ziglang cc -target x86_64-macos.13.0 -dynamiclib -o $DST $OUT/*.o $T/lb_aliases.o $T/lb_unicode.o $T/lb_tsd.o \
  $T/libobjc.A.dylib $T/libicucore.A.dylib $T/libdispatch.dylib \
  -Wl,-install_name,/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation \
  -Wl,-compatibility_version,150.0.0 -Wl,-current_version,1153.18.0 -Wl,-undefined,dynamic_lookup
rm -rf $T
