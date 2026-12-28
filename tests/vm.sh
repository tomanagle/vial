#!/bin/bash
# Boots Linux in our own VM and checks what it does.
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d "$PWD/build/vm-test.XXXXXX")
log=$work/log
server=
cleanup() {
  if [ -n "$server" ]; then pkill -P "$server" || true; fi
  rm -f "$work"/{log,disk,echo,stop} && rmdir "$work"
}
trap cleanup EXIT

fail() {
  tail -40 "$log"
  echo "vm test: $1" >&2
  exit 1
}

# Runs viald with a time limit, keeping everything it prints. macOS has no `timeout`.
viald() {
  perl -e 'alarm 30; exec @ARGV' build/viald "$@" >"$log" 2>&1
}

boot() {
  viald boot --kernel build/kernel/Image --initrd build/initramfs.cpio "$@"
}

# The Mac keeps two CPUs' worth of threads for disks and sockets.
for cpus in 1 4 "$(($(sysctl -n hw.ncpu) - 2))"; do
  boot --cpus "$cpus" || fail "the machine with $cpus CPUs did not power off"
  grep -q "vial probe: Linux .*, $cpus CPU" "$log" || fail "Linux did not see $cpus CPUs"
  grep -q "KASLR enabled" "$log" || fail "Linux put its kernel at the usual address"
  echo "ok: booted with $cpus CPUs"
done

# A copy that shares its blocks with the original, so it's instant.
cp -c build/empty.ext4 "$work/disk"
for n in 1 2; do
  boot --disk "$work/disk" || fail "the machine with a disk did not power off"
  grep -q "vial probe: disk mounted, boot $n" "$log" || fail "the disk forgot an earlier boot"
done
docker run --rm -v "$work:/work:ro" vial-test-disk e2fsck -fn /work/disk >"$log" 2>&1 || fail "the disk is damaged"
echo "ok: the disk keeps what was written and has no errors"

# Programs on the Mac reach servers in the machine through Unix sockets. Their paths must be short.
sockets=${work#"$PWD"/}
connect() {
  perl -MIO::Socket::UNIX -e 'exit !IO::Socket::UNIX->new(Peer => $ARGV[0])' "$1"
}
cpu_ms() {
  ps -o time= -p "$1" | awk -F '[:.]' '{ print ($1 * 60 + $2) * 1000 + $3 * 10 }'
}
boot --append echo --socket "1024=$sockets/echo" --socket "1025=$sockets/stop" &
server=$!
for _ in $(seq 200); do
  if grep -q "echoing on vsock" "$log"; then break; fi
  sleep 0.05
done
for load in "1 1" "1 512" "8 32" "100 1"; do
  read -r clients megabytes <<<"$load"
  tests/echo.pl "$sockets/echo" "$clients" "$megabytes" || fail "vsock lost data with $clients clients"
done
echo "ok: vsock returned every byte to up to 100 clients"

viald_pid=$(pgrep -P "$server")
before=$(cpu_ms "$viald_pid")
sleep 2
used=$(($(cpu_ms "$viald_pid") - before))
[ "$used" -lt 100 ] || fail "an idle machine used $used ms of CPU time in 2 seconds"
echo "ok: an idle machine used $used ms of CPU time in 2 seconds"

connect "$sockets/stop" || fail "could not ask the machine to stop"
wait "$server" || fail "the machine with sockets did not power off"
server=
if [ -e "$sockets/echo" ]; then fail "the machine left its sockets behind"; fi

if viald boot --kernel README.md --initrd build/initramfs.cpio; then fail "booted a text file"; fi
grep -q "README.md is not an uncompressed arm64 Linux kernel" "$log" || fail "no clear error for a file that isn't a kernel"
if boot --memory 16; then fail "booted in 16 MB"; fi
grep -q "MB of memory" "$log" || fail "no clear error for too little memory"
if boot --cpus 1000; then fail "booted with 1000 CPUs"; fi
grep -q "1 to .* CPUs" "$log" || fail "no clear error for too many CPUs"
if boot --disk "$work/missing"; then fail "booted with a missing disk"; fi
grep -q "could not read .*missing" "$log" || fail "no clear error for a missing disk"
if boot --socket "1024=README.md"; then fail "replaced a file with a socket"; fi
grep -q "could not listen on README.md: File exists" "$log" || fail "no clear error for a socket path in use"
echo "ok: bad settings are refused with a reason"
