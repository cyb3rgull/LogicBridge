# Logic Pro 13.exe (and the stand-ins of its test)
$w="$env:LOGICBRIDGE\work"; $d="$w\r558\start"; Set-Location $d
[void](New-Item -ItemType Directory -Force "$d\out")
'1 ICON "..\\..\\wc-assets\\logic.ico"' | Out-File -Encoding ascii "$d\start.rc"
@"
@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2019\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
cd /d "$d"
rc /nologo /fo out\start.res start.rc || exit /b 2
cl /nologo /utf-8 /DUNICODE /D_UNICODE /W3 /EHsc /std:c++17 /O2 /MT /Foout\ logic_start.cpp out\start.res "/Feout\Logic Pro 13.exe" /link /SUBSYSTEM:WINDOWS user32.lib gdi32.lib shell32.lib ole32.lib advapi32.lib bcrypt.lib dwmapi.lib || exit /b 3
cl /nologo /utf-8 /EHsc /std:c++17 /O2 /MT /Foout\ stub.cpp /Feout\stub.exe user32.lib gdi32.lib || exit /b 4
"@ | Out-File -Encoding ascii "$d\out\b.cmd"
cmd /c "$d\out\b.cmd" 2>&1; "exit $LASTEXITCODE"
