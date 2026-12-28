# Compiles and links Charts.framework (guest) against the SwiftUI of r537/swift; result: Charts, exports.txt
. "$PSScriptRoot/../../r537/swift/local-env.ps1"
$ErrorActionPreference='Continue'
$here=$PSScriptRoot; $work=(Resolve-Path "$here/../..").Path; $ui="$work/r537/swift"
$tc=Join-Path $env:LOCALAPPDATA 'Programs\Swift\Toolchains\6.4.3+Asserts\usr\bin'
& "$tc\swiftc.exe" -target x86_64-apple-macosx14.0 -sdk "$work\LBMacSDK" -module-cache-path "$here/cache" -I "$work\swift-core-build\Core" -I "$work\swift-core-build\Concurrency" -I $ui -I "$work\r527\devtools\mod" -I "$work\swift-overlays" `
  -Isystem "$work\swift-overlay-shims" -Isystem "$work\apple\swift-6.4.3\Runtimes\Core\SwiftShims\swift\shims" -O -swift-version 5 -parse-as-library -diagnostic-style llvm -enable-library-evolution -module-name Charts `
  -emit-module-path "$here/Charts.swiftmodule" -whole-module-optimization -c "$here/Charts.swift" -o "$here/Charts.o" 2>&1 | ForEach-Object { "$_" } | Set-Content -Encoding utf8 "$here/compile.log"
"swiftc_exit=$LASTEXITCODE"; if($LASTEXITCODE){ Get-Content "$here/compile.log" | Select-String 'error:' | Select-Object -First 30; exit 1 }
$pre="$work/r525-manual/prefix-objc4"; $fw="$pre/System/Library/Frameworks"; New-Item -ItemType Directory -Force "$here/l" | Out-Null
foreach($p in @(@('Foundation','C'),@('Combine','A'),@('CoreGraphics','A'),@('CoreFoundation','A'))){ Copy-Item "$fw/$($p[0]).framework/Versions/$($p[1])/$($p[0])" "$here/l/lib$($p[0]).dylib" }
Copy-Item "$ui/stage/prefix-objc4/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI" "$here/l/libSwiftUI.dylib"
$libs=@(Get-ChildItem "$pre/usr/lib/swift/*.dylib" | ForEach-Object { $_.FullName })
& "$work/zig/ziglang/zig.exe" cc -target x86_64-macos.13.0 -isysroot "$work/LBMacSDK" -dynamiclib -o "$here/Charts" "$here/Charts.o" @libs "$here/l/libSwiftUI.dylib" "$here/l/libFoundation.dylib" "$here/l/libCombine.dylib" "$here/l/libCoreGraphics.dylib" "$here/l/libCoreFoundation.dylib" "$pre/usr/lib/libobjc.A.dylib" "$pre/usr/lib/system/libdispatch.dylib" `
  '-Wl,-install_name,/System/Library/Frameworks/Charts.framework/Versions/A/Charts' '-Wl,-compatibility_version,1.0.0' '-Wl,-current_version,1.0.0' '-Wl,-dead_strip_dylibs' 2>&1 | ForEach-Object { "$_" } | Select-Object -First 20
"link_exit=$LASTEXITCODE"
& "$tc\llvm-nm.exe" -gU "$here/Charts" | ForEach-Object { ($_ -split ' ')[-1] } | Set-Content -Encoding ascii "$here/exports.txt"
& "$tc\llvm-objdump.exe" --macho --dylibs-used "$here/Charts"
