#!/bin/sh
# First process when Vial boots the benchmark's root filesystem directly.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
setup() {
  mount -t proc proc /proc && mount -t sysfs sys /sys && mount -t devtmpfs dev /dev &&
    mkdir -p /dev/shm /data && mount -t tmpfs shm /dev/shm
}
# A half-working system would give believable but wrong numbers.
setup || { echo "setup failed"; poweroff -f; }
dmesg -n 1
case "$1" in
  measure) mount -t ext4 -o noatime /dev/vda /data && /guest.sh /data; umount /data ;;
  echo) bench-guest echo-vsock 1024 ;;
esac
sync
poweroff -f
