#!/bin/bash
# Fill a disposable 1 GiB guest disk, never the normal sparse 1 TiB disk.
set -euo pipefail
cd "$(dirname "$0")/.."
vial="$PWD/build/app/bin/vial"
work=$(mktemp -d "$PWD/build/pressure.XXXXXX")
export HOME="$work" VIAL_DOMAINS=off
unset DOCKER_CONFIG DOCKER_HOST DOCKER_CONTEXT VIAL_HOME
cleanup() {
  if "$vial" stop >/dev/null 2>&1; then
    rm -rf "$work"
  else
    echo "Check the test VM before removing $work" >&2
    exit 1
  fi
}
trap cleanup EXIT
mkdir "$HOME/.vial"
mkdir -p "$HOME/.docker/cli-plugins"
touch "$HOME/.docker/cli-plugins"/docker-{compose,buildx}
cp -c build/empty.ext4 "$HOME/.vial/data.img"
test "$(stat -f %z "$HOME/.vial/data.img")" = 1073741824
d() { docker --context vial "$@"; }
"$vial" start
test "$(d context inspect vial --format '{{.Endpoints.docker.Host}}')" = "unix://$HOME/.vial/run/docker.sock"
d run --rm -v records:/data alpine:3.22 sh -ec '
  echo before >/data/before
  sync
  # Bound the write even if the volume is unexpectedly on a larger filesystem.
  if result=$(dd if=/dev/zero of=/data/full bs=1M count=1025 conv=fsync 2>&1); then
    echo "The guest never ran out of disk space" >&2
    exit 1
  fi
  rm /data/full
  echo "$result" | grep "No space left on device"
  test "$(cat /data/before)" = before
  echo after >/data/after
  sync
'
"$vial" stop
"$vial" start
test "$(d run --rm -v records:/data:ro alpine:3.22 cat /data/before /data/after)" = "$(printf 'before\nafter')"
echo "ok: both files survived a full guest disk and a restart"
