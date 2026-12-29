#!/bin/bash
. "$(dirname "$0")/lab.sh"
if "$vial" resources set --log-files 2; then exit 1; fi
"$vial" stop
if "$vial" resources set --log-files 65; then exit 1; fi
"$vial" resources set --log-mib 1 --log-files 2 --cache-mb 256 --reclaim-seconds 10
start_lab
d run -d --name writer --label com.docker.compose.project=shop alpine:3.22 sleep 600
test "$(d inspect -f '{{index .HostConfig.LogConfig.Config "max-size"}} {{index .HostConfig.LogConfig.Config "max-file"}}' writer)" = '1m 2'
d run --rm --log-driver none alpine:3.22 true
d create --name other --log-opt max-size=2k alpine:3.22 true
test "$(d inspect -f '{{index .HostConfig.LogConfig.Config "max-size"}}' other)" = 2k
"$vial" resources | tee "$lab/usage"
awk '$1=="shop" && $2==1 && $3>0 {ok=1} END {exit !ok}' "$lab/usage"
build() {
  printf 'FROM alpine:3.22\nRUN true\n' | d build -t limited -
  d run --rm --pid host alpine:3.22 sh -ec 'tr "\000" "\n" </proc/$(pidof buildkitd)/cmdline' |
    grep -Fx -- "--oci-worker-gc-keepstorage=1,0,$1"
}
build 256
d rm -f writer
"$vial" stop
"$vial" resources set --cache-mb 512
start_lab
build 512
echo 'ok: default rotation, project accounting and changing BuildKit cache budget'
