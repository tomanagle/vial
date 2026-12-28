#!/bin/bash
# Compares how fast programs for Intel CPUs run with Vial and with OrbStack, which has Apple's Rosetta.
# Usage: bench/intel.sh [ROUNDS]. Prints medians in milliseconds, and in the last column those of the same programs
# for ARM with Vial. Vial's disk is in memory, but OrbStack has to write about 500 MB once.
# Like docker.sh, it needs `make all` and OrbStack, whose other containers are left alone.
set -euo pipefail
cd "$(dirname "$0")/.."
rounds=${1:-5}
image=vial-bench-intel
[ "$(docker info --format '{{.Name}}')" = orbstack ] || { echo "Docker isn't OrbStack here" >&2; exit 1; }
orbstack=${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}')}
. tests/memory_disk.sh
make_memory_disk vial-bench 8192
export VIAL_HOME=/Volumes/vial-bench/home
export DOCKER_CONFIG="$VIAL_HOME/docker"
unset DOCKER_CONTEXT
finish() {
  build/app/bin/vial stop >/dev/null || true
  remove_memory_disk vial-bench
}
trap finish EXIT
mkdir -p "$DOCKER_CONFIG/cli-plugins"
touch "$DOCKER_CONFIG/cli-plugins/docker-compose"
ln -sf "$HOME/.docker/cli-plugins/docker-buildx" "$DOCKER_CONFIG/cli-plugins/docker-buildx"
ours="unix://$VIAL_HOME/run/docker.sock"
build/app/bin/vial start >/dev/null

make_image() { docker -H "$1" build -q --platform "linux/$2" -t "$image:$2" bench/intel >/dev/null; }
make_image "$ours" amd64
make_image "$ours" arm64
make_image "$orbstack" amd64

work() { docker -H "$1" run --rm --tmpfs /tmp "$image:$2" bash /b/work.sh 2>/dev/null | sed "s/^/$3	/"; }
out=$(mktemp)
{
  # Vial keeps translations of what was needed twice. The first starts take as long as without them.
  for _ in 1 2 3; do work "$ours" amd64 warm-up; sleep 5; done
  for _ in $(seq "$rounds"); do
    work "$ours" amd64 vial
    work "$orbstack" amd64 orbstack
    work "$ours" arm64 arm
  done
} >"$out"
/usr/bin/python3 -I - "$out" <<'P'
import statistics, sys
times = {}
for line in open(sys.argv[1]):
    who, what, ms = line.rstrip("\n").split("\t")
    times.setdefault(what, {}).setdefault(who, []).append(float(ms or "nan"))
print(f"{'':34}{'Vial':>10}{'OrbStack':>10}{'ARM':>10}")
for what, by in times.items():
    vial, orbstack, arm = (statistics.median(by.get(who, [float("nan")])) for who in ("vial", "orbstack", "arm"))
    digits = 2 if vial < 100 else 0
    print(f"{what:34}{vial:10.{digits}f}{orbstack:10.{digits}f}{arm:10.{digits}f}")
P
rm -f "$out"
