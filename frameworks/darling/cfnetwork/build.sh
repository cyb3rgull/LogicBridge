#!/bin/bash
# LogicBridge: CFNetwork.framework for the guest from darling-cfnetwork (Apple CFNetwork + NSURL* classes).
D=$(cd $(dirname $0) && pwd); L=$(cd $D/../.. && pwd); C=$HOME/src/darling-cfnetwork; S=$C/src
O=$HOME/src/coco-obj/CFNetwork; mkdir -p $O
SRCS=$(python3 - <<PY
import re
s=open('$S/CMakeLists.txt').read(); s=re.sub(r'#[^\n]*','',s)
m=re.search(r'set\(cfnetwork_sources(.*?)\)',s,re.S).group(1).split()
print(' '.join(m))
PY
)
export FL="$(cat $L/darling/hitoolbox/hiflags.txt) -I$D/include -I$S -I$S/Headers -I$S/SharedCode -I$S/HTTP -I$S/URL -I$S/Utils -I$S/Cookies -I$S/Host -I$S/Proxies -I$S/Stream -I$S/FTP -I$S/NetServices -I$C/darling-framework/include -I$C/darling-framework/include/CFNetwork -I$C/include -I$C/private_include -DCFNETWORK_LOGICBRIDGE=1 -Wno-implicit-function-declaration $CFN_EXTRA"
export O S
one() { f=$1; n=$(echo ${f%.*} | tr '/' '_'); python3 -m ziglang cc -x objective-c $FL -c $S/$f -o $O/$n.o 2> $O/$n.err && rm -f $O/$n.err || rm -f $O/$n.o; }
export -f one
printf '%s\n' ${CFN_FILES:-$SRCS} | xargs -P 8 -I{} bash -c 'one {}'
echo "built=$(ls $O/*.o 2>/dev/null | wc -l) failed=$(ls $O/*.err 2>/dev/null | wc -l)"
# --- LogicBridge parts and link (run after the compile step above) ---
# CFN_EXTRA used for the compile: -include $D/lb_cfnetwork_prefix.h -I$C/private_include/CFNetwork -I$HOME/src/darling-foundation/internal_include
# Not built: CFNetServices.c (Bonjour), Stream/CFSocketStream.c (needs SecureTransport).
# python3 -m ziglang cc -x objective-c <hiflags> -I$D/include -c $D/lb_curl_notransport.c -o $O/lb_curl_notransport.o
# python3 -m ziglang cc -x objective-c <hiflags> -I$D/include -c $D/lb_systemconfiguration.c -o ~/src/coco-obj/SystemConfiguration/lb_systemconfiguration.o
# coclink.sh SystemConfiguration ... ; LB_LINK_DYLIBS="<SystemConfiguration> <libicucore>" coclink.sh CFNetwork ...
# Foundation re-exports CFNetwork (swiftlink.sh). Source patch: NSURLRequest-copy-class.patch
