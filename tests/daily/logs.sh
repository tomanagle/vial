#!/bin/bash
. "$(dirname "$0")/lab.sh"
d run --name silent --log-driver none alpine:3.22 sh -c 'echo attached; echo private >&2' >"$lab/out" 2>"$lab/err"
grep -qx attached "$lab/out"
grep -qx private "$lab/err"
test -z "$(d inspect -f '{{.LogPath}}' silent)"
no_logs() {
  if d logs silent >"$lab/error" 2>&1; then exit 1; fi
  grep 'logging is disabled' "$lab/error"
  if grep -Eq 'attached|private' "$lab/error"; then exit 1; fi
}
no_logs
if d create --log-driver syslog alpine:3.22 true; then exit 1; fi
if d create --log-opt max-file=0 alpine:3.22 true; then exit 1; fi
d run -d --name rotate --log-opt max-size=10k --log-opt max-file=2 alpine:3.22 sh -ec '
  echo ready
  until test -f /go; do sleep .1; done
  seq 1 50000
  echo last-error >&2
  printf end'
docker --context vial logs -f rotate >"$lab/live" 2>"$lab/errors" &
follower=$!
for i in {1..100}; do grep -qx ready "$lab/live" && break; sleep .05; done
grep -qx ready "$lab/live"
d exec rotate touch /go
wait "$follower"
{ echo ready; seq 1 50000; printf end; } >"$lab/want"
cmp "$lab/want" "$lab/live"
grep -qx last-error "$lab/errors"
retained() {
  d logs rotate >"$lab/out" 2>"$lab/err"
  grep -qx last-error "$lab/err"
  python3 - "$lab/out" <<'PY'
import pathlib,sys
data = pathlib.Path(sys.argv[1]).read_bytes()
lines = data.splitlines()
assert len(data) <= 20480 and 390 <= len(lines) <= 790, len(lines)
assert lines[-1] == b'end'
assert list(map(int, lines[:-1])) == list(range(int(lines[0]), 50001))
PY
  d logs --tail 400 rotate >"$lab/tail" 2>"$lab/err"
  grep -qx last-error "$lab/err"
  { seq 49603 50000; printf end; } >"$lab/want"
  cmp "$lab/want" "$lab/tail"
}
retained
"$vial" stop
start_lab
no_logs
retained
echo "ok: disabled logging, live follow, rotation, tail and restart"
