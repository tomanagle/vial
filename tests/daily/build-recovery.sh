#!/bin/bash
. "$(dirname "$0")/lab.sh"
mkdir "$lab/context"
# Keep the credential out of the context, arguments and build output.
openssl rand -hex 24 >"$lab/token"
cat >"$lab/context/Dockerfile" <<'DOCKER'
FROM alpine:3.22
ARG JOB
ARG PAUSE
RUN --mount=type=cache,id=shared,target=/cache,sharing=locked --mount=type=secret,id=key,required=true \
    test -s /run/secrets/key && echo "$JOB" >/cache/pending && \
    echo "holding-$JOB" && sleep "$PAUSE" && mv /cache/pending /cache/value && cp /cache/value /value
RUN test ! -e /run/secrets/key
DOCKER
build() {
  d build --no-cache --progress plain --secret "id=key,src=$lab/token" \
    --build-arg JOB="$1" --build-arg PAUSE=0 -t "work-$1" "$lab/context" >"$lab/$1.log" 2>&1 ||
    { tail -30 "$lab/$1.log"; return 1; }
  test "$(d run --rm "work-$1" cat /value)" = "$1"
  d history --no-trunc "work-$1" >"$lab/history-$1"
  if grep -Fqf "$lab/token" "$lab/$1.log" "$lab/history-$1"; then return 1; fi
}
build first &
one=$!
build second &
two=$!
wait "$one"
wait "$two"
for mode in cancel crash; do
  python3 - "$lab" "$mode" <<'PY'
import os, pathlib, signal, subprocess, sys, time
lab, mode = pathlib.Path(sys.argv[1]), sys.argv[2]
base = ['docker', '--context', 'vial']
output = lab / (mode + '.log')
with output.open('w') as log:
    child = subprocess.Popen(base + ['build', '--no-cache', '--progress', 'plain',
        '--secret', f'id=key,src={lab}/token', '--build-arg', f'JOB={mode}',
        '--build-arg', 'PAUSE=120', '-t', f'work-{mode}', str(lab/'context')],
        start_new_session=True, stdout=log, stderr=subprocess.STDOUT)
    try:
        for _ in range(600):
            if 'holding-' + mode in output.read_text():
                break
            assert child.poll() is None, output.read_text()
            time.sleep(.1)
        else:
            raise TimeoutError(output.read_text())
        if mode == 'cancel':
            os.killpg(child.pid, signal.SIGINT)
        else:
            # The lab context was checked by start_lab. Match one process in this guest only.
            subprocess.run(base + ['run', '--rm', '--privileged', '--pid', 'host', 'alpine:3.22',
                'sh', '-ec', 'set -- $(pidof buildkitd); test "$#" = 1; kill -KILL "$1"'], check=True)
        assert child.wait(timeout=35) != 0
    finally:
        if child.poll() is None:
            os.killpg(child.pid, signal.SIGKILL)
            child.wait()
PY
  if d image inspect "work-$mode" >/dev/null 2>&1; then exit 1; fi
  build "after-$mode"
done
echo 'ok: parallel builds, private secrets, cancellation and recovery during a locked cache write'
