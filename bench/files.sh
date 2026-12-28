#!/bin/bash
# Compares how fast containers use folders of the Mac with Vial and with OrbStack.
# Usage: bench/files.sh [ROUNDS]. Prints medians. The first part is single steps, the second is work on
# a project with 540 npm packages, which it downloads once for each.
# Like docker.sh, it needs `make all` and OrbStack, whose other containers are left alone.
set -euo pipefail
cd "$(dirname "$0")/.."
rounds=${1:-3}
image=node:24-alpine
[ "$(docker info --format '{{.Name}}')" = orbstack ] || { echo "Docker isn't OrbStack here" >&2; exit 1; }
orbstack=${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}')}
export VIAL_HOME="$PWD/build/bench-home"
export DOCKER_CONFIG="$PWD/build/bench-home/docker"
unset DOCKER_CONTEXT
# In memory, to spare the Mac's SSD.
. tests/memory_disk.sh
make_memory_disk vial-bench-files 4096
folder=/Volumes/vial-bench-files/w
had_image=$(docker -H "$orbstack" images -q $image)
cache=vial-bench-$$
finish() {
  docker -H "$orbstack" volume rm "$cache" >/dev/null 2>&1 || true
  docker -H "$ours" volume rm "$cache" >/dev/null 2>&1 || true
  [ -n "$had_image" ] || docker -H "$orbstack" rmi $image >/dev/null 2>&1 || true
  build/app/bin/vial stop >/dev/null
  remove_memory_disk vial-bench-files
}
trap finish EXIT
mkdir -p "$DOCKER_CONFIG/cli-plugins"
touch "$DOCKER_CONFIG/cli-plugins/docker-compose" "$DOCKER_CONFIG/cli-plugins/docker-buildx"
ours="unix://$VIAL_HOME/run/docker.sock"
build/app/bin/vial start >/dev/null
for host in "$ours" "$orbstack"; do docker -H "$host" pull -q $image >/dev/null; done

lib=build/sysroot/usr/lib/aarch64-linux-musl
clang --target=aarch64-linux-musl --sysroot=build/sysroot -isystem build/sysroot/usr/include -O2 -static \
  -fuse-ld=lld -B $lib -L $lib -o build/bench-files.linux bench/files.c

# New files each time, so that Linux has never seen them. The Mac has them all in memory.
fill() {
  rm -rf "$folder"
  mkdir -p "$folder"/tree/d{0,1,2,3,4,5,6,7,8,9}{0,1,2,3,4,5,6,7,8,9} "$folder/out"
  /usr/bin/python3 -I - "$folder" <<'P'
import os, sys
for d in range(100):
    for f in range(100):
        with open(f"{sys.argv[1]}/tree/d{d:02}/file-{f:02}.js", "wb") as o: o.write(b"y" * 4096)
with open(f"{sys.argv[1]}/big", "wb") as o:
    for _ in range(1024): o.write(os.urandom(65536) * 16)
P
}

npm='npm ci --prefer-offline --ignore-scripts --no-audit --no-fund --no-update-notifier --loglevel error --cache /cache'
in_project() { docker -H "$1" run --rm -v "$folder:/w" -v "$cache:/cache" -w /w $image sh -c "$2"; }

# npm keeps what it downloads in a volume.
download() {
  rm -rf "$folder"
  mkdir "$folder"
  cp bench/project.json "$folder/package.json"
  [ ! -e "$folder.lock" ] || cp "$folder.lock" "$folder/package-lock.json"
  in_project "$1" "${npm/npm ci/npm install} >/dev/null"
  cp "$folder/package-lock.json" "$folder.lock"
}

work() {
  rm -rf "$folder"
  mkdir "$folder"
  cp bench/project.json "$folder/package.json"
  cp "$folder.lock" "$folder/package-lock.json"
  in_project "$2" "
    t() { what=\$1; shift; a=\$(cut -d' ' -f1 /proc/uptime); \"\$@\" >/dev/null; b=\$(cut -d' ' -f1 /proc/uptime); echo \"\$what	\$(echo \$a \$b | awk '{ print (\$2 - \$1) * 1000 }')	ms\"; }
    t 'npm ci' $npm
    t 'find every file' find . -type f
    t 'read every file' tar -cf /dev/null node_modules
    t 'delete node_modules' rm -rf node_modules" | sed "s/^/$1	/" >>"$folder.txt"
}

measure() {
  fill
  docker -H "$2" run --rm -v "$folder:/w" -v "$PWD/build/bench-files.linux:/files:ro" $image \
    sh -c '/files visit /w && /files change /w/out' | sed "s/^/$1	/" >>"$folder.txt"
}

: >"$folder.txt"
for n in $(seq "$rounds"); do
  if ((n % 2)); then measure vial "$ours"; measure orbstack "$orbstack"; else measure orbstack "$orbstack"; measure vial "$ours"; fi
done
download "$ours"
download "$orbstack"
for n in $(seq "$rounds"); do
  if ((n % 2)); then work vial "$ours"; work orbstack "$orbstack"; else work orbstack "$orbstack"; work vial "$ours"; fi
done
/usr/bin/python3 -I - "$folder.txt" <<'P'
import statistics, sys
rows = {}
for line in open(sys.argv[1]):
    who, what, number, unit = line.rstrip("\n").split("\t")
    rows.setdefault((what, unit), {}).setdefault(who, []).append(float(number))
print(f"{'':<42}{'Vial':>10}{'OrbStack':>10}")
for (what, unit), found in rows.items():
    print(f"{what + ', ' + unit:<42}{statistics.median(found['vial']):>10.1f}{statistics.median(found['orbstack']):>10.1f}")
P
rm -f "$folder.txt" "$folder.lock"
