@echo off
rem Release build of OzoneUV: optimised, no debug symbols, unused code removed.
rem Output: release\OzoneUV.exe. Needs only the Odin compiler (lib\xatlas.lib,
rem lib\ufbx.lib and lib\ozone_image.lib are prebuilt; see build_deps.bat).

if not exist release mkdir release
odin build . -out:release\OzoneUV.exe -o:speed -disable-assert -vet -resource:assets\OzoneUV.rc ^
  -extra-linker-flags:"/DEBUG:NONE /OPT:REF /OPT:ICF"
if errorlevel 1 exit /b 1
if exist release\OzoneUV.pdb del release\OzoneUV.pdb
copy /y LICENSE release\LICENSE.txt >nul
copy /y THIRD_PARTY_NOTICES.md release\THIRD_PARTY_NOTICES.md >nul
copy /y converters.ini release\converters.ini >nul
if not exist release\lang mkdir release\lang
copy /y lang\*.po release\lang\ >nul
copy /y lang\ozoneuv.pot release\lang\ >nul
echo Built release\OzoneUV.exe
