# LogicBridge Setup.exe. work\setup\build\windows.7z is the Windows part (payload.py).
$p="$env:LOGICBRIDGE"; $s="$p\outputs\LogicBridge\quellen\setup"; $d="$p\work\setup\build"; Set-Location $d
@"
#include "$($s.Replace('\','\\'))\\resource.h"
1 ICON "$($s.Replace('\','\\'))\\setup.ico"
IDR_GULL RCDATA "$($s.Replace('\','\\'))\\gull.png"
IDR_LOGO RCDATA "$($s.Replace('\','\\'))\\logo.png"
IDR_SEVEN RCDATA "C:\\Program Files\\7-Zip\\7z.dll"
IDR_WINDOWS RCDATA "windows.7z"
"@ | Out-File -Encoding ascii "$d\setup.rc"
@"
@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2019\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
cd /d "$d"
rc /nologo /fo setup.res setup.rc || exit /b 2
cl /nologo /utf-8 /DUNICODE /D_UNICODE /W3 /EHsc /std:c++latest /O2 /MT /Fosetup.obj "$s\setup.cpp" setup.res "/FeLogicBridge Setup.exe" /link /SUBSYSTEM:WINDOWS user32.lib gdi32.lib shell32.lib ole32.lib oleaut32.lib advapi32.lib bcrypt.lib crypt32.lib normaliz.lib uuid.lib propsys.lib d2d1.lib dwrite.lib dwmapi.lib windowscodecs.lib d3d11.lib dxgi.lib dcomp.lib || exit /b 3
rc /nologo /fo remove.res remove.rc || exit /b 4
cl /nologo /utf-8 /DUNICODE /D_UNICODE /DUNINSTALL /W3 /EHsc /std:c++latest /O2 /MT /Foremove.obj "$s\setup.cpp" remove.res "/FeUninstall.exe" /link /SUBSYSTEM:WINDOWS user32.lib gdi32.lib shell32.lib ole32.lib oleaut32.lib advapi32.lib bcrypt.lib crypt32.lib normaliz.lib uuid.lib propsys.lib d2d1.lib dwrite.lib dwmapi.lib windowscodecs.lib d3d11.lib dxgi.lib dcomp.lib || exit /b 5
"@ | Out-File -Encoding ascii "$d\b.cmd"
(Get-Content "$d\setup.rc") | ? { $_ -notmatch 'IDR_SEVEN|IDR_WINDOWS' } | Out-File -Encoding ascii "$d\remove.rc"
cmd /c "$d\b.cmd" 2>&1; "exit $LASTEXITCODE"
