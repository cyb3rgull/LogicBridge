# refresh.ps1: the test plug-ins' cache as the start script would make it
$o="$env:LOGICBRIDGE\work\r535\vst3\test\out"
$env:LB_VST3_PATH="$o\VST3"; $env:LB_VST3_CACHE="$o\cache.txt"
for($i=0;$i -lt 4;$i++){ cmd /c """$o\lbvst3scan.exe"" --refresh 2>&1" }
Get-Content "$o\cache.txt"
