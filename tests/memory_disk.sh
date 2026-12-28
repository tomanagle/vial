# Test workers can run in subshells. Share the device receipts with their
# parent, outside the test home (which can itself be on the RAM disk).
disk_receipts=$(mktemp -d) || exit 1
disk_suffix=$$
memory_disk_name() {
  if [ "$1" = VIALTEST ]; then echo "VIAL$disk_suffix"; else echo "$1-$disk_suffix"; fi
}
memory_disk_path() { echo "/Volumes/$(memory_disk_name "$1")"; }

# APFS mounts a synthesized volume above the physical RAM disk. ExFAT
# mounts the device itself. Check both identity and volume UUID on teardown.
memory_disk_identity() {
  local info store uuid
  info=$(diskutil info -plist "$1") || return 1
  store=$(plutil -extract APFSPhysicalStores.0.APFSPhysicalStore raw - <<<"$info" 2>/dev/null) ||
    store=$(plutil -extract DeviceIdentifier raw - <<<"$info") || return 1
  uuid=$(plutil -extract VolumeUUID raw - <<<"$info") || return 1
  [ -n "$uuid" ] && printf '/dev/%s %s\n' "$store" "$uuid"
}

make_memory_disk() {
  local device label path identity
  label=$(memory_disk_name "$1")
  path=$(memory_disk_path "$1")
  if [ -e "$path" ] || [ -L "$path" ] || [ -e "$disk_receipts/$1" ]; then
    echo "Test disk already exists at $path" >&2
    exit 1
  fi
  device=$(hdiutil attach -nomount "ram://$(($2 * 2048))") || exit 1
  device=${device%%[[:space:]]*}
  [[ "$device" =~ ^/dev/disk[0-9]+$ ]] || exit 1
  if ! diskutil erasevolume "${3:-APFS}" "$label" "$device" >/dev/null ||
      ! identity=$(memory_disk_identity "$path") || [ "${identity%% *}" != "$device" ]; then
    echo "Could not mount $device at $path" >&2
    hdiutil detach "$device" >/dev/null
    exit 1
  fi
  echo "$identity" >"$disk_receipts/$1" || exit 1
  touch "$path/.metadata_never_index"
}

remove_memory_disk() {
  local saved actual
  [ -f "$disk_receipts/$1" ] || return 0
  saved=$(cat "$disk_receipts/$1") || return 1
  actual=$(memory_disk_identity "$(memory_disk_path "$1")") || return 1
  if [ -z "$saved" ] || [ "$saved" != "$actual" ]; then
    echo "Refusing to detach a different disk for $1" >&2
    return 1
  fi
  hdiutil detach "${saved%% *}" >/dev/null && rm "$disk_receipts/$1"
}

cleanup_memory_disks() {
  local receipt
  for receipt in "$disk_receipts"/*; do
    [ ! -f "$receipt" ] || remove_memory_disk "${receipt##*/}" || return 1
  done
  rmdir "$disk_receipts"
}
