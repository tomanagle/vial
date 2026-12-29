#!/bin/bash
. "$(dirname "$0")/lab.sh"
share=$lab/share
mkdir "$share"
python=python:3.12-alpine
d run -d --name editor -v "$share:/src" -w /src "$python" sleep 600
d run -d --name peer -v "$share:/src" -w /src "$python" sleep 600
# The two containers must agree on advisory locks and release on process exit.
for kind in flock lockf; do
  rm -f "$share/ready" "$share/finish"
  docker --context vial exec editor python -c "
import fcntl, pathlib, time
f = open('lock', 'a+')
fcntl.$kind(f, fcntl.LOCK_EX)
pathlib.Path('ready').touch()
for _ in range(200):
    if pathlib.Path('finish').exists(): break
    time.sleep(.05)
else: raise TimeoutError()" &
  owner=$!
  for i in {1..100}; do test ! -f "$share/ready" || break; sleep .05; done
  test -e "$share/ready"
  d exec peer python -c "
import fcntl
f = open('lock', 'a+')
try: fcntl.$kind(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError: pass
else: raise AssertionError('double lock')"
  touch "$share/finish"
  wait "$owner"
  d exec peer python -c "import fcntl; fcntl.$kind(open('lock','a+'), fcntl.LOCK_EX | fcntl.LOCK_NB)"
done
echo 'ok: guest flock and POSIX locks across containers'
name='Résumé 雪 🧪.txt'
echo original >"$share/$name"
d exec peer cat "$name" | grep -qx original
d exec editor sh -ec 'echo changed >"$1"; chmod 640 "$1"' sh "$name"
grep -qx changed "$share/$name"
test "$(stat -f %Lp "$share/$name")" = 640
# Mac bind mounts run as the Mac user. Removing that user's write bit
# must prevent writes even when the guest is root.
chmod 444 "$share/$name"
if d exec -u 0 peer sh -c 'echo wrong >>"$1"' sh "$name"; then exit 1; fi
grep -qx changed "$share/$name"
# An open handle must keep the original bytes even if the Mac replaces
# the file before the guest issues its first read.
printf original >"$share/held"
printf replacement >"$share/replacement"
docker --context vial exec peer python -c '
from pathlib import Path
import time
with open("held", "rb") as f:
    Path("opened").touch()
    for _ in range(200):
        if Path("replaced").exists(): break
        time.sleep(.05)
    else: raise TimeoutError()
    assert f.read() == b"original"
assert Path("held").read_bytes() == b"replacement"' &
reader=$!
for i in {1..100}; do test ! -f "$share/opened" || break; sleep .05; done
test -f "$share/opened"
mv "$share/replacement" "$share/held"
touch "$share/replaced"
wait "$reader"
echo 'ok: open handle survives a Mac replacement before the first read'
# Replace a file while the other side repeatedly opens it. Each read must
# see one complete generation, including under an editor-style rename.
cat >"$share/atomic.py" <<'PY'
from pathlib import Path
import sys, time
path = Path('current')
ready, done = Path('reading'), Path('done')
values = [bytes([i]) * 65536 for i in (65, 66)]
if sys.argv[1] == 'write':
    # Burst saves can replace the name again even while Linux revalidates
    # a stale lookup. Pause on alternating generations so readers see both.
    for i in range(int(sys.argv[2])):
        Path('next').write_bytes(values[i % 2])
        Path('next').replace(path)
        if i % 11 == 0: time.sleep(.005)
    done.touch()
else:
    ready.touch()
    seen = set()
    deadline = time.monotonic() + 30
    while not done.exists():
        data = path.read_bytes()
        assert data in values
        seen.add(data[0])
        assert time.monotonic() < deadline
    assert len(seen) == 2
PY
cd "$share"
for side in mac guest; do
  rm -f reading done
  python3 -c 'open("current","wb").write(b"A"*65536)'
  if [ "$side" = mac ]; then
    docker --context vial exec peer python atomic.py read &
  else
    python3 atomic.py read &
  fi
  reader=$!
  for i in {1..100}; do test ! -f reading || break; sleep .05; done
  test -f reading
  if [ "$side" = mac ]; then python3 atomic.py write 5000; else d exec editor python atomic.py write 500; fi
  wait "$reader"
done
rm current
d exec peer python -c '
try: open("current", "rb")
except FileNotFoundError: pass
else: raise AssertionError("opened deleted file")'
echo 'ok: Unicode, permissions and atomic replacements in both directions'
mkdir lib one two
echo '{"name":"fixture","version":"1.0.0","main":"index.js"}' >lib/package.json
echo 'module.exports = 42' >lib/index.js
tar -czf fixture.tgz lib
for dir in one two; do echo '{"name":"same","private":true,"dependencies":{"fixture":"file:../fixture.tgz"}}' >"$dir/package.json"; done
install_deps() {
  d run --rm --network none -v "$share:/src" -w "/src/$1" node:22-alpine sh -ec '
    npm install --ignore-scripts --offline --cache /src/cache --no-audit --no-fund
    node -e "if(require(\"fixture\") !== 42) process.exit(1)"'
}
install_deps one &
first=$!
install_deps two &
second=$!
wait "$first"
wait "$second"
cmp one/package-lock.json two/package-lock.json
d rm -f peer editor
echo 'ok: concurrent offline package installation with a shared cache'
