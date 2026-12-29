@echo off
cd /d "%~dp0"
call "C:\Program Files (x86)\Microsoft Visual Studio\2019\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
call "%LOGICBRIDGE%\work\clang-cl.cmd" /nologo -TP -DNOMINMAX -DUNICODE -D_UNICODE /std:c++20 /O2 /EHsc -msse4.1 -w /c lbvst3scan.cpp /Folbvst3scan.obj || exit /b 1
link /nologo lbvst3scan.obj /OUT:lbvst3scan.exe user32.lib gdi32.lib ole32.lib shell32.lib uuid.lib comctl32.lib || exit /b 1
