#!/bin/bash
LAB_DISK=8 LAB_MB=2048 LAB_CPUS=2
. "$(dirname "$0")/lab.sh"
. tests/test_vm.sh
test "$(stat -f %z "$lab/.vial/data.img")" = 8589934592
"$vial" status | grep '8 GiB capacity'
test "$(d info --format '{{.NCPU}}')" = 2
test "$(d info --format '{{.MemTotal}}')" -le 2147483648
d run -d --name sentinel -p 127.0.0.1::8080 alpine:3.22 sleep 900
port=$(d port sentinel 8080)
if d run --rm -p "$port:80" alpine:3.22 true >"$lab/port" 2>&1; then exit 1; fi
grep 'already allocated.*127.0.0.1::80' "$lab/port"
# The memory hog must be killed in its own cgroup.
result=0
d run --name hog --memory=64m --pids-limit=16 --cpus=.25 alpine:3.22 \
  sh -ec 'head -c 134217728 /dev/zero | tr "\000" x | awk "{print length}"' || result=$?
test "$result" -ne 0
test "$(d inspect hog --format '{{.State.OOMKilled}}')" = true
d exec sentinel true
d rm -f hog sentinel
pid=$(test_vm_pid)
echo 'FROM alpine:3.22
RUN dd if=/dev/zero of=/large bs=1M count=256
RUN rm /large' | d build -t local/pressure -
d rmi local/pressure
d builder prune -af
d system df
echo 'Idle RSS in KiB and CPU percent after build and prune'
for i in {1..5}; do sleep 2; ps -p "$pid" -o rss=,%cpu=; done
d volume create keep
d run --rm -v keep:/data alpine:3.22 sh -c 'echo kept >/data/x'
"$vial" stop
if "$vial" start --disk 32 >"$lab/error" 2>&1; then exit 1; fi
grep 'Omit --disk' "$lab/error"
start_lab
test "$(d run --rm -v keep:/data alpine:3.22 cat /data/x)" = kept
