#!/bin/bash
. "$(dirname "$0")/lab.sh"
# GNU tar writes PAX sparse 1.0. Exercise an internal hole, a trailing
# hole and another member after the map, then reconstruct the layer.
d run --rm debian:bookworm-slim sh -ec '
  printf hello >sample
  printf tail | dd of=sample bs=1 seek=8388608
  truncate -s 32M sample
  echo next >after
  tar --format=pax --sparse -cf - sample after' >"$lab/layer.tar"
d import "$lab/layer.tar" sparse:one
d save sparse:one >"$lab/saved.tar"
d rmi sparse:one
d load -i "$lab/saved.tar"
d create --name saved sparse:one /none >/dev/null
d cp saved:/sample "$lab/sample"
d cp saved:/after "$lab/after"
grep -qx next "$lab/after"
d run -d --name test alpine:3.22 sleep 300
d cp - test:/tmp <"$lab/layer.tar"
d exec test sh -ec '
  test "$(stat -c %s /tmp/sample)" = 33554432
  test "$(stat -c %b /tmp/sample)" -lt 1024
  test "$(cat /tmp/after)" = next'
d cp test:/tmp/sample "$lab/copy"
python3 - "$lab" <<'PY'
import pathlib, sys
for name in ["sample", "copy"]:
    data = (pathlib.Path(sys.argv[1]) / name).read_bytes()
    assert len(data) == 33554432
    assert data[:5] == b"hello" and not any(data[5:8388608])
    assert data[8388608:8388612] == b"tail" and not any(data[8388612:])
PY
d rm -f test saved
echo "ok: sparse import, save, load and copy"
