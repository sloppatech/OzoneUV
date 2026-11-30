#!/usr/bin/env sh
# Builds the C/C++ dependencies as static libraries for Linux and macOS
# (lib/xatlas.a, lib/ufbx.a, lib/ozone_image.a), from the sources in
# third_party/ and native/. The Windows equivalent is build_deps.bat; the .a
# files are not kept in the repository, so run this once before build.sh.
#
# Needs a C and C++ compiler (cc / c++, or CC / CXX) and ar.
# On Linux it also builds Odin's vendor:stb libraries if they are missing
# (Odin ships them for Windows and macOS only); that writes into the Odin
# installation (vendor/stb/lib).
set -e
cd "$(dirname "$0")"

CC=${CC:-cc}
CXX=${CXX:-c++}
AR=${AR:-ar}
CFLAGS=${CFLAGS:--O2 -fPIC -DNDEBUG}

mkdir -p lib
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

$CXX $CFLAGS -std=c++17 -DXATLAS_C_API=1 -c third_party/xatlas/source/xatlas/xatlas.cpp -o "$tmp/xatlas.o"
rm -f lib/xatlas.a
$AR rcs lib/xatlas.a "$tmp/xatlas.o"
echo "Built lib/xatlas.a"

# FBX: ufbx (MIT) plus OzoneUV's small C shim (native/ozone_fbx.c).
$CC $CFLAGS -c third_party/ufbx/ufbx.c -o "$tmp/ufbx.o"
$CC $CFLAGS -c native/ozone_fbx.c -o "$tmp/ozone_fbx.o"
rm -f lib/ufbx.a
$AR rcs lib/ufbx.a "$tmp/ufbx.o" "$tmp/ozone_fbx.o"
echo "Built lib/ufbx.a"

# Images: a private copy of stb_image (third_party/stb) behind native/ozone_image.c.
$CC $CFLAGS -c native/ozone_image.c -o "$tmp/ozone_image.o"
rm -f lib/ozone_image.a
$AR rcs lib/ozone_image.a "$tmp/ozone_image.o"
echo "Built lib/ozone_image.a"

if [ "$(uname -s)" != "Darwin" ]; then
	odin_root=${ODIN_ROOT:-$(odin root)}
	if [ ! -f "$odin_root/vendor/stb/lib/stb_image_write.a" ]; then
		echo "Building Odin's vendor:stb libraries in $odin_root/vendor/stb/lib"
		sh "$odin_root/vendor/stb/src/build_stb.sh" unix
	fi
fi
