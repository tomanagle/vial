#!/bin/bash
# Require an explicit local Docker reference. Use only temporary --rm
# containers and a unique test directory on that engine.
set -euo pipefail
reference=${REFERENCE_CONTEXT:?Set REFERENCE_CONTEXT to a local Docker context}
config=${DOCKER_CONFIG:-$HOME/.docker}
original_home=$HOME
ref() { HOME="$original_home" docker --config "$config" --context "$reference" "$@"; }
case "$(ref context inspect "$reference" --format '{{.Endpoints.docker.Host}}')" in
  unix://*) ;;
  *) echo "Expected a local Unix socket" >&2; exit 1 ;;
esac
. "$(dirname "$0")/lab.sh"
image=alpine:3.22
compare() {
  ref run --rm "$@" >"$lab/want"
  d run --rm "$@" >"$lab/got"
  diff -u "$lab/want" "$lab/got"
  echo "ok: $*"
}
# A containerd-backed engine can include separate SBOM and provenance
# manifests alongside the selected platform.
ref image inspect "$image" >/dev/null 2>&1 || ref pull "$image"
ref image save --platform linux/arm64 -o "$lab/reference.tar" "$image"
d load -i "$lab/reference.tar"
d run --rm --pull never "$image" true
compare --group-add audio --group-add 703 --user nobody:nogroup "$image" sh -c 'id -G | tr " " "\n" | sort -n'
compare --user nobody "$image" sh -c 'id -u; id -g; echo "$HOME"'
compare -e VIAL_CHECK=ok -w /work "$image" sh -c 'echo "$VIAL_CHECK $PWD"'
compare --read-only --tmpfs /out:size=1m "$image" sh -ec 'echo x >/out/x; cat /out/x; ! touch /etc/blocked 2>/dev/null'
compare --memory 128m --cpus 0.5 --pids-limit 50 "$image" sh -c 'cd /sys/fs/cgroup; cat memory.max cpu.max pids.max'
compare --network none "$image" sh -c 'ls /sys/class/net'
echo sample >"$lab/data"
compare -v "$lab/data:/data:ro" "$image" cat /data
compare --cap-drop ALL --security-opt no-new-privileges "$image" sh -c 'grep -E "^(CapEff|NoNewPrivs):" /proc/self/status'
d run -d --user nobody:nogroup --name copy "$image" sleep 600
d cp -a "$lab/data" copy:/tmp/data
test "$(d exec copy stat -c %u:%g /tmp/data)" = "$(d exec copy sh -c 'echo $(id -u):$(id -g)')"
d rm -f copy
if d run --rm --group-add no-such-group "$image" true >"$lab/error" 2>&1; then exit 1; fi
grep -q no-such-group "$lab/error"
