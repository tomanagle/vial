# A disk in this Mac's memory, for tests that write a lot. Otherwise they would wear down its SSD: a stress test
# writes up to 300 GB.

# Makes one called $1 with $2 MB, which only takes as much memory as there are files on it. It appears in /Volumes.
# $3 is its format, if it isn't APFS.
make_memory_disk() {
  local device
  remove_memory_disk "$1"
  device=$(hdiutil attach -nomount "ram://$(($2 * 2048))" 2>/dev/null | awk '{ print $1 }')
  if [ -z "$device" ] || ! diskutil erasevolume "${3:-APFS}" "$1" "$device" >/dev/null || [ ! -d "/Volumes/$1" ]; then
    echo "could not make a disk in memory" >&2
    exit 1
  fi
  touch "/Volumes/$1/.metadata_never_index"
}

remove_memory_disk() { [ ! -d "/Volumes/$1" ] || diskutil eject force "/Volumes/$1" >/dev/null; }
