#!/bin/bash
# Times `docker build` with Vial and with OrbStack, taking turns, and prints the medians.
# Usage: bench/build.sh [ROUNDS]. It needs `make all`, and OrbStack running. Vial gets a home folder of its
# own in build/bench-home. At the end, OrbStack forgets everything it built in the meantime, so don't build
# anything else with it while this runs.
set -euo pipefail
cd "$(dirname "$0")/.."
rounds=${1:-7}
[ "$(docker info --format '{{.Name}}')" = orbstack ] || { echo "Docker isn't OrbStack here" >&2; exit 1; }
orbstack=${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}')}
buildx="$HOME/.docker/cli-plugins/docker-buildx"

export VIAL_HOME="$PWD/build/bench-home"
export DOCKER_CONFIG="$PWD/build/bench-home/docker"
unset DOCKER_CONTEXT
vial=build/app/bin/vial
work=$(mktemp -d)
trap 'rm -rf "$work"; $vial stop >/dev/null' EXIT

mkdir -p "$DOCKER_CONFIG/cli-plugins"
touch "$DOCKER_CONFIG/cli-plugins/docker-compose"
ln -sf "$buildx" "$DOCKER_CONFIG/cli-plugins/docker-buildx"
$vial start >/dev/null

python3 - "$rounds" "$orbstack" "unix://$VIAL_HOME/run/docker.sock" "$work" <<'PY'
import os, subprocess, sys, time
from statistics import median
rounds, orbstack, ours, work = int(sys.argv[1]), *sys.argv[2:]
image, tag = "alpine:3.22", "vial-bench-build"

def docker(host, *command):
    return subprocess.run(["docker", "-H", host, *command], check=True, capture_output=True, text=True).stdout

def write(path, content):
    os.makedirs(os.path.dirname(f"{work}/{path}"), exist_ok=True)
    with open(f"{work}/{path}", "wb") as f: f.write(content)

def build(host, folder, *more):
    start = time.perf_counter()
    docker(host, "build", "-q", "-t", tag, *more, f"{work}/{folder}")
    return time.perf_counter() - start

def remembered():
    lines = docker(orbstack, "buildx", "du").splitlines()[1:]
    return {line.split()[0].rstrip("*") for line in lines if len(line.split()) > 2}

write("small/Dockerfile", f"FROM {image}\nCOPY a /a\nRUN echo hi > /hi\nRUN cat /a > /b\n".encode())
write("big/Dockerfile", f"FROM {image}\nCOPY . /big\n".encode())
write("big/one", os.urandom(500_000_000))
for n in range(3000): write(f"big/many/{n}", b"x" * n)

before = remembered()
for host in (ours, orbstack): docker(host, "pull", "-q", image)
print(f"{'':44}{'Vial':>9}{'OrbStack':>10}")
def compare(what, times, how):
    all = {ours: [], orbstack: []}
    for n in range(times + 1):
        for host in all:
            took = how(host, n)
            # The first one starts BuildKit.
            if n > 0: all[host].append(took)
    print(f"{what:44}{median(all[ours]):7.2f} s{median(all[orbstack]):8.2f} s", flush=True)

def edited(host, n):
    write("small/a", f"{time.time()}".encode())
    return build(host, "small")
def big(host, n):
    write("big/changed", f"{time.time()}".encode())
    return build(host, "big")
compare("a small build after a change", rounds, edited)
compare("the same without a change", rounds, lambda host, n: build(host, "small"))
compare("500 MB in 3,000 files, one of them changed", 3, big)

docker(orbstack, "rmi", tag)
for _ in range(4):
    for name in remembered() - before: docker(orbstack, "buildx", "prune", "-af", "--filter", f"id={name}")
print(f"left behind in OrbStack's build cache: {len(remembered() - before)}")
PY
