#!/bin/bash
# Times everyday `docker` commands with Vial and with OrbStack, taking turns, and prints the medians.
# Usage: bench/docker.sh [ROUNDS]. It needs `make all`, and OrbStack running with its other containers
# left alone. Vial gets a home folder of its own in build/bench-home.
set -euo pipefail
cd "$(dirname "$0")/.."
rounds=${1:-30}
image=alpine:3.20
[ "$(docker info --format '{{.Name}}')" = orbstack ] || { echo "Docker isn't OrbStack here" >&2; exit 1; }
orbstack=${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}')}

export VIAL_HOME="$PWD/build/bench-home"
export DOCKER_CONFIG="$PWD/build/bench-home/docker"
unset DOCKER_CONTEXT
vial=build/app/bin/vial
name=vial-bench-$$
had_image=$(docker -H "$orbstack" images -q $image)
finish() {
  docker -H "$orbstack" rm -f "$name" >/dev/null 2>&1
  [ -n "$had_image" ] || docker -H "$orbstack" rmi $image >/dev/null 2>&1
  $vial stop >/dev/null
}
trap finish EXIT

# Without the plugins, `vial start` downloads them.
mkdir -p "$DOCKER_CONFIG/cli-plugins"
touch "$DOCKER_CONFIG/cli-plugins/docker-compose" "$DOCKER_CONFIG/cli-plugins/docker-buildx"
$vial start >/dev/null
for host in "$orbstack" "unix://$VIAL_HOME/run/docker.sock"; do
  docker -H "$host" pull -q $image >/dev/null
  docker -H "$host" rm -f "$name" >/dev/null 2>&1 || true
  docker -H "$host" run -d --name "$name" $image sleep 1000 >/dev/null 2>&1
done

python3 - "$rounds" "$orbstack" "unix://$VIAL_HOME/run/docker.sock" $image "$name" $vial <<'PY'
import subprocess, sys, time
from statistics import median
rounds, orbstack, ours, image, name, vial = int(sys.argv[1]), *sys.argv[2:]

def ms(*command):
    start = time.perf_counter()
    subprocess.run(command, check=True, capture_output=True)
    return (time.perf_counter() - start) * 1000

tests = {
    "docker run --rm": ["run", "--rm", image, "true"],
    "the same without a network": ["run", "--rm", "--network", "none", image, "true"],
    "docker exec": ["exec", name, "true"],
    "docker version, for the time that the command itself takes": ["version"],
}
print(f"{'':60}{'Vial':>8}{'OrbStack':>10}")
for what, command in tests.items():
    times = {ours: [], orbstack: []}
    for _ in range(rounds):
        for host in times: times[host].append(ms("docker", "-H", host, *command))
    print(f"{what:60}{median(times[ours]):5.0f} ms{median(times[orbstack]):7.0f} ms")

times = []
for _ in range(5):
    subprocess.run([vial, "stop"], check=True, capture_output=True)
    times.append(ms(vial, "start") + ms("docker", "-H", ours, "run", "--rm", image, "true"))
print(f"{'vial start, and then docker run --rm':60}{median(times):5.0f} ms")
PY
