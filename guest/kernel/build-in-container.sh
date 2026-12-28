#!/bin/bash
# Runs inside the build container. Expects:
#   /in    guest/kernel, read-only
#   /dl    the verified source archive
#   /src   a volume that keeps the unpacked source
#   /obj   a folder in memory. A build writes about 10 GB, which would wear down the Mac's SSD
#   /out   where Image and config go
set -euo pipefail
version=$1
jobs=$2
tree=/src/linux-$version

if [ ! -f "$tree/.vial-unpacked" ]; then
  rm -rf "$tree"
  tar -xJf "/dl/linux-$version.tar.xz" -C /src
  touch "$tree/.vial-unpacked"
fi
cd "$tree"

# With other patches than last time, all files that a patch ever changed start anew. Taking the old patches
# back would fail after a build that stopped halfway.
if ! diff -rN /in/patches .vial-patches >/dev/null; then
  touch .vial-touched
  # The first time there are no old ones, which mustn't end this script.
  { cat .vial-patches/*.patch /in/patches/*.patch 2>/dev/null || true; } | sed -n 's|^+++ b/||p' | sort -u - .vial-touched -o .vial-touched
  rm -rf .vial-patches
  xargs rm -f < .vial-touched
  # It complains about files that only the patches have.
  sed "s|^|linux-$version/|" .vial-touched | tar -xJf "/dl/linux-$version.tar.xz" -C /src -T - 2>/dev/null || true
  for new in /in/patches/*.patch; do patch -s -p1 < "$new"; done
  cp -r /in/patches .vial-patches
fi

export ARCH=arm64 KBUILD_BUILD_USER=vial KBUILD_BUILD_HOST=vial
export KBUILD_BUILD_TIMESTAMP="1970-01-01"
export KBUILD_OUTPUT=/obj TMPDIR=/obj
# Files of a build in here would get in the way.
[ ! -e .config ] || KBUILD_OUTPUT='' make -s mrproper
KCONFIG_ALLCONFIG=/in/vial.config make -s allnoconfig

# Kconfig drops an option without a word when a dependency is missing.
missing=0
while IFS= read -r want; do
  case "$want" in CONFIG_*=*) ;; *) continue ;; esac
  if ! grep -qxF "$want" /obj/.config; then
    echo "not in the final config: $want" >&2
    missing=1
  fi
done < /in/vial.config
[ "$missing" = 0 ] || exit 1
[ "${CONFIG_ONLY:-}" != 1 ] || { echo "config ok"; exit 0; }

make -s -j"$jobs" Image
cp /obj/arch/arm64/boot/Image /out/Image
cp /obj/.config /out/config
