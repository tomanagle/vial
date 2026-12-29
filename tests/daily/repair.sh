#!/bin/bash
. "$(dirname "$0")/small-disk.sh"
d run --rm -v kept:/data alpine:3.22 sh -c 'echo original >/data/marker'
"$vial" stop
disk=$lab/.vial/data.img
"$vial" backup "$lab/before"
"$vial" repair --fix-filesystem
debugfs=/opt/homebrew/opt/e2fsprogs/sbin/debugfs
"$debugfs" -w -R "mkdir /layers/abandoned" "$disk"
before=$(shasum -a 256 "$disk")
"$vial" repair | grep 'Potential orphan layer abandoned'
test "$before" = "$(shasum -a 256 "$disk")"
"$debugfs" -w -R 'rm /volumes/kept/volume.json' "$disk"
if "$vial" repair >"$lab/report"; then exit 1; fi
grep 'Invalid /volumes/kept' "$lab/report"
"$vial" repair --recover "$lab/before"
"$vial" repair
start_lab
test "$(d run --rm -v kept:/data alpine:3.22 cat /data/marker)" = original
echo 'ok: offline read-only inspection, orphan detection and recovery'
