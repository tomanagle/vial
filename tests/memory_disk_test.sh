#!/bin/bash
set -eu
. tests/memory_disk.sh
trap 'rm -rf "$disk_receipts"' EXIT
# No real disk utilities. Simulate a pre-existing path and a replacement
# mounted under the same name and device number.
memory_disk_path() { echo "$disk_receipts/mount"; }
hdiutil() {
  echo "$*" >>"$disk_receipts/actions"
  if [ "$1" = attach ]; then echo /dev/disk123; fi
}
diskutil() { return 0; }
memory_disk_identity() { echo "/dev/disk123 $uuid"; }
mkdir "$disk_receipts/mount"
if (make_memory_disk example 64); then exit 1; fi
remove_memory_disk example
test ! -e "$disk_receipts/actions"
echo "/dev/disk123 original" >"$disk_receipts/example"
uuid=replacement
if remove_memory_disk example; then exit 1; fi
test ! -e "$disk_receipts/actions"
uuid=original
remove_memory_disk example
remove_memory_disk example
test "$(cat "$disk_receipts/actions")" = "detach /dev/disk123"
rm -rf "$disk_receipts/mount"
diskutil() { return 1; }
if (make_memory_disk failed 64); then exit 1; fi
test ! -e "$disk_receipts/failed"
test "$(tail -1 "$disk_receipts/actions")" = "detach /dev/disk123"
echo 'ok: test disk collisions, identity, setup failure and repeated cleanup'
