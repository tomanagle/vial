"""A support archive containing only fixed categories and numeric measurements."""

from collections import Counter
from datetime import datetime, timezone
from http.client import HTTPException
import json
import os
from pathlib import Path
import platform
import re
import shutil
import zipfile

from disk import api


def log_counts(path):
    markers = {
        'disk_write': b'could not write', 'no_space': b'no space left',
        'engine': b'engine:', 'io_error': b'i/o error', 'startup': b'failed to start',
        'out_of_memory': b'out of memory', 'metadata': b'cleanup paused',
        'checkpoint': b'could not save', 'crash': b'kernel panic',
    }
    if not path.is_file():
        return {}
    with path.open('rb') as log:
        log.seek(max(0, os.fstat(log.fileno()).st_size - 1024**2))
        data = log.read(1024**2).lower()
    return {name: data.count(marker) for name, marker in markers.items()}


def collect(home):
    report = {'collected_utc': datetime.now(timezone.utc).isoformat(),
              'macos': platform.mac_ver()[0], 'architecture': platform.machine(),
              'mac_free_bytes': shutil.disk_usage(home if home.exists() else home.parent).free,
              'pending_upgrade': (home / 'upgrade-pending').exists(),
              'engine': 'unavailable', 'log_category_counts': log_counts(home / 'run/viald.log')}
    disk = home / 'data.img'
    if disk.is_file():
        facts = disk.stat()
        report.update(disk_bytes=facts.st_size, allocated_bytes=facts.st_blocks * 512)
    try:
        info = api(home, '/info', timeout=4)
        report['engine'] = 'responding'
        report['health'] = {key: info[key] for key in
            ('NCPU', 'NFd', 'MemTotal', 'Containers', 'ContainersRunning', 'ContainersStopped',
             'ContainersPaused', 'Images', 'VialFreeBytes') if type(info.get(key)) is int}
        report['warning_count'] = len(info.get('Warnings') or [])
        report['warnings'] = dict(Counter(
            'inventory' if 'Cleanup paused' in warning else
            'storage' if 'low on space' in warning else
            'limits' if 'Live limits' in warning else 'other'
            for warning in info.get('Warnings') or []))
        failed = api(home, '/vial/failures', timeout=4)
        report['recent_failures'] = [
            dict(operation=f['operation'], status=f['status']) for f in failed[-32:]
            if type(f.get('status')) is int and re.fullmatch(
                r'(GET|HEAD|POST|PUT|DELETE|OTHER) (containers|images|networks|volumes|build|builder|exec|system|vial|other)',
                f.get('operation', ''))]
    except (HTTPException, OSError, ValueError, TypeError, AttributeError):
        report['collection_incomplete'] = True
    return report


def diagnostics(home, args):
    report = collect(home)
    name = args.output or Path(datetime.now().strftime('vial-diagnostics-%Y%m%d-%H%M%S.zip'))
    with name.open('xb') as output:
        with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED) as archive:
            archive.writestr('report.json', json.dumps(report, indent=2, sort_keys=True) + '\n')
        output.flush()
        os.fsync(output.fileno())
    print(f'Wrote {name}. Review report.json before sharing.')


def register(commands):
    command = commands.add_parser('diagnostics')
    command.add_argument('output', type=Path, nargs='?')
    command.set_defaults(function=diagnostics)
