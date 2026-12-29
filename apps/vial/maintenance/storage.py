"""Offline disk operations and the Docker transport shared by maintenance commands."""

import contextlib
import errno
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import uuid


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sync(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


@contextlib.contextmanager
def offline(home, allow_missing=False):
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    disk = home / 'data.img'
    with contextlib.ExitStack() as stack:
        lock = stack.enter_context((home / '.maintenance').open('a'))
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if not allow_missing or os.path.lexists(disk):
                require(stat.S_ISREG(disk.lstat().st_mode), 'Expected a regular data disk')
                handle = stack.enter_context(disk.open('rb'))
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError('Disk in use. Stop Vial and wait for other maintenance to finish.')
        require(not (home / 'upgrade-pending').exists(), 'Run vial start to resolve a pending upgrade first')
        yield disk


def sparse_copy(source, target=None):
    """Hash the logical length and nonzero 1 MiB blocks. Ignore physical hole placement."""
    size = source.stat().st_size
    block = 1024 * 1024
    digest = hashlib.sha256(size.to_bytes(8, 'big'))
    with contextlib.ExitStack() as stack:
        src = stack.enter_context(source.open('rb', buffering=0))
        if target:
            dst = stack.enter_context(target.open('xb'))
            dst.truncate(size)
        offset = 0
        zeros = bytes(block)
        while offset < size:
            try:
                offset = os.lseek(src.fileno(), offset, os.SEEK_DATA) // block * block
            except OSError as exc:
                if exc.errno == errno.ENXIO:
                    break
                if exc.errno not in (errno.EINVAL, errno.ENOTSUP):
                    raise
            data = os.pread(src.fileno(), block, offset)
            require(len(data) == min(block, size-offset) and data, 'Short read during backup')
            if data != zeros[:len(data)]:
                digest.update(offset.to_bytes(8, 'big'))
                digest.update(data)
                if target:
                    dst.seek(offset)
                    dst.write(data)
            offset += block
        if target:
            dst.flush()
            os.fsync(dst.fileno())
    return digest.hexdigest()


def docker(home, *args, **opts):
    env = {k: v for k, v in os.environ.items() if k not in
           ('DOCKER_HOST', 'DOCKER_CONTEXT', 'DOCKER_TLS_VERIFY', 'DOCKER_CERT_PATH')}
    cli = shutil.which('docker') or home / 'bin/docker'
    result = subprocess.run([cli, '--host', f'unix://{home}/run/docker.sock', *args],
                            env=env, stderr=subprocess.PIPE, **{'stdout': subprocess.PIPE, **opts})
    if result.returncode:
        raise ValueError(result.stderr.decode(errors='replace').strip() or 'Docker command failed')
    return result.stdout


def volume(home, name, payload, restore):
    require(re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9_.-]+', name), 'Invalid volume name')
    names = docker(home, 'volume', 'ls', '-q').decode().splitlines()
    if restore:
        require(name not in names, 'Restore to a new volume name')
        docker(home, 'volume', 'create', name)
    else:
        require(name in names, 'No such volume')
        info = json.loads(docker(home, 'volume', 'inspect', name))[0]
        require(info['Driver'] == 'local' and not info.get('Options'), 'Only local disk volumes are supported')
        require(not docker(home, 'ps', '-q', '--filter', 'volume='+name).strip(),
                'Stop containers using this volume before backup')
    mount = f'type=volume,source={name},target=/volume,volume-nocopy' + ('' if restore else ',readonly')
    args = ['run', '--rm', '-i', '--network', 'none', '--mount', mount, 'alpine:3.22', 'tar', '-C', '/volume']
    try:
        with payload.open('rb' if restore else 'xb') as stream:
            if restore:
                docker(home, *args, '-xpf', '-', stdin=stream)
            else:
                docker(home, *args, '-cf', '-', '.', stdout=stream, stdin=subprocess.DEVNULL)
                os.fsync(stream.fileno())
    except Exception:
        if restore:
            docker(home, 'volume', 'rm', name)
        raise


def backup(home, args):
    folder = args.directory.absolute()
    require(not os.path.lexists(folder), 'Choose a new backup directory')
    with tempfile.TemporaryDirectory(dir=folder.parent) as tmp:
        staging = Path(tmp)
        kind = 'volume' if args.volume else 'disk'
        if args.volume:
            payload = staging / 'volume.tar'
            volume(home, args.volume, payload, False)
            checksum = sparse_copy(payload)
        else:
            payload = staging / 'data.img'
            with offline(home) as disk:
                marker = home / 'storage-version'
                version = int(marker.read_text()) if marker.exists() else 0
                require(version in (0, 1), 'Unknown storage format')
                checksum = sparse_copy(disk, payload)
        meta = dict(version=1, storage=0 if args.volume else version, kind=kind, volume=args.volume, checksum=checksum)
        manifest = staging / 'manifest.json'
        manifest.write_text(json.dumps(meta) + '\n')
        sync(manifest)
        sync(staging)
        staging.rename(folder)
        sync(folder.parent)
    print(f'Backed up {kind} to {folder}')


def install(home, staged):
    disk = home / 'data.img'
    sync(staged)
    if disk.exists():
        previous = home / ('previous-' + uuid.uuid4().hex + '.img')
        os.link(disk, previous)
        sync(home)
        print(f'Previous disk retained at {previous}')
    os.replace(staged, disk)
    sync(home)


def restore(home, args):
    meta = json.loads((args.directory / 'manifest.json').read_text())
    require(meta['version'] == 1 and meta['kind'] in ('disk', 'volume'), 'Unsupported backup format')
    is_volume = meta['kind'] == 'volume'
    payload = args.directory / ('volume.tar' if is_volume else 'data.img')
    require(stat.S_ISREG(payload.lstat().st_mode), 'Expected a regular backup file')
    if args.verify or is_volume:
        require(sparse_copy(payload) == meta['checksum'], 'Backup checksum mismatch')
        if args.verify:
            print('Backup checksum verified')
            return
        require(args.volume and not args.replace, 'Use --volume NEW_NAME to restore a volume')
        volume(home, args.volume, payload, True)
    else:
        require(not args.volume, 'Expected a volume backup')
        with offline(home, allow_missing=True) as disk, tempfile.TemporaryDirectory(dir=home) as tmp:
            require(not disk.exists() or args.replace, 'Use --replace to retain and replace the existing disk')
            staged = Path(tmp) / 'data.img'
            require(sparse_copy(payload, staged) == meta['checksum'], 'Backup checksum mismatch')
            with staged.open('rb') as data:
                data.seek(1080)
                require(data.read(2) == b'\x53\xef', 'Expected an ext4 disk')
            require(meta.get('storage', 0) in (0, 1), 'Unsupported disk version')
            # An unmarked restore follows the same guarded path as a legacy VM.
            (home / 'storage-version').unlink(missing_ok=True)
            install(home, staged)
    print('Restore complete')
