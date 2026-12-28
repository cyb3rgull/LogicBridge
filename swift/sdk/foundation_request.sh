#!/bin/bash
# LogicBridge: write swift/overlays/request.txt for the Foundation overlay (Apple's 5.3.3 overlay sources, LogicBridge
# additions in FoundationLB, swift-foundation's AttributedString in FoundationAS - see port_attributedstring.py).
L=$(cd $(dirname $0)/../.. && pwd); G=$(cd $L/../../work/swift-overlay-gen && pwd)
{ echo Foundation; echo "LBTARGET=15.0 -D FOUNDATION_FRAMEWORK -D COLLECTIONS_SINGLE_MODULE"
  ls $G/Foundation/*.swift | xargs -n1 basename | grep -v "AffineTransform\|URLSession.swift\|URLCache.swift\|NSOrderedCollectionDifference\|NSItemProvider" | sed 's|^|../../swift-overlay-gen/Foundation/|'
  ls $G/FoundationLB/*.swift | xargs -n1 basename | sed 's|^|../../swift-overlay-gen/FoundationLB/|'
  (cd $G/FoundationAS && find . -name "*.swift" | sort | sed 's|^\./|../../swift-overlay-gen/FoundationAS/|')
} > $L/swift/overlays/request.txt
echo "request: $(($(wc -l < $L/swift/overlays/request.txt) - 2)) files"
