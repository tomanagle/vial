#!/bin/bash
# Compares how fast containers reach the Mac, the Mac reaches containers, and containers reach each
# other, with Vial and with OrbStack. Usage: bench/network.sh [SECONDS FOR EACH TEST].
# Like docker.sh, it needs `make all` and OrbStack, whose other containers are left alone.
set -euo pipefail
cd "$(dirname "$0")/.."
seconds=${1:-2}
image=python:3.14-alpine
[ "$(docker info --format '{{.Name}}')" = orbstack ] || { echo "Docker isn't OrbStack here" >&2; exit 1; }
orbstack=${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}')}
export VIAL_HOME="$PWD/build/bench-home"
export DOCKER_CONFIG="$PWD/build/bench-home/docker"
unset DOCKER_CONTEXT
name=vial-bench-$$
had_image=$(docker -H "$orbstack" images -q $image)
finish() {
  docker -H "$orbstack" rm -f "$name" >/dev/null 2>&1 || true
  docker -H "$orbstack" network rm "$name" >/dev/null 2>&1 || true
  [ -n "$had_image" ] || docker -H "$orbstack" rmi $image >/dev/null 2>&1 || true
  build/app/bin/vial stop >/dev/null
  [ -z "${server:-}" ] || kill "$server" 2>/dev/null || true
}
trap finish EXIT
mkdir -p "$DOCKER_CONFIG/cli-plugins"
touch "$DOCKER_CONFIG/cli-plugins/docker-compose" "$DOCKER_CONFIG/cli-plugins/docker-buildx"
build/app/bin/vial start >/dev/null
ours="unix://$VIAL_HOME/run/docker.sock"
script=$(cat bench/network.py)
/usr/bin/python3 bench/network.py serve 18190 >/dev/null & server=$!

printf '%-52s%10s%10s\n' "" Vial OrbStack
port=18191
for host in "$ours" "$orbstack"; do
  docker -H "$host" pull -q $image >/dev/null
  docker -H "$host" rm -f "$name" >/dev/null 2>&1 || true
  docker -H "$host" network rm "$name" >/dev/null 2>&1 || true
  docker -H "$host" network create "$name" >/dev/null
  docker -H "$host" run -d --name "$name" --network "$name" -p $port:9000 $image python -u -c "$script" serve 9000 >/dev/null
  until docker -H "$host" logs "$name" 2>/dev/null | grep -q ready; do sleep 0.1; done
  out="$VIAL_HOME/network-$port.txt"
  : >"$out"
  for what in send receive round connect; do
    /usr/bin/python3 bench/network.py ask 127.0.0.1 $port $what "$seconds" >>"$out"
  done
  for to in "host.docker.internal 18190" "$name 9000"; do
    for what in send receive round connect; do
      # shellcheck disable=SC2086
      docker -H "$host" run --rm --network "$name" $image python -c "$script" ask $to $what "$seconds" >>"$out"
    done
  done
  docker -H "$host" rm -f "$name" >/dev/null
  docker -H "$host" network rm "$name" >/dev/null
  port=$((port + 1))
done
paste "$VIAL_HOME/network-18191.txt" "$VIAL_HOME/network-18192.txt" | {
  for way in "from the Mac to a published port" "from a container to the Mac" "from a container to another"; do
    for what in "sending, Gbit/s" "receiving, Gbit/s" "round trips a second" "connections a second"; do
      read -r a b
      printf '%-52s%10s%10s\n' "$way: $what" "$a" "$b"
    done
  done
}
