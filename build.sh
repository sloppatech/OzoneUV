#!/usr/bin/env sh
# Builds OzoneUV on Linux or macOS: out/OzoneUV (optimised).
# Needs the Odin compiler and the libraries from build_deps.sh (run it first;
# this script runs it by itself when lib/*.a are missing).
#   ./build.sh            build out/OzoneUV
#   ./build.sh release    optimised, no asserts, vetted: release/OzoneUV plus
#                         LICENSE, notices and converters.ini
set -e
cd "$(dirname "$0")"

stb_missing=false
if [ "$(uname -s)" != "Darwin" ] && [ ! -f "${ODIN_ROOT:-$(odin root)}/vendor/stb/lib/stb_image_write.a" ]; then
	stb_missing=true
fi
if [ ! -f lib/xatlas.a ] || [ ! -f lib/ufbx.a ] || [ ! -f lib/ozone_image.a ] || $stb_missing; then
	sh ./build_deps.sh
fi

if [ "$1" = "release" ]; then
	mkdir -p release
	odin build . -out:release/OzoneUV -o:speed -disable-assert -vet
	cp LICENSE release/LICENSE.txt
	cp THIRD_PARTY_NOTICES.md release/THIRD_PARTY_NOTICES.md
	cp converters.ini release/converters.ini
	mkdir -p release/lang
	cp lang/*.po lang/ozoneuv.pot release/lang/
	echo "Built release/OzoneUV"
else
	mkdir -p out
	odin build . -out:out/OzoneUV -o:speed
	echo "Built out/OzoneUV"
fi
