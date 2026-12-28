# Builds r526_api_probe.macho against the candidate SwiftUI of this round (run from outputs\LogicBridge, like build-probes.ps1).
. "$PSScriptRoot/local-env.ps1"
$ErrorActionPreference='Stop'
$root=(Get-Location).Path
$work=(Resolve-Path ../../work).Path
$prefix=Join-Path $root 'prefix-objc4'
$fw=Join-Path $prefix 'System/Library/Frameworks'
$dir=$PSScriptRoot
$zig="$work/zig/ziglang/zig.exe"
foreach ($name in 'CoreFoundation','Combine','CoreGraphics','AppKit','Foundation') {
 $version=if ($name -in 'AppKit','Foundation') {'C'} else {'A'}
 Copy-Item "$fw/$name.framework/Versions/$version/$name" "$dir/$name.dylib"
}
$libs=@(Get-ChildItem "$prefix/usr/lib/swift/*.dylib" | ForEach-Object { $_.FullName })
$libs+=@("$dir/SwiftUI.dylib","$dir/CoreGraphics.dylib","$dir/AppKit.dylib","$dir/Foundation.dylib","$dir/Combine.dylib","$dir/CoreFoundation.dylib")
Copy-Item "$dir/stage/prefix-objc4/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI" "$dir/SwiftUI.dylib"
$name=$env:LB_PROBE_NAME
$env:LB_PROBE=$name
$build=& "$dir/compile-probe.ps1" -ObjectDirectory $dir
$build|Set-Content "$dir/$name-build.log"
if ($build[-1] -ne 'swiftc_exit=0') { $build|Select-Object -Last 30;throw "compile $name" }
& $zig cc -target x86_64-macos.13.0 -isysroot "$work/LBMacSDK" "$dir/$name.o" @libs "$prefix/usr/lib/system/libdispatch.dylib" "$prefix/usr/lib/libobjc.A.dylib" -o "$dir/$name.macho"
if ($LASTEXITCODE) {throw "link $name"}
"Built $name $((Get-FileHash "$dir/$name.macho" -Algorithm SHA256).Hash)"
