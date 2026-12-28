#!/bin/bash
# Runs the same programs in Vial's VM and in OrbStack's, taking turns, and prints the medians.
# Usage: bench/run.sh [ROUNDS]. It needs OrbStack running, and leaves its other containers alone.
set -euo pipefail
cd "$(dirname "$0")/.."
rounds=${1:-3}
out=build/bench
port=18024
mkdir -p "$out/root"
[ "$(docker info --format '{{.Name}}')" = orbstack ] || { echo "Docker isn't OrbStack here" >&2; exit 1; }

docker build --platform linux/arm64 --quiet --tag vial-bench bench >/dev/null
clang -O2 -o "$out/client" bench/client.c
name=vial-bench-$$
trap 'docker rm -f "$name" >/dev/null 2>&1 || true; docker volume rm "$name" >/dev/null 2>&1 || true' EXIT
docker create --name "$name" vial-bench >/dev/null
docker export "$name" | tar -x -C "$out/root" --exclude 'dev/*' --exclude 'proc/*' --exclude 'sys/*'
docker rm "$name" >/dev/null
mkdir -p "$out"/root/{proc,sys,dev}
(cd "$out/root" && find . | cpio --quiet -o -H newc -R 0:0 >../root.cpio)
docker run --rm -v "$PWD/$out:/out" vial-test-disk sh -c \
  'rm -f /out/empty.ext4 && truncate -s 16G /out/empty.ext4 && mke2fs -q -t ext4 -E lazy_itable_init=0 /out/empty.ext4'
: >"$out/results"

record() { tr -d '\r' | awk -v s="$1" '/^[a-z_0-9]+ [0-9.]+$/ { print s, $0; fflush() }' | tee -a "$out/results"; }

vial() {
  build/viald boot --kernel build/kernel/Image --initrd "$out/root.cpio" --cpus 8 --memory 8192 "$@"
}

measure_vial() {
  cp -c "$out/empty.ext4" "$out/disk"
  vial --disk "$out/disk" --append "rdinit=/init.sh measure" | record vial
  rm -f "$out/disk"
  vial --socket "1024=$out/echo" --append "rdinit=/init.sh echo" >"$out/log" &
  until grep -q "^ready" "$out/log"; do sleep 0.05; done
  "$out/client" "$out/echo" 4096 | record vial
  "$out/client" "$out/echo" stop
  wait $!
}

measure_orbstack() {
  local limits=(--name "$name" --cpuset-cpus 0-7 --memory 8g)
  docker run --rm "${limits[@]}" -v "$name:/data" vial-bench /guest.sh /data | record orbstack
  docker volume rm "$name" >/dev/null
  docker run --rm -d "${limits[@]}" -p "127.0.0.1:$port:$port" vial-bench bench-guest echo-tcp "$port" >/dev/null
  until [ -n "$(docker logs "$name" 2>/dev/null)" ]; do sleep 0.05; done
  "$out/client" "$port" 4096 | record orbstack
  "$out/client" "$port" stop
  # The name is free only once the container is gone.
  while docker inspect "$name" >/dev/null 2>&1; do sleep 0.1; done
}

for n in $(seq "$rounds"); do
  echo "round $n of $rounds, load $(sysctl -n vm.loadavg)"
  # Each goes first in turn, so that a warm or busy Mac favours neither.
  if ((n % 2)); then measure_vial; measure_orbstack; else measure_orbstack; measure_vial; fi
done

perl -lane '
  push @{ $all{$F[1]}{$F[0]} }, $F[2]; $order{$F[1]} //= $.;
  END {
    printf "\n%-24s %14s %14s   %s\n", "median", "vial", "orbstack", "lowest to highest";
    for my $k (sort { $order{$a} <=> $order{$b} } keys %all) {
      my @s = map { [sort { $a <=> $b } @{ $all{$k}{$_} || [0] }] } qw(vial orbstack);
      printf "%-24s %14s %14s   %s\n", $k, (map { $_->[$#$_ / 2] } @s), join "  |  ", map { "$_->[0] to $_->[-1]" } @s;
    }
  }' "$out/results"
