param([string]$Out)
# CoreData.<Out>: the objects of the build that made the released file (R535's in-memory store and extra), with the index for fetches by equality.
$ErrorActionPreference='Continue'
$Work="$env:LOGICBRIDGE\work"; $d="$Work\r567\coredata"
$stage="$Work\coredata-build-96c581228061437c99b93de90e9e8f81"; $src="$stage/src/darling-cocotron/CoreData"; $sdk="$Work/LBMacSDK"; $prefix="$Work\r525-manual\prefix-objc4"
$env:ZIG_GLOBAL_CACHE_DIR="$d\zig-global"; $env:ZIG_LOCAL_CACHE_DIR="$d\zig-local"; $env:PYTHONUTF8="1"; Set-Location $d
foreach($n in 'NSManagedObjectContext','NSManagedObject','NSManagedObjectMutableSet','NSEntityDescription','NSSQLitePersistentStore','NSSQLitePersistentStore+Apple'){
  & "$Work/zig/ziglang/zig.exe" cc -target x86_64-macos.13.0 -isysroot "$sdk" -idirafter "$sdk/usr/include" -iframework "$sdk/System/Library/Frameworks" -O2 -g0 -fblocks -fconstant-cfstrings -fexceptions -fobjc-exceptions -Wno-nullability-completeness -include Foundation/Foundation.h -I "$d/include" -I "$src/include" -I "$src" -I "$stage/src/sqlite" -c "$d/$n.m" -o "$d/$n.o" 2>&1 | Select-String 'error|undeclared' -Context 0,3
  "compile $n $LASTEXITCODE"; if($LASTEXITCODE){exit 1}
}
$inputs=@(Get-ChildItem "$stage/src/coco-obj/CoreData" -Filter '*.o'|Sort-Object Name|% { if(Test-Path "$d/$($_.Name)"){"$d/$($_.Name)"}else{$_.FullName} })
$libs=@(Get-ChildItem "$stage/*.dylib"|% FullName); $libs+=@("$prefix/usr/lib/libobjc.A.dylib","$prefix/usr/lib/libz.1.dylib","$prefix/usr/lib/system/libdispatch.dylib","$prefix/usr/lib/libsqlite3.dylib")
foreach ($name in 'Core','Darwin','ObjectiveC','Dispatch','CoreFoundation') { $libs+="$prefix/usr/lib/swift/libswift$name.dylib" }
& "$Work/zig/ziglang/zig.exe" cc -target x86_64-macos.13.0 -dynamiclib -o "$d/CoreData.$Out" @inputs "$stage/CoreData.o" @libs "-Wl,-install_name,/System/Library/Frameworks/CoreData.framework/Versions/A/CoreData" '-Wl,-undefined,dynamic_lookup' 2>&1 | Select-Object -Last 5
"link $LASTEXITCODE"
python run_probe.py "CoreData.$Out" 2>&1
