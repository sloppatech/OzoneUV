@echo off
rem Release build of ozone: optimised, no debug symbols, unused code removed.
rem Output: release\ozone.exe. Needs only the Odin compiler (lib\xatlas.lib
rem is prebuilt; see build_deps.bat to rebuild it).

if not exist release mkdir release
odin build . -out:release\ozone.exe -o:speed -disable-assert -vet ^
  -extra-linker-flags:"/DEBUG:NONE /OPT:REF /OPT:ICF"
if errorlevel 1 exit /b 1
if exist release\ozone.pdb del release\ozone.pdb
copy /y LICENSE release\LICENSE.txt >nul
copy /y THIRD_PARTY_NOTICES.md release\THIRD_PARTY_NOTICES.md >nul
echo Built release\ozone.exe
