#!/bin/bash
. "$(dirname "$0")/small-disk.sh"
d run --name once alpine:3.22 sh -c 'echo original >/unique'
d commit once local/audit-unique:v1
d rm once
d run --rm local/audit-unique:v1 cat /unique
d tag local/audit-unique:v1 local/audit-unique:last
"$vial" stop
change_record() {
python3 - "$lab" "$1" <<'PY'
import mmap,sys,pathlib
lab=pathlib.Path(sys.argv[1]).resolve()
assert lab.parent==pathlib.Path.cwd()/'build' and lab.name.startswith('lab.')
path=lab/'.vial/data.img'
assert path.resolve()==path and path.stat().st_size==1073741824 and path.stat().st_nlink==1
with path.open('r+b') as f, mmap.mmap(f.fileno(),0) as m:
    key=b'local/audit-unique:last'
    n=m.find(key)
    assert n>0 and m.find(key,n+1)==-1
    i=n-n%4096
    print('record',i,m[i:i+120])
    assert b'"names"' in m[i:n]
    before,after=(b'{',b'!') if sys.argv[2]=='break' else (b'!',b'{')
    assert m[i:i+1]==before
    m[i:i+1]=after
    m.flush()
PY
}
change_record break
start_lab
if "$vial" doctor >"$lab/report"; then exit 1; fi
grep 'Cleanup paused' "$lab/report"
if d image prune -af; then exit 1; fi
"$vial" stop
change_record restore
start_lab
test "$(d run --pull never --rm local/audit-unique:v1 cat /unique)" = original
echo "ok: repaired image survived a startup with unreadable metadata"

# Damage the owner's record only on this test disk. The filesystem may
# retain older copies of the same record in blocks that are now free.
d run --name recovery-owner -v protected:/data alpine:3.22 sh -c 'echo intact >/data/marker'
owner=$(d inspect -f '{{.Id}}' recovery-owner)
damage_owner() {
  "$vial" stop
  python3 - "$lab" "$owner" "$1" <<'PY'
import mmap, pathlib, re, sys
lab = pathlib.Path(sys.argv[1]).resolve()
assert lab.parent == pathlib.Path.cwd() / 'build' and lab.name.startswith('lab.')
p = lab / '.vial/data.img'
assert p.resolve() == p and p.stat().st_size == 1073741824 and p.stat().st_nlink == 1
with p.open('r+b') as f, mmap.mmap(f.fileno(), 0) as disk:
    key = ('"id":"' + sys.argv[2] + '","name":"recovery-owner"').encode()
    before, after = (b'{', b'!') if sys.argv[3] == 'break' else (b'!', b'{')
    records = [m.start()-1 for m in re.finditer(key, disk) if m.start()%4096 == 1]
    assert records
    for i in records:
        assert disk[i:i+1] == before
        disk[i:i+1] = after
    disk.flush()
PY
  start_lab
}
damage_owner break
for flag in '' '-f'; do
  if d volume rm $flag protected >"$lab/refused" 2>&1; then exit 1; fi
  grep 'Cleanup paused' "$lab/refused"
done
damage_owner restore
d run --rm -v protected:/data:ro alpine:3.22 cat /data/marker | grep -qx intact
d rm recovery-owner
d volume rm protected
echo 'ok: direct and forced removal respect unreadable volume owners'
