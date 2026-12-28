#!/bin/bash
# LogicBridge: build swift-corelibs-libdispatch as x86_64 Mach-O guest dylib.
S=$HOME/src/corelibs-dispatch; O=$HOME/src/dispatch-obj; mkdir -p $O
CC="python3 -m ziglang cc -target x86_64-macos.12.0"
FLAGS="-O2 -g0 -fblocks -fno-exceptions -I$O -I$S -I$S/src -I$S/private -I$HOME/src/dispatch-shim -idirafter $HOME/src/dispatch-objc -DHAVE_CONFIG_H -DLOGICBRIDGE=1 -D__DISPATCH_BUILDING_DISPATCH__ -DDISPATCH_USE_DTRACE=0 -include $HOME/lbtools/dispatch_prefix.h -Wno-unused-command-line-argument -Wno-deprecated-declarations"
SRCS="${@:-allocator.c apply.c benchmark.c data.c init.c introspection.c io.c mach.c object.c once.c queue.c semaphore.c source.c time.c transform.c voucher.c shims.c event/event.c event/event_kevent.c shims/lock.c shims/yield.c event/workqueue.c data.m object.m}"
fail=0
for f in $SRCS; do b=$(echo $f | tr / _); o=$O/$b.o
  extra=""; case $f in *.m) extra="-fobjc-runtime=macosx-12.0";; esac
  if ! $CC $FLAGS $extra -c $S/src/$f -o $o 2>$O/$b.err; then echo "FAIL $f $(grep -c 'error:' $O/$b.err)"; fail=$((fail+1)); fi
done
echo "failed=$fail"
