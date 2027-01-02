# LogicBridge Manager.exe, in work\r579\manager\out; build.ps1 test: the one for update.py, in out-test
param($kind = "")
$p="$env:LOGICBRIDGE"; $q="$p\outputs\LogicBridge\quellen"; $s="$q\setup"; $m="$q\manager"; $d="$p\work\r579\manager\out$(if ($kind) {"-$kind"})"; $define=if ($kind -eq "test") {"/DUPDATE_TEST"}; [void](New-Item -ItemType Directory -Force $d); Set-Location $d
@"
#include "$($s.Replace('\','\\'))\\resource.h"
1 ICON "$($s.Replace('\','\\'))\\setup.ico"
IDR_GULL RCDATA "$($s.Replace('\','\\'))\\gull.png"
IDR_LOGO RCDATA "$($s.Replace('\','\\'))\\logo.png"
IDR_SEVEN RCDATA "C:\\Program Files\\7-Zip\\7z.dll"
"@ | Out-File -Encoding ascii "$d\manager.rc"
@"
@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2019\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
cd /d "$d"
rc /nologo /fo manager.res manager.rc || exit /b 2
cl /nologo /utf-8 $define /DUNICODE /D_UNICODE /W3 /EHsc /std:c++latest /O2 /MT /Fomanager.obj "$m\manager.cpp" manager.res "/FeLogicBridge Manager.exe" /link /SUBSYSTEM:WINDOWS user32.lib gdi32.lib shell32.lib ole32.lib oleaut32.lib advapi32.lib bcrypt.lib crypt32.lib normaliz.lib uuid.lib propsys.lib d2d1.lib dwrite.lib windowscodecs.lib dwmapi.lib d3d11.lib dxgi.lib dcomp.lib version.lib wininet.lib || exit /b 3
"@ | Out-File -Encoding ascii "$d\b.cmd"
cmd /c "$d\b.cmd" 2>&1; "exit $LASTEXITCODE"
