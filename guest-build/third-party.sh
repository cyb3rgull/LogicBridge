#!/bin/bash
# Static x86_64 macOS archives for Onyx2D and CoreText. third-party.sh <work folder>
# The commits are those of 2026-12-29. The versions in the first builds of LogicBridge were not written down.
set -e
H=$(cd "$(dirname "$0")" && pwd); chmod +x "$H"/zig/z* 2>/dev/null || true   # (some archives lose the executable bit)
mkdir -p "$1/3p" "$1/3p-src"; W=$(cd "$1" && pwd); S=$W/3p-src; I=$W/3p
fetch() { [ -d $S/$1/.git ] && return 0; mkdir -p $S/$1; cd $S/$1; git init -q; git fetch -q --depth 1 https://github.com/$2 $3; git checkout -q FETCH_HEAD; }
fetch zlib madler/zlib 3a4e51569cbdf19726935cd308e69d395d051935
fetch libpng pnggroup/libpng cd08bc1a156bbea2a981977936c7405d985a06f6
fetch libjpeg-turbo libjpeg-turbo/libjpeg-turbo cb174f89ec215767994bcb1803853610bee8168c
fetch libtiff libsdl-org/libtiff 986c92da0e73ba8752ce211293f264796358e061
fetch freetype freetype/freetype VER-2-13-3
fetch libexpat libexpat/libexpat fcdb953df4be9088f9e07ed513364329639e2a06
fetch giflib mirrorer/giflib fa37672085ce4b3d62c51627ab3c8cf2dda8009a
fetch fontconfig fontconfig/fontconfig 2.15.0
CM="cmake -G Ninja -DCMAKE_TOOLCHAIN_FILE=$H/zig/darwin.cmake -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$I -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON"
one() { n=$1; shift; rm -rf $S/out-$n; mkdir -p $S/out-$n; cd $S/out-$n
  $CM "$@" > cfg.log 2>&1 || { echo "configuring failed: $n"; tail -20 cfg.log; exit 1; }
  ninja install > build.log 2>&1 || { echo "build failed: $n"; grep -m10 error build.log; exit 1; }; echo "built  $n"; }
one zlib $S/zlib -DZLIB_BUILD_EXAMPLES=OFF -DZLIB_BUILD_TESTING=OFF -DZLIB_BUILD_SHARED=OFF
one png $S/libpng -DPNG_SHARED=OFF -DPNG_TESTS=OFF -DPNG_TOOLS=OFF -DPNG_FRAMEWORK=OFF -DZLIB_ROOT=$I
one jpeg $S/libjpeg-turbo -DENABLE_SHARED=OFF -DWITH_SIMD=OFF -DWITH_TURBOJPEG=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF
one tiff $S/libtiff -Dtiff-tools=OFF -Dtiff-tests=OFF -Dtiff-contrib=OFF -Dtiff-docs=OFF -Dzlib=ON -Djpeg=ON -Dwebp=OFF -Dzstd=OFF -Dlzma=OFF -Djbig=OFF -Dlerc=OFF -Dlibdeflate=OFF -DZLIB_ROOT=$I -DJPEG_INCLUDE_DIR=$I/include -DJPEG_LIBRARY=$I/lib/libjpeg.a
one freetype $S/freetype -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BROTLI=ON -DFT_DISABLE_PNG=OFF -DFT_REQUIRE_ZLIB=ON -DZLIB_ROOT=$I -DPNG_PNG_INCLUDE_DIR=$I/include -DPNG_LIBRARY=$I/lib/libpng.a
one expat $S/libexpat/expat -DEXPAT_BUILD_TOOLS=OFF -DEXPAT_BUILD_EXAMPLES=OFF -DEXPAT_BUILD_TESTS=OFF -DEXPAT_BUILD_DOCS=OFF -DEXPAT_SHARED_LIBS=OFF
# giflib has no CMake files
mkdir -p $S/out-gif; cd $S/giflib/lib
for f in dgif_lib egif_lib gif_err gif_hash gifalloc openbsd-reallocarray quantize; do [ -f $f.c ] && $H/zig/zcc -O2 -w -I. -c $f.c -o $S/out-gif/$f.o; done
rm -f $I/lib/libgif.a; $H/zig/zar rcs $I/lib/libgif.a $S/out-gif/*.o; cp gif_lib.h $I/include/; echo "built  gif"
echo "fontconfig: only its header is needed, the library is not built"
