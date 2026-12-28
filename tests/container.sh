#!/bin/bash
# Boots a test machine in our own VM, which runs containers and checks them. See
# tests/container/checks.sh for what it checks.
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d "$PWD/build/container-test.XXXXXX")
trap 'rm -f "$work"/{disk,log} && rmdir "$work"' EXIT
# A copy that shares its blocks with the original, so it's instant.
cp -c build/test-machine.ext4 "$work/disk"

# macOS has no `timeout`.
perl -e 'alarm 60; exec @ARGV' build/viald boot --kernel build/kernel/Image --disk "$work/disk" \
  --append "root=/dev/vda rw init=/tests/checks.sh" >"$work/log" 2>&1 || {
  tail -40 "$work/log"
  echo "container test: the machine did not power off" >&2
  exit 1
}
tr -d '\r' <"$work/log" | sed '1,/as init process/d; /reboot: Power down/,$d'
tr -d '\r' <"$work/log" | grep -qx "done" || { echo "container test: some checks failed" >&2; exit 1; }
