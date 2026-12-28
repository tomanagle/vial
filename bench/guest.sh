#!/bin/sh
# Prints one "name value" line per measurement. $1 is a folder on the VM's disk.
set -eu
dir=$1

mips() { 7zz b 1 "-mmt$1" -md22 | awk '/^Tot:/ { print $4 }'; }
echo "cpu_1_mips $(mips 1)"
echo "cpu_8_mips $(mips 8)"
bench-guest memory
bench-guest spawn 3000

mkdir -p "$dir/small"
bench-guest files "$dir/small" 20000

# fio's terse output: field 7 and 8 are read KB/s and IOPS, 48 and 49 the same for writes.
disk() {
  name=$1 field=$2
  shift 2
  fio --name=t --filename="$dir/file" --size=2g --ioengine=libaio --minimal "$@" |
    awk -F ';' -v n="$name" -v f="$field" '{ print n, $f }'
}
disk layout 48 --rw=write --bs=1m --end_fsync=1
disk disk_seq_read_kbs 7 --rw=read --bs=1m --direct=1 --iodepth=8 --runtime=1 --time_based
disk disk_seq_write_kbs 48 --rw=write --bs=1m --direct=1 --iodepth=8 --runtime=1 --time_based
disk disk_rand_read_iops 8 --rw=randread --bs=4k --direct=1 --iodepth=32 --runtime=1 --time_based
disk disk_rand_write_iops 49 --rw=randwrite --bs=4k --direct=1 --iodepth=32 --runtime=1 --time_based
disk disk_sync_write_iops 49 --rw=write --bs=4k --fdatasync=1 --runtime=4 --time_based
rm -f "$dir/file"
