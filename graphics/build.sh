#!/bin/bash
# Builds the programs that have the Mac's graphics chip do what containers ask, into build/graphics.
#
# virglrenderer takes the commands of Mesa's driver "Venus" and gives them to a Vulkan driver, which on the Mac is
# MoltenVK. Everything has a fixed version: git compares commits with their hashes, and the rest is compared here.
set -euo pipefail
cd "$(dirname "$0")/.."

VIRGL=https://gitlab.freedesktop.org/virgl/virglrenderer.git
VIRGL_COMMIT=605ec0aa315efe8d703a391f81de7b627c7bf986
VENUS=https://gitlab.freedesktop.org/virgl/venus-protocol.git
VENUS_COMMIT=ca19b6358d7cc491bc3e4de76f04c6700876a8fa # v1.1.3, which virglrenderer asks for
MOLTENVK=https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-macos.tar
MOLTENVK_SHA256=f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e
CEREAL_LICENCE=https://raw.githubusercontent.com/USCiLab/cereal/a56bad8bbb770ee266e930c95d37fff2a5be7fea/LICENSE

HERE=$PWD/graphics
OUT=$PWD/build/graphics
WORK=$OUT/work
# The oldest macOS that Vial runs on. Functions that came later count as missing.
export MACOSX_DEPLOYMENT_TARGET=15.0

rm -rf "$PWD/build/graphics"
mkdir -p "$WORK"

fetch() { # URL COMMIT FOLDER
    git init --quiet "$3"
    git -C "$3" fetch --quiet --depth 1 "$1" "$2"
    git -C "$3" -c advice.detachedHead=false checkout --quiet "$2"
}
fetch "$VIRGL" "$VIRGL_COMMIT" "$WORK/virgl"
fetch "$VENUS" "$VENUS_COMMIT" "$WORK/virgl/subprojects/venus-protocol-1.1.3"
for patch in "$HERE"/patches/*.patch; do git -C "$WORK/virgl" apply "$patch"; done

curl -fsSL --output "$WORK/moltenvk.tar" "$MOLTENVK"
echo "$MOLTENVK_SHA256  $WORK/moltenvk.tar" | shasum -a 256 --check --quiet
mkdir "$WORK/moltenvk"
tar xf "$WORK/moltenvk.tar" -C "$WORK/moltenvk"

/usr/bin/python3 -m venv "$WORK/python"
"$WORK/python/bin/pip" install --quiet --disable-pip-version-check --only-binary :all: --require-hashes -r "$HERE/requirements.txt"
export PATH=$WORK/python/bin:$PATH

meson setup "$WORK/made" "$WORK/virgl" --buildtype=release --wrap-mode=nodownload --default-library=static \
    -Dvenus=true -Dvrend=false -Drender-server-worker=process -Dtests=false \
    -Dc_args=-Werror=unguarded-availability-new > "$WORK/setup.log" || { cat "$WORK/setup.log"; exit 1; }
ninja -C "$WORK/made" server/virgl_render_server src/libvirgl.a > "$WORK/make.log" || { cat "$WORK/make.log"; exit 1; }

cc -o "$WORK/check" "$HERE/check.c" -I"$WORK/virgl/server" -I"$WORK/virgl/src" -I"$WORK/made/src"
cc -o "$WORK/abilities" "$HERE/abilities.c" "$WORK/made/src/libvirgl.a" "$WORK"/made/src/mesa/*.a -framework Metal -framework Foundation
"$WORK/abilities" "$OUT/abilities"
strip -x -o "$OUT/virgl_render_server" "$WORK/made/server/virgl_render_server"
lipo -thin arm64 -output "$OUT/libMoltenVK.dylib" "$(find "$WORK/moltenvk" -path '*dylib/macOS/libMoltenVK.dylib')"

{
    echo "Containers use the Mac's graphics chip through these."
    printf '\n\nvirglrenderer, with parts of Mesa, and the Venus protocol\nhttps://gitlab.freedesktop.org/virgl\n\n'
    cat "$WORK/virgl/COPYING"
    printf '\n\nMoltenVK, with SPIRV-Cross and the Vulkan headers, which have the same licence\nhttps://github.com/KhronosGroup/MoltenVK\n\n'
    cat "$(find "$WORK/moltenvk" -name LICENSE | head -1)"
    printf '\n\ncereal, which is in MoltenVK\nhttps://github.com/USCiLab/cereal\n\n'
    curl -fsSL "$CEREAL_LICENCE"
} > "$OUT/graphics-licences.txt"
rm -rf "$PWD/build/graphics/work"
