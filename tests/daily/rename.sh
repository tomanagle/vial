#!/bin/bash
. "$(dirname "$0")/lab.sh"
mkdir "$lab/data"
d run -d --name listener -v "$lab/data:/work" -w /work node:22-alpine node -e '
  const fs = require("fs");
  fs.watch(".", {recursive:true}, (event,path) => fs.stat(path, () => {}));
  fs.writeFileSync("/ready", "ready")'
for i in {1..50}; do d exec listener test -f /ready && break; sleep .1; done
d exec listener sh -ec '
  test -f /ready
  mkdir guest
  for n in $(seq 1 10000); do
    echo "$n" >guest/new
    mv guest/new guest/$n || { echo "Failed at $n"; exit 1; }
  done'
python3 - "$lab/data/guest" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
for i in range(1, 10001):
    assert (root/str(i)).read_text() == str(i) + "\n", i
PY
d rm -f listener
echo "ok: 10,000 renames preserved the contents of every file"
