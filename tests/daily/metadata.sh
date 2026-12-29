#!/bin/bash
. "$(dirname "$0")/small-disk.sh"
d create --name original alpine:3.22 true
d network create spare
d run --name source alpine:3.22 sh -c 'echo new >/value'
d commit source local/other:v1
d rm source
d tag alpine:3.22 local/owner:v1
d run -d --name live --pids-limit 128 --cpus .5 alpine:3.22 sleep 180
check_limits() {
  test "$(d inspect live -f '{{.HostConfig.PidsLimit}}')" = "$1"
  test "$(d exec live cat /sys/fs/cgroup/pids.max)" = "$1"
  test "$(d exec live cat /sys/fs/cgroup/cpu.max)" = "$2 100000"
}
check_limits 128 50000
d run -d --name writer -v records:/data alpine:3.22 sleep 120
d exec writer sh -ec '
  sync
  dd if=/dev/zero of=/data/pad bs=1M count=1025 conv=fsync 2>&1 | grep "No space left"
  dd if=/dev/zero of=/data/pad2 bs=4096 count=4096 conv=fsync 2>&1 | grep "No space left"'
refused() {
  if d "$@" >"$lab/error" 2>&1; then echo "Unexpected success: $*"; exit 1; fi
  grep -i 'could not write to the disk' "$lab/error"
}
# Record only actions that the requests below could publish. Include the
# setup events so a broken history endpoint cannot pass this check.
history() {
  d events --since 10m --until "$(($(date +%s)+1))" --format '{{.Type}} {{.Action}} {{.Actor.ID}}' |
    grep -E '^(image tag|container (rename|update)|network (create|connect)) '
}
history >"$lab/events-before"
refused tag alpine:3.22 local/phantom:latest
refused tag local/other:v1 local/owner:v1
refused rename original renamed
refused network create phantomnet
refused update --memory 128m --memory-swap 256m original
refused network connect spare original
refused update --pids-limit 256 --cpus .75 live
check_limits 128 50000
history >"$lab/events-after"
diff -u "$lab/events-before" "$lab/events-after"
unchanged() {
  if d image inspect local/phantom:latest >/dev/null 2>&1; then exit 1; fi
  test "$(d image inspect local/owner:v1 -f '{{.Id}}')" = "$(d image inspect alpine:3.22 -f '{{.Id}}')"
  test "$(d inspect original -f '{{.HostConfig.Memory}} {{len .NetworkSettings.Networks}}')" = '0 1'
  if d inspect renamed >/dev/null 2>&1 || d network inspect phantomnet >/dev/null 2>&1; then exit 1; fi
}
unchanged
d exec writer sh -c 'rm /data/pad /data/pad2; sync'
d rm -f writer
d update --pids-limit 256 --cpus .75 live
check_limits 256 75000
d rm -f live
"$vial" stop
start_lab
unchanged
d tag local/other:v1 local/owner:v1
d tag alpine:3.22 local/phantom:latest
"$vial" stop
start_lab
test "$(d run --rm --pull never local/owner:v1 cat /value)" = new
test "$(d image ls --format '{{.Repository}}:{{.Tag}}' | grep -cx 'local/owner:v1')" = 1
d rename original renamed
d network create phantomnet
d network connect phantomnet renamed
d update --memory 128m --memory-swap 256m renamed
test "$(d inspect renamed -f '{{.HostConfig.Memory}} {{len .NetworkSettings.Networks}}')" = '134217728 2'
echo 'ok: failed metadata writes leave state unchanged and retries succeed'
