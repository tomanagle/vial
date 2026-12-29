#!/bin/bash
LAB_MB=6144
. "$(dirname "$0")/lab.sh"
inventory() {
  d ps -aq | sort
  d volume ls -q | sort
  d network ls -q | sort
}
inventory >"$lab/baseline"
for i in {1..10}; do
  mkdir "$lab/project$i"
  cd "$lab/project$i"
  echo "project$i-v1" >index.html
  cat >Dockerfile <<'DOCKER'
FROM node:22-alpine
COPY index.html /www/index.html
CMD ["node","-e","const value=require('fs').readFileSync('/www/index.html');require('http').createServer((q,r)=>r.end(value)).listen(8000)"]
DOCKER
  cat >compose.yaml <<'YAML'
services:
  web:
    build: .
    ports: ["127.0.0.1::8000"]
  peer:
    image: alpine:3.22
    command: ["sleep", "600"]
    volumes: ["state:/state"]
volumes:
  state:
YAML
done
compose() {
  local project=project$1
  shift
  d compose -p "$project" -f "$lab/$project/compose.yaml" "$@"
}
check_project() {
  local address expected="project$1-v$2"
  address=$(compose "$1" port web 8000)
  echo "$address" >"$lab/port-$1"
  for attempt in {1..50}; do
    if [ "$(curl --noproxy '*' -fs --max-time 2 "http://$address/" || true)" = "$expected" ] &&
        [ "$(compose "$1" exec -T peer wget -T 2 -qO- http://web:8000 || true)" = "$expected" ]; then return 0; fi
    sleep .2
  done
  echo "Expected $expected on $address and internal DNS" >&2
  exit 1
}
start_project() {
  compose "$1" up -d --build
  compose "$1" exec -T peer sh -c "echo $1 >/state/id"
  check_project "$1" 1
}
rebuild_project() {
  echo "project$1-v2" >"$lab/project$1/index.html"
  compose "$1" up -d --build web
  compose "$1" restart -t 0 peer
  test "$(compose "$1" exec -T peer cat /state/id)" = "$1"
  check_project "$1" 2
}
remove_project() { compose "$1" down -t 0 -v --rmi local; }
batch() {
  local fn=$1 pids=() i fail=0
  shift
  for i in "$@"; do
    ( "$fn" "$i" ) >"$lab/$fn-$i.log" 2>&1 &
    pids+=("$!")
  done
  for i in "${pids[@]}"; do wait "$i" || fail=1; done
  if [ "$fail" = 1 ]; then tail -n 8 "$lab/$fn-"*.log; exit 1; fi
}
batch start_project {1..10}
test "$(sort -u "$lab"/port-* | wc -l)" -eq 10
test "$(d ps -q | wc -l)" -eq 20
batch rebuild_project {1..10}
test "$(sort -u "$lab"/port-* | wc -l)" -eq 10
batch remove_project {1..5}
for i in {6..10}; do check_project "$i" 2; done
batch remove_project {6..10}
inventory >"$lab/after"
diff -u "$lab/baseline" "$lab/after"
echo 'ok: ten Compose projects rebuilt, isolated, restarted and removed'
