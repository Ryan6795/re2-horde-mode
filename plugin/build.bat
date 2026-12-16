@echo off
rem Builds horde_net.dll into plugin\out.
rem Needs Visual Studio (any edition with the C++ workload) and a REFramework source checkout:
rem   build.bat C:\path\to\REFramework
rem The plugin registers a Lua table in REFramework's Lua state, so it is built against the Lua
rem sources REFramework itself uses (dependencies\lua\src) and its plugin header (include).
setlocal
set "HERE=%~dp0"
set "REF=%~1"
if "%REF%"=="" (
    echo usage: build.bat ^<path to REFramework source^>
    exit /b 1
)
if not exist "%REF%\include\reframework\API.h" (
    echo "%REF%" is not a REFramework source checkout
    exit /b 1
)
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" (
    echo vswhere.exe not found: install Visual Studio with the C++ workload
    exit /b 1
)
for /f "usebackq delims=" %%i in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VS=%%i"
if not defined VS (
    echo no Visual Studio installation with the C++ x64 tools found
    exit /b 1
)
call "%VS%\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1

set "OUT=%HERE%out"
set "LUASRC=%REF%\dependencies\lua\src"
set "LUAOUT=%OUT%\lua"
if not exist "%LUAOUT%" mkdir "%LUAOUT%"
cl /nologo /c /O2 /W3 "%LUASRC%\*.c" /Fo"%LUAOUT%\\" || exit /b 1
cl /nologo /LD /EHsc /O2 /std:c++20 /W3 /I "%REF%\include" /I "%LUASRC%" "%HERE%horde_net.cpp" "%LUAOUT%\*.obj" /Fo"%OUT%\horde_net.obj" /Fe"%OUT%\horde_net.dll" /link /NOLOGO ws2_32.lib || exit /b 1
echo built %OUT%\horde_net.dll
