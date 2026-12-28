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
