#!/bin/bash
# combine_build.sh : compile the Combine module (OpenCombine sources as patched in work/swift-overlay-gen/Combine)
cd $LOGICBRIDGE/work/swift-overlay-gen/Combine
files=$(find . -name "*.swift" | sed 's#^\./#../../swift-overlay-gen/Combine/#' | sort)
W='%LOGICBRIDGE%\work\apple\OpenCombine-src\Sources\COpenCombineHelpers\include'
bash ~/lbtools/overlay.sh Combine "-I $W" $files >/dev/null; N=60 bash ~/lbtools/overlay_wait.sh | tail -2
grep -a "error:" /tmp/ov.txt | sed 's/.*swift-overlay-gen.Combine.//' | sort -u | head -20 | cut -c1-220
