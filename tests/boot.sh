#!/bin/bash
# Boots build/kernel/Image with build/probe as the first process, under QEMU in a container.
# It checks the kernel and its first process on their own, without our VM. QEMU emulates here, so it's slow
# and says nothing about speed.
set -euo pipefail
cd "$(dirname "$0")/.."

docker build --quiet --platform linux/arm64 --tag vial-qemu - >/dev/null <<'D'
FROM alpine:3.25
RUN apk add --no-cache cpio qemu-system-aarch64
D

log=$(docker run --rm -i --platform linux/arm64 \
  -v "$PWD/build/kernel/Image:/Image:ro" -v "$PWD/build/probe:/init:ro" vial-qemu sh -s <<'S'
set -eu
mkdir -p /root/fs/proc /root/fs/sys /root/fs/dev && cd /root/fs
cp /init init
mknod dev/console c 5 1
find . | cpio -o -H newc 2>/dev/null | gzip > /tmp/initramfs.gz
timeout 60 qemu-system-aarch64 -M virt,gic-version=3 -cpu max -smp 4 -m 512 \
  -nographic -no-reboot -nic none \
  -kernel /Image -initrd /tmp/initramfs.gz -append "console=ttyAMA0 panic=-1" </dev/null
S
) || { echo "$log" | tail -40; echo "boot test: QEMU failed or timed out" >&2; exit 1; }

if echo "$log" | grep -q "vial probe: Linux .*, 4 CPUs" && echo "$log" | grep -q "reboot: Power down"; then
  echo "$log" | grep "vial probe:"
  echo "ok: booted, ran our first process and powered off"
else
  echo "$log" | tail -40
  echo "boot test: it did not report 4 CPUs and power off" >&2
  exit 1
fi
