@echo off
rem Rebuilds the C/C++ dependencies as static libraries. They use the DLL C
rem runtime (/MD), like the raylib.lib that ships with Odin. Only needed when third_party sources change:
rem the built .lib files are kept in the repository, so a normal build needs
rem nothing but the Odin compiler.
rem
rem Needs Visual Studio's C++ tools (found with vswhere).

setlocal
cd /d "%~dp0"
where cl >nul 2>nul
if not errorlevel 1 goto have_cl
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
for /f "usebackq delims=" %%i in (`"%VSWHERE%" -latest -property installationPath`) do set "VS=%%i"
call "%VS%\VC\Auxiliary\Build\vcvars64.bat" >nul
:have_cl

if not exist lib mkdir lib
cl /nologo /c /O2 /MD /EHsc /std:c++17 /DXATLAS_C_API=1 /DNDEBUG third_party\xatlas\source\xatlas\xatlas.cpp /Fo:lib\xatlas.obj
if errorlevel 1 exit /b 1
lib /nologo /OUT:lib\xatlas.lib lib\xatlas.obj
if errorlevel 1 exit /b 1
del lib\xatlas.obj
echo Built lib\xatlas.lib

rem FBX: ufbx (MIT) plus OzoneUV's small C shim (native\ozone_fbx.c).
cl /nologo /c /O2 /MD /DNDEBUG third_party\ufbx\ufbx.c /Fo:lib\ufbx.obj
if errorlevel 1 exit /b 1
cl /nologo /c /O2 /MD /DNDEBUG native\ozone_fbx.c /Fo:lib\ozone_fbx.obj
if errorlevel 1 exit /b 1
lib /nologo /OUT:lib\ufbx.lib lib\ufbx.obj lib\ozone_fbx.obj
if errorlevel 1 exit /b 1
del lib\ufbx.obj lib\ozone_fbx.obj
echo Built lib\ufbx.lib

rem Images: a private copy of stb_image (third_party\stb, public domain / MIT)
rem behind a small shim (native\ozone_image.c), so JPEG and the rest decode
rem even though raylib brings its own restricted stb_image.
cl /nologo /c /O2 /MD /DNDEBUG native\ozone_image.c /Fo:lib\ozone_image.obj
if errorlevel 1 exit /b 1
lib /nologo /OUT:lib\ozone_image.lib lib\ozone_image.obj
if errorlevel 1 exit /b 1
del lib\ozone_image.obj
echo Built lib\ozone_image.lib
