#!/bin/bash
. "$(dirname "$0")/lab.sh"
before=$(docker context show)
"$vial" doctor >"$lab/healthy"
cat "$lab/healthy"
for line in 'Vial is running' 'context points to this VM' 'compose is available' 'buildx is available' 'Mac storage'; do
  grep -q "$line" "$lab/healthy"
done
DOCKER_HOST=unix:///tmp/example-redacted.sock "$vial" doctor >"$lab/env"
grep 'DOCKER_HOST points elsewhere' "$lab/env"
if grep -q example-redacted "$lab/env"; then exit 1; fi
test "$(docker context show)" = "$before"
"$vial" stop
if "$vial" doctor >"$lab/stopped"; then exit 1; fi
grep 'vial start' "$lab/stopped"
if "$vial" start --memory 0 >"$lab/error" 2>&1; then exit 1; fi
grep '1024 MB' "$lab/error"
