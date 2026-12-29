#!/bin/bash
. "$(dirname "$0")/lab.sh"
. tests/test_vm.sh
# Keep the registry and the only tagged copy on a separate named volume.
d run -d --restart always --name registry -p 127.0.0.1::5000 -v layers:/var/lib/registry registry:2
registry() { echo "localhost:$(d port registry 5000 | cut -d: -f2)"; }
to=$(registry)
d run --name source alpine:3.22 sh -ec 'head -c 134217728 /dev/urandom >/content; sha256sum /content >/check'
d commit source "$to/team/test:1"
d push "$to/team/test:1"
d rm source
d rmi "$to/team/test:1"
# Make the deletion durable before the crash, so journal replay cannot
# restore the source tag and disguise it as a partially completed pull.
d exec registry sync
if d image inspect "$to/team/test:1" >/dev/null 2>&1; then exit 1; fi
pid=$(test_vm_pid)
docker --context vial pull "$to/team/test:1" >"$lab/transfer" 2>&1 &
client=$!
for i in {1..200}; do
  grep -q 'Pulling fs layer' "$lab/transfer" && break
  sleep .01
done
grep -q 'Pulling fs layer' "$lab/transfer"
kill -KILL "$pid"
wait "$client" && exit 1
for i in {1..100}; do kill -0 "$pid" 2>/dev/null || break; sleep .1; done
start_lab
if d image inspect "$to/team/test:1" >/dev/null 2>&1; then echo "Partial pull was visible"; exit 1; fi
for i in {1..80}; do
  if curl --noproxy '*' -fs --max-time 1 "http://$(registry)/v2/" >/dev/null; then break; fi
  sleep .25
done
to=$(registry)
printf 'FROM %s/team/test:1\nRUN sha256sum -c /check\n' "$to" |
  d build --pull --no-cache -t recovered-build -
d run --rm --network none recovered-build sha256sum -c /check
d pull "$to/team/test:1"
d run --rm "$to/team/test:1" sha256sum -c /check
echo "ok: registry volume, interrupted pull and checksum on retry"
