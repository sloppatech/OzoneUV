@echo off
rem Builds ozoneuv.dll, OzoneUV's unwrapper as a plain C library for host
rem plugins (docs/dll.md, include/ozoneuv.h). Output: release\ozoneuv.dll,
rem release\ozoneuv.lib (import library) and release\ozoneuv.h. Needs only the
rem Odin compiler and the MSVC linker it finds; the DLL has no GUI, no raylib.
rem
rem -linker:msvc: the default linker's import library names its descriptor in
rem a way MSVC's link.exe cannot resolve. /NODEFAULTLIB:libcmt: the C
rem libraries in lib\ use the DLL runtime (/MD); Odin's static one stays out.

setlocal
cd /d "%~dp0"
if not exist release mkdir release
odin build dll -build-mode:dll -out:release\ozoneuv.dll -o:speed -disable-assert -linker:msvc ^
  -extra-linker-flags:"/NODEFAULTLIB:libcmt /DEBUG:NONE /OPT:REF /OPT:ICF"
if errorlevel 1 exit /b 1
if exist release\ozoneuv.pdb del release\ozoneuv.pdb
if exist release\ozoneuv.exp del release\ozoneuv.exp
copy /y include\ozoneuv.h release\ozoneuv.h >nul
echo Built release\ozoneuv.dll
