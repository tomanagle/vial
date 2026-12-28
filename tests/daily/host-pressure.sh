#!/bin/bash
# The backing APFS volume fills up before the guest. A private RAM disk
# bounds the failure even if disk space on the developer's Mac is scarce.
LAB_DISK=8
. "$(dirname "$0")/lab.sh"
. tests/memory_disk.sh
"$vial" stop
volume="vial-limit-$$"
mount="/Volumes/$volume"
test ! -e "$mount"
make_memory_disk "$volume" 1536
host_cleanup() {
  local result=$?
  trap - EXIT
  if "$vial" stop; then
    remove_memory_disk "$volume"
    rm -rf "$lab"
  else
    echo "Inspect $mount and $lab before cleanup" >&2
    exit 1
  fi
  exit "$result"
}
trap host_cleanup EXIT
mv "$lab/.vial" "$lab/unused"
ln -s "$mount" "$lab/.vial"
test "$(stat -f %d "$mount")" != "$(stat -f %d "$lab")"
cp -c "$lab/unused/data.img" "$mount/data.img"
start_lab
d run --rm -v important:/data alpine:3.22 sh -ec 'echo acknowledged >/data/first; sync'
d run -d --name writer -v important:/data alpine:3.22 sleep 600
# Keep some room for the guest to recover after the failed write.
dd if=/dev/zero of="$mount/reserve" bs=1m count=256 2>/dev/null
if dd if=/dev/zero of="$mount/pad" bs=1m count=1536 2>"$lab/fill"; then exit 1; fi
grep -i 'no space left' "$lab/fill"
if d exec writer sh -c 'dd if=/dev/urandom of=/data/partial bs=1M count=96 conv=fsync' >"$lab/write" 2>&1; then
  echo "Guest unexpectedly reported a successful flush" >&2
  exit 1
fi
cat "$lab/write"
rm "$mount/reserve" "$mount/pad"
"$vial" stop
start_lab
d run --rm -v important:/data alpine:3.22 sh -ec '
  test "$(cat /data/first)" = acknowledged
  echo recovered >/data/second; sync'
"$vial" stop
start_lab
test "$(d run --rm -v important:/data alpine:3.22 cat /data/second)" = recovered
echo "ok: acknowledged data survived a full backing volume"
