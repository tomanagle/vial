#!/bin/bash
. "$(dirname "$0")/lab.sh"
repo=$lab/worktree
mkdir "$repo"
cd "$repo"
git init -q -b main
git config user.name Test
git config user.email test@example.invalid
echo 'export default "start"' >source.js
ln -s source.js link
git add source.js link
git commit -qm base
git switch -qc alternate
echo 'export default "alternate"' >source.js
git commit -qam change
git switch -q main
echo '{"private":true}' >package.json
d run -d --name watch -v "$repo:/work" -w /work -p 127.0.0.1::5173 node:22-alpine sh -ec '
  npm install --ignore-scripts --no-audit --no-fund vite@7 typescript@5 eslint@9 react@19 @babel/core@7
  exec ./node_modules/.bin/vite --host 0.0.0.0'
url=http://$(d port watch 5173)/source.js
observed() {
  for i in {1..240}; do
    if curl -fs --noproxy '*' --max-time 2 "$url" -o "$lab/response" && grep -q "\"$1\"" "$lab/response"; then sleep 0.5; return; fi
    sleep 0.25
  done
  d logs --tail 12 watch
  cat "$lab/response"
  return 1
}
observed start
git switch -q alternate
observed alternate
git switch -q main
observed start
for n in {1..10}; do
  echo "export default \"edit$n\"" >next
  mv next source.js
  observed "edit$n"
done
d exec watch grep -q edit10 link
echo "ok: dependency install, branch changes and ten Vite edits"
# Measure the tree independently of Vite indexing every generated package.
d rm -f watch
d run -d --name watch -v "$repo:/work" -w /work node:22-alpine sleep 1800
# Work on distinct files concurrently and exchange the exact bytes.
d exec watch sh -ec 'mkdir guest; for n in $(seq 1 1000); do echo "$n" >guest/temp$n; mv guest/temp$n guest/$n; done' &
writer=$!
python3 - <<'PY'
from pathlib import Path
p = Path('mac')
p.mkdir()
for n in range(1, 1001):
    (p/'new').write_text(str(n)+'\n')
    (p/'new').replace(p/str(n))
PY
wait "$writer"
diff -r guest mac
d exec watch diff -r /work/guest /work/mac
mv source.js Source.js
d exec watch sh -ec 'ls | grep -x Source.js; chmod 755 Source.js; test -x Source.js'
test -x Source.js
rm -r guest mac
# A large monorepo split across packages. Scan it from the guest twice.
export FILE_COUNT=${FILE_COUNT:-200000}
python3 - <<'PY'
import os
from pathlib import Path
for i in range(int(os.environ["FILE_COUNT"])):
    p = Path('packages') / str(i//1000)
    if i % 1000 == 0:
        p.mkdir(parents=True)
    (p/str(i)).write_text(str(i))
PY
test "$(d exec watch sh -ec 'find packages -type f | wc -l' | tr -d ' ')" = "$FILE_COUNT"
d exec -e FILE_COUNT="$FILE_COUNT" watch node -e '
  const fs = require("fs");
  for (let i = 0; i < Number(process.env.FILE_COUNT); ++i) {
    if (fs.readFileSync("packages/" + Math.floor(i/1000) + "/" + i, "utf8") !== String(i)) throw Error(String(i));
  }'
echo "ok: $FILE_COUNT files and simultaneous Mac and container writes"
d rm -f watch
