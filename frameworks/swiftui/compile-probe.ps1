# LogicBridge: compile tests\<LB_PROBE>.swift (x86_64-apple-macosx15.0, Windows Swift toolchain) against the built Swift
# modules to swift\probe\<LB_PROBE>.o. Link: swift/support/probe_link.sh; run: scripts\guest_probe.ps1 (same LB_PROBE).
param([string]$ObjectDirectory)
$ErrorActionPreference = 'Continue'
$base = (Get-Location).Path
$work = Resolve-Path (Join-Path $base '..\..\work')
$name = $env:LB_PROBE
if (!$ObjectDirectory) { $ObjectDirectory=Join-Path $base 'swift\probe' }
$tc = Join-Path $env:LOCALAPPDATA 'Programs\Swift\Toolchains\6.4.3+Asserts\usr\bin'
$shims = Join-Path $work 'apple\swift-6.4.3\Runtimes\Core\SwiftShims\swift\shims'
& "$tc\swiftc.exe" -target x86_64-apple-macosx15.0 -sdk (Join-Path $work 'LBMacSDK') -I (Join-Path $work 'swift-core-build\Core') `
  -I (Join-Path $work 'swift-core-build\Concurrency') -I $ObjectDirectory -I (Join-Path $work 'r527\devtools\mod') -I (Join-Path $work 'swift-overlays') -Isystem (Join-Path $work 'swift-overlay-shims') `
  -Isystem $shims -module-cache-path "$ObjectDirectory/cache/clang" @flags -O -swift-version 5 -diagnostic-style llvm -module-name $name `
  -c (Join-Path $ObjectDirectory "$name.swift") -o (Join-Path $ObjectDirectory "$name.o") 2>&1 | ForEach-Object { "$_" }
"swiftc_exit=$LASTEXITCODE"
