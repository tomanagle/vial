#!/bin/bash
. "$(dirname "$0")/lab.sh"
python3 tests/daily/proxy.py "$lab" &
server=$!
cleanup_proxy() {
  local result=$?
  kill "$server" 2>/dev/null || true
  wait "$server" || true
  finish_lab "$result"
}
trap cleanup_proxy EXIT
for i in {1..100}; do test -s "$lab/port" && break; sleep .1; done
proxy=http://host.docker.internal:$(cat "$lab/port")
request() {
  d run --rm -v "$lab/cert.pem:/test.pem:ro" -e HTTPS_PROXY="$proxy" \
    curlimages/curl:8.12.1 --max-time 10 -fsS "$@" https://service.invalid/
}
result=0
request || result=$?
test "$result" = 60
body=$(request --cacert /test.pem)
test "$body" = through-proxy
echo "ok: CONNECT proxy and a project-specific CA, with no Mac trust changes"
# Forward the CA only to the build step. The proxy refuses other targets.
mkdir "$lab/build"
cat >"$lab/build/Dockerfile" <<'DOCKER'
FROM curlimages/curl:8.12.1
RUN --mount=type=secret,id=ca,mode=0444,required=true curl --max-time 10 -fsS --cacert /run/secrets/ca https://service.invalid/ >/tmp/result
RUN test ! -e /run/secrets/ca
DOCKER
d build --build-arg HTTPS_PROXY="$proxy" --secret "id=ca,src=$lab/cert.pem" -t proxy-check "$lab/build"
test "$(d run --rm --entrypoint cat proxy-check /tmp/result)" = through-proxy
echo "ok: BuildKit uses a private CA through the CONNECT proxy without retaining it"
