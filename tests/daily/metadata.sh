#!/bin/bash
. "$(dirname "$0")/small-disk.sh"
d create --name original alpine:3.22 true
d network create spare
d run -d --name writer -v records:/data alpine:3.22 sleep 120
d exec writer sh -ec '
  sync
  dd if=/dev/zero of=/data/pad bs=1M count=1025 conv=fsync 2>&1 | grep "No space left"
  dd if=/dev/zero of=/data/pad2 bs=4096 count=4096 conv=fsync 2>&1 | grep "No space left"'
refused() {
  if d "$@" >"$lab/error" 2>&1; then echo "Unexpected success: $*"; exit 1; fi
  grep -i 'could not write to the disk' "$lab/error"
}
refused rename original renamed
refused network create phantomnet
refused update --memory 128m --memory-swap 256m original
refused network connect spare original
unchanged() {
  test "$(d inspect original -f '{{.HostConfig.Memory}} {{len .NetworkSettings.Networks}}')" = '0 1'
  if d inspect renamed >/dev/null 2>&1 || d network inspect phantomnet >/dev/null 2>&1; then exit 1; fi
}
unchanged
d exec writer sh -c 'rm /data/pad /data/pad2; sync'
d rm -f writer
"$vial" stop
start_lab
unchanged
d rename original renamed
d network create phantomnet
d network connect phantomnet renamed
d update --memory 128m --memory-swap 256m renamed
test "$(d inspect renamed -f '{{.HostConfig.Memory}} {{len .NetworkSettings.Networks}}')" = '134217728 2'
echo 'ok: failed metadata writes leave state unchanged and retries succeed'
