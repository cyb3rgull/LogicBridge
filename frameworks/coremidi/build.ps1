# Build only in this isolated directory. No guest launch and no installation.
$ErrorActionPreference='Stop'
$D=$PSScriptRoot
$W=(Resolve-Path "$D/../..").Path
$L=(Resolve-Path "$W/../outputs/LogicBridge").Path
$prefix="$W/r513/probe-prefixes/baseline"
$fw="$prefix/System/Library/Frameworks"
$name='/System/Library/Frameworks/CoreMIDI.framework/Versions/A/CoreMIDI'
$old="$D/baseline.macho"
$source="$D/baseline.c"
if ((Get-FileHash $old).Hash -ne 'B75AF09174FA023E3B373B7D70E097C054E50413C98F07389A969C1C12E19619' -or
    (Get-FileHash $source).Hash -ne 'BAF6BECAE7DF237CF8BE1C218A32A3234A7E9AB8800F91FFE13209FC7BF5DA7B') {throw 'Baseline mismatch'}
foreach ($lib in "$fw/CoreMIDI.framework/CoreMIDI", "$prefix$name") {
    if ((Get-FileHash $lib).Hash -ne (Get-FileHash $old).Hash) {throw "Baseline mismatch: $lib"}
}
$dir="$D/build"
if(Test-Path -LiteralPath $dir){ $dir+='-'+[Guid]::NewGuid().ToString('N').Substring(0,8) }
[void](New-Item $dir -ItemType Directory)
$env:ZIG_GLOBAL_CACHE_DIR="$D/zig-global"
$env:ZIG_LOCAL_CACHE_DIR="$D/zig-local"
$zig="$W/zig/ziglang/zig.exe"
foreach ($path in 'usr/lib/libobjc.A.dylib','usr/lib/libz.1.dylib','usr/lib/system/libdispatch.dylib') { Copy-Item "$prefix/$path" $dir }
Copy-Item "$fw/CoreFoundation.framework/Versions/A/CoreFoundation" "$dir/libCoreFoundation.dylib"
Copy-Item "$fw/Foundation.framework/Versions/C/Foundation" "$dir/libFoundation.dylib"
$libs=@(Get-ChildItem "$dir/*.dylib" | ForEach-Object { $_.FullName })
$flags=@('-cc1','-triple','x86_64-apple-macosx13.0.0-unknown','-emit-obj','-target-cpu','core2','-mrelocation-model','pic','-pic-level','2','-mframe-pointer=all','-funwind-tables=2','-isysroot',"$W/LBMacSDK",'-F',"$W/LBMacSDK/System/Library/Frameworks",'-isystem',"$W/zig/ziglang/lib/include",'-isystem',"$W/zig/ziglang/lib/libc/include/any-macos-any",'-DTARGET_OS_WASI=0','-O2','-fblocks','-fencode-extended-block-signature','-fmax-type-align=16','-DNDEBUG','-vectorize-loops','-vectorize-slp','-fgnuc-version=4.2.1','-x','c','-Wall','-Werror=implicit-function-declaration');
$target=@('-target','x86_64-macos.13.0','-fno-compiler-rt','-fno-ubsan-rt','-O','ReleaseFast','-lc','-j1')
& $zig @flags -o "$dir/CoreMIDI.o" "$D/lb_coremidi.c"
if ($LASTEXITCODE) {throw 'Framework compile failed'}
$out="$dir/CoreMIDI.dylib"
& $zig build-lib @target -dynamic "-femit-bin=$out" "$dir/CoreMIDI.o" @libs -install_name $name
if ($LASTEXITCODE) {throw 'Framework link failed'}
function Get-Exports($Library) {
    $symbols=llvm-nm -gU $Library
    if ($LASTEXITCODE -or !$symbols) {throw "Cannot inspect exports: $Library"}
    $symbols | ForEach-Object { ($_ -split ' ')[-1] }
}
$before=Get-Exports $old
$after=Get-Exports $out
$delta=Compare-Object $before $after
if($delta){$delta|Out-Host;throw 'Export mismatch'}
$deps=Compare-Object (llvm-objdump --macho --dylibs-used $old | Select-Object -Skip 1) (llvm-objdump --macho --dylibs-used $out | Select-Object -Skip 1)
if($deps){$deps|Out-Host;throw 'Dependency mismatch'}
Write-Output ("Export match: {0} SHA256={1} {2}" -f $after.Count,(Get-FileHash $out).Hash,$out)
if (Test-Path "$D/probe.c") {
    Copy-Item $old "$dir/baseline.dylib"
    & $zig @flags -o "$dir/probe.o" "$D/probe.c"
    if($LASTEXITCODE){throw 'Probe compile failed'}
    & $zig build-exe @target "-femit-bin=$dir/probe.macho" "$dir/probe.o" "$dir/baseline.dylib" "$dir/libCoreFoundation.dylib" "$dir/libobjc.A.dylib"
    if($LASTEXITCODE){throw 'Probe link failed'}
    Write-Output ("Probe SHA256={0} {1}" -f (Get-FileHash "$dir/probe.macho").Hash,"$dir/probe.macho")
}
