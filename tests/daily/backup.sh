#!/bin/bash
LAB_DISK=8
. "$(dirname "$0")/lab.sh"
d run -d --name owner -v records:/data alpine:3.22 sh -c 'echo original >/data/value; chmod 640 /data/value; sleep 120'
if "$vial" backup "$lab/active"; then exit 1; fi
if "$vial" backup "$lab/hot" --volume records; then exit 1; fi
d rm -f owner
"$vial" backup "$lab/records" --volume records
"$vial" restore "$lab/records" --volume copy
if "$vial" restore "$lab/records" --volume copy; then exit 1; fi
verify() {
  d run --rm -v "$1:/data:ro" alpine:3.22 sh -ec 'test "$(cat /data/value)" = original; test "$(stat -c %a /data/value)" = 640'
}
verify copy
"$vial" stop
"$vial" backup "$lab/whole backup"
"$vial" restore "$lab/whole backup" --verify
mv "$lab/.vial" "$lab/first"
"$vial" restore "$lab/whole backup"
start_lab
verify records
"$vial" stop
printf broken >>"$lab/whole backup/data.img"
if "$vial" restore "$lab/whole backup" --replace; then exit 1; fi
start_lab
verify records
echo 'ok: cold VM and named volume restores, active writers and corrupt archives'
