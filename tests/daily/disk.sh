#!/bin/bash
LAB_DISK=8
. "$(dirname "$0")/lab.sh"
d volume create --label com.docker.compose.project=tenant tenant-data
d run --name writer --label com.docker.compose.project=tenant -v tenant-data:/data alpine:3.22 sh -ec '
  echo durable >/data/marker
  dd if=/dev/urandom of=/data/junk bs=1M count=64
  sync
  rm /data/junk
  echo work >/work'
"$vial" disk | tee "$lab/use"
awk '$1=="tenant" && $2>0 && $3>0 {ok=1} END {exit !ok}' "$lab/use"
if "$vial" disk grow 16; then exit 1; fi
"$vial" stop
if "$vial" disk grow 4; then exit 1; fi
"$vial" disk grow 16
"$vial" disk reclaim
test "$(stat -f %z "$lab/.vial/data.img")" = 17179869184
unset LAB_DISK
start_lab
d run --rm -v tenant-data:/data alpine:3.22 sh -ec 'test "$(cat /data/marker)" = durable; df -k /data' | tee "$lab/df"
awk 'NR==2 && $2>12000000 {ok=1} END {exit !ok}' "$lab/df"
echo 'ok: project sizes, growth and reclaim preserve volume contents'
