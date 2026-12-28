. "$PSScriptRoot/local-env.ps1"
# LogicBridge: compile one Darwin Swift overlay (work\apple\swift-5.3.3-darwin-overlays) for x86_64-apple-macosx with the
# Windows Swift toolchain. Request in swift\overlays\request.txt: line 1 module name, line 2 extra flags, then source files
# (relative to the overlays tree). Output: swift\overlays\<Module>.o and work\swift-overlays\<Module>.swiftmodule\.
$ErrorActionPreference = 'Continue'
$base = (Get-Location).Path
$work = Resolve-Path (Join-Path $base '..\..\work')
$tc = Join-Path $env:LOCALAPPDATA 'Programs\Swift\Toolchains\6.4.3+Asserts\usr\bin'
$sdk = Join-Path $work 'LBMacSDK'
$mod = Join-Path $work 'swift-core-build\Core'
$cmod = Join-Path $work 'swift-core-build\Concurrency'
$shims = Join-Path $work 'apple\swift-6.4.3\Runtimes\Core\SwiftShims\swift\shims'
$src = Join-Path $work 'apple\swift-5.3.3-darwin-overlays'
$ovl = Join-Path $work 'swift-overlays'

$req = Get-Content (Join-Path $PSScriptRoot 'request.txt')
$name = $req[0].Trim()
$extra = @(); if ($req[1].Trim()) { $extra = $req[1].Trim() -split '\s+' }
# LBTARGET=<macOS version> in the flags line: deployment target of this overlay (default 13.0). Foundation uses 15.0
# like Apple's (stored properties with macOS 14/15 availability in swift-foundation's AttributedString scopes).
$target = 'x86_64-apple-macosx13.0'
$extra = @($extra | ForEach-Object { if ($_ -match '^LBTARGET=(.+)$') { $script:target = "x86_64-apple-macosx$($Matches[1])" } else { $_ } } | Where-Object { $_ })
$files = $req | Select-Object -Skip 2 | Where-Object { $_.Trim() } | ForEach-Object { Join-Path $PSScriptRoot ("SwiftUI/" + (Split-Path $_.Trim() -Leaf)) }
# The source list goes into a response file (swiftc @file): long lists exceed the Windows command-line limit.
$rsp = Join-Path $PSScriptRoot "$name.sources.rsp"
($files | ForEach-Object { '"' + ($_ -replace '\\','/') + '"' }) -join "`n" | Set-Content -Encoding ascii $rsp
$mdir = Join-Path $PSScriptRoot "$name.swiftmodule"
New-Item -ItemType Directory -Force $mdir | Out-Null
$log = Join-Path $PSScriptRoot "compile-swiftui.log"
& "$tc\swiftc.exe" -target $target -sdk $sdk -module-cache-path "$PSScriptRoot/cache/clang" -I $mod -I $cmod -I (Join-Path $work "r527\devtools\mod") -I $ovl -Isystem (Join-Path $work "swift-overlay-shims") -Isystem $shims -O -swift-version 5 `
  -parse-as-library -diagnostic-style llvm -enable-library-evolution -module-name $name -module-link-name "swift$name" `
  -emit-module-path (Join-Path $mdir 'x86_64-apple-macos.swiftmodule') -whole-module-optimization `
  -c "@$rsp" -o (Join-Path $PSScriptRoot "stage/swift/overlays/$name.o") @extra 2>&1 | ForEach-Object { "$_" } | Set-Content -Encoding utf8 $log
"swiftc_exit=$LASTEXITCODE" | Add-Content $log
