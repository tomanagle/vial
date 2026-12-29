#!/bin/bash
LAB_DISK=8
. "$(dirname "$0")/lab.sh"
d run --rm -v records:/data alpine:3.22 sh -c 'echo kept >/data/marker'
"$vial" stop
state=$lab/.vial
test "$(cat "$state/storage-version")" = 1
echo 999 >"$state/storage-version"
if "$vial" start; then exit 1; fi
rm "$state/storage-version"
# A failed boot must restore the old bytes. Use a private broken service.
cp -cR build/app "$lab/broken"
rm "$lab/broken/libexec/viald"
cp /usr/bin/false "$lab/broken/libexec/viald"
before=$(stat -f %i "$state/data.img")
if "$lab/broken/bin/vial" start; then exit 1; fi
test ! -e "$state/upgrade-pending"
test ! -e "$state/storage-version"
test "$before" != "$(stat -f %i "$state/data.img")"
test -f "$state"/failed-*.img
start_lab
test -f "$state"/pre-upgrade-*.img
test "$(cat "$state/storage-version")" = 1
test "$(d run --rm -v records:/data:ro alpine:3.22 cat /data/marker)" = kept
"$vial" stop
start_lab
test "$(find "$state" -name 'pre-upgrade-*.img' | wc -l)" -eq 1
echo 'ok: unsupported formats refused, failed upgrades rolled back, successful migration runs once'
