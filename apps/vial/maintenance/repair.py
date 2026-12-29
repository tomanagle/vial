"""Inspect ext4 and the engine inventory without mounting the guest disk."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

from disk import tool
from storage import install, offline, require, restore


def entries(disk, folder):
    output = tool('debugfs', '-R', 'ls -p /' + folder, disk)
    require('/.//' in output, f'Could not list /{folder}')
    result = {}
    for line in output.splitlines():
        if not line:
            continue
        fields = line.split('/')
        require(len(fields) >= 8, f'Invalid directory entry in /{folder}')
        name = fields[5]
        if name in ('.', '..', ''):
            continue
        require(re.fullmatch(r'[a-zA-Z0-9_.-]+', name), f'Unexpected name in /{folder}')
        result[name] = (fields[2], int(fields[6] or '0'))
    return result


def record(disk, folder, name, listing):
    mode, size = listing[name]
    require(mode.startswith('10') and 0 < size <= 64*1024*1024, 'Invalid record type or length')
    data = json.loads(tool('debugfs', '-R', f'cat /{folder}/{name}', disk))
    require(isinstance(data, dict), 'Expected an object')
    return data


def inspect(disk):
    tool('e2fsck', '-fn', disk)
    optional = set()
    refs = set()
    owners = {}
    problems = []
    count = 0
    for kind in ('images', 'networks', 'containers', 'volumes'):
        listing = entries(disk, kind)
        for item, (mode, _) in listing.items():
            if kind == 'images' and item == '.names':
                problems.append('Pending image journal. Restart Vial to replay it before repair.')
            if kind in ('images', 'networks') and not item.endswith('.json'):
                continue
            if kind == 'containers' and re.fullmatch('new-[a-f0-9]{64}', item):
                print('Unfinished creation', item)
                continue
            try:
                if kind in ('containers', 'volumes'):
                    require(mode.startswith('04'), 'Expected a directory')
                    path = kind + '/' + item
                    data = record(disk, path, kind[:-1]+'.json', entries(disk, path))
                    require(data['name' if kind == 'volumes' else 'id'] == item, 'Identity mismatch')
                else:
                    data = record(disk, kind, item, listing)
                    require(data['id'].removeprefix('sha256:') == item[:-5], 'Identity mismatch')
                if kind == 'images':
                    for tag in data['names']:
                        require(tag not in owners, 'Duplicate tag owner')
                        owners[tag] = item
                if kind in ('images', 'containers'):
                    optional.update(d.removeprefix('sha256:') for d in data.get('others', []))
                    for obj in [data, *data.get('more', [])]:
                        for digest in obj['layers']:
                            require(re.fullmatch('sha256:[a-f0-9]{64}', digest), 'Invalid layer digest')
                            refs.add(digest[7:])
                count += 1
            except (ValueError, KeyError, TypeError, AttributeError) as error:
                problems.append(f'Invalid /{kind}/{item} ({error})')
    found = set(entries(disk, 'layers'))
    problems.extend('Missing layer ' + name for name in sorted(refs - found))
    print(f'Checked {count} metadata records')
    if not problems:
        for name in sorted(found - refs - optional):
            print('Potential orphan layer', name)
    for problem in problems:
        print(problem)
    require(not problems, 'Preserve the disk. Use --recover DIR with a known good whole-VM backup.')


def repair(home, args):
    if args.recover:
        restore(home, argparse.Namespace(directory=args.recover, volume=None, replace=True, verify=False))
        return
    with offline(home) as disk:
        if not args.fix_filesystem:
            return inspect(disk)
        with tempfile.TemporaryDirectory(dir=home) as tmp:
            staged = Path(tmp) / 'data.img'
            require(subprocess.run(['/bin/cp', '-c', disk, staged]).returncode == 0, 'Clone failed')
            tool('e2fsck', '-fp', staged, accept=(0, 1))
            inspect(staged)
            install(home, staged)


def register(commands):
    command = commands.add_parser('repair')
    command.set_defaults(function=repair)
    mode = command.add_mutually_exclusive_group()
    mode.add_argument('--fix-filesystem', action='store_true')
    mode.add_argument('--recover', type=Path)
