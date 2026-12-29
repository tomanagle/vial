#!/bin/bash
. "$(dirname "$0")/lab.sh"
export TEST_TOKEN=should-never-appear-34817
d run --name "$TEST_TOKEN" -e TEST_TOKEN alpine:3.22 sh -c 'echo "$TEST_TOKEN"'
for i in {1..36}; do
  if d volume inspect "$TEST_TOKEN-$i" >/dev/null 2>&1; then exit 1; fi
done
"$vial" diagnostics "$lab/running.zip"
if "$vial" diagnostics "$lab/running.zip"; then exit 1; fi
"$vial" stop
echo "engine: could not write $TEST_TOKEN" >>"$lab/.vial/run/viald.log"
"$vial" diagnostics "$lab/stopped.zip"
python3 - "$lab" <<'PY'
import os, sys, json, pathlib, zipfile
home = pathlib.Path(sys.argv[1])
for name in ('running', 'stopped'):
    path = home / (name + '.zip')
    assert path.stat().st_mode & 0o777 == 0o600
    with zipfile.ZipFile(path) as archive:
        assert archive.namelist() == ['report.json']
        raw = archive.read('report.json').decode()
        assert os.environ['TEST_TOKEN'] not in raw and str(home) not in raw
        report = json.loads(raw)
    if name == 'running':
        assert report['health']['VialFreeBytes'] > 0
        assert report['recent_failures'] == [{'operation':'GET volumes','status':404}]*32
    else:
        assert report['engine'] == 'unavailable'
        assert report['log_category_counts']['disk_write'] >= 1
PY
echo 'ok: diagnostics are bounded, redacted and work when stopped'
