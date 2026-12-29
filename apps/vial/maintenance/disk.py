"""Report guest and host storage, or edit an offline copy with e2fsprogs."""

from collections import defaultdict
from http.client import HTTPConnection
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile

from storage import offline, require, sync

GIB = 1024 ** 3
PROJECT = 'com.docker.compose.project'


def api(home, path, timeout=120):
    client = HTTPConnection('localhost', timeout=timeout)
    client.sock = socket.socket(socket.AF_UNIX)
    client.sock.settimeout(timeout)
    try:
        client.sock.connect(str(home / 'run/docker.sock'))
        client.request('GET', '/v1.45' + path)
        response = client.getresponse()
        require(response.status == 200, f'Engine returned HTTP {response.status} for {path}')
        return json.load(response)
    finally:
        client.close()


def project_usage(home):
    usage = api(home, '/system/df?type=container&type=volume')
    rows = defaultdict(lambda: [0, 0])
    for key, objects in enumerate(('Containers', 'Volumes')):
        for record in usage[objects] or []:
            project = (record.get('Labels') or {}).get(PROJECT, '(unassigned)')
            size = record['UsageData']['Size'] if key else record['SizeRw']
            rows[project][key] += max(0, size)
    return rows


def report(home):
    disk = home / 'data.img'
    facts = disk.stat()
    free = shutil.disk_usage(home).free
    print(f'Capacity {facts.st_size/GIB:g} GiB, allocated {facts.st_blocks*512/GIB:.2f} GiB, Mac free {free/GIB:.2f} GiB')
    if free < 5*GIB:
        print('Warning: under 5 GiB free on the Mac')
    try:
        info = api(home, '/info')
    except (ConnectionRefusedError, FileNotFoundError):
        print('Start Vial for guest and project usage.')
        return
    print(f"Guest free {info['VialFreeBytes']/GIB:.2f} GiB")
    for warning in info.get('Warnings') or []:
        print(warning)
    print('PROJECT  WRITABLE_BYTES  VOLUME_BYTES')
    for name, (written, volumes) in sorted(project_usage(home).items()):
        print(name, written, volumes)
    print('Shared images and build cache are reported separately by docker system df.')


def tool(name, *args, accept=(0,)):
    binary = Path('/opt/homebrew/opt/e2fsprogs/sbin') / name
    if not binary.exists():
        binary = shutil.which(name)
    require(binary, 'Install the offline disk tools with brew install e2fsprogs')
    result = subprocess.run([binary, *args], capture_output=True, text=True, env={**os.environ, 'LC_ALL': 'C'})
    require(result.returncode in accept, f'{name} failed. {result.stdout[-800:]} {result.stderr[-400:]}')
    return result.stdout


def change(home, args):
    if not args.operation:
        return report(home)
    with offline(home) as disk, tempfile.TemporaryDirectory(dir=home) as tmp:
        staged = Path(tmp) / 'data.img'
        before = disk.stat()
        if args.operation == 'grow':
            require(before.st_size < args.gib*GIB <= 1024*GIB, 'Choose a larger disk up to 1024 GiB')
            require(subprocess.run(['/bin/cp', '-c', disk, staged]).returncode == 0, 'Could not clone VM disk')
            tool('e2fsck', '-fn', staged)
            tool("e2fsck", "-fp", staged, accept=(0, 1))
            with staged.open('r+b') as f:
                f.truncate(args.gib * GIB)
            tool('resize2fs', staged)
        else:
            tool('e2fsck', '-fn', disk)
            tool('e2image', '-ra', disk, staged)
            require(staged.stat().st_size == before.st_size, 'Compaction changed the disk size')
        tool('e2fsck', '-fn', staged)
        sync(staged)
        saved = (before.st_blocks - staged.stat().st_blocks) * 512
        if args.operation == 'reclaim' and saved <= 0:
            print('No space to reclaim')
            return
        os.replace(staged, disk)
        sync(home)
        if args.operation == 'grow':
            print(f'Grew disk to {args.gib} GiB')
        else:
            print(f'Reclaimed {saved} allocated bytes from the active image')


def register(commands):
    command = commands.add_parser('disk')
    command.set_defaults(function=change)
    ops = command.add_subparsers(dest='operation')
    ops.add_parser('grow').add_argument('gib', type=int)
    ops.add_parser('reclaim')
