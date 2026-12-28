# b.sh <job>: compile + link the SwiftUI of this folder (background job); result in the job log
W=$LOGICBRIDGE/work; J=$W/r67/jobs
cat > $J/$1_swiftui.ps1 <<'PS'
$root="$env:LOGICBRIDGE"
Set-Location "$root\outputs\LogicBridge"
$t=Get-Date; & "$root\work\r537\swift\compile.ps1"; "compile $([int]((Get-Date)-$t).TotalSeconds) s"
$log=Get-Content "$root\work\r537\swift\compile-swiftui.log"; $log | Select-String 'error:|swiftc_exit' | Select-Object -First 40
if(($log | Select-String 'swiftc_exit=0')){ $env:PATH="C:\Program Files\Git\bin;$env:PATH"; & "$root\work\r537\swift\link.ps1" 2>&1 | Select-Object -Last 14 }
PS
for i in $(seq 1 80); do [ -f $J/$1_swiftui.done ] && break; sleep 2; done; iconv -f utf-16le -t utf-8 -c $J/$1_swiftui.log | tail -${2:-45}; sha256sum $W/r537/swift/stage/prefix-objc4/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI | cut -c1-16
