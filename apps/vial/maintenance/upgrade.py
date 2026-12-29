"""Version zero is an unmarked legacy disk. Version one uses durable records."""

import os
import re
import subprocess
import uuid

from storage import require, sync

VERSION = 1


def write_marker(path, value):
    new = path.with_name('.marker-' + uuid.uuid4().hex)
    new.write_text(value + '\n')
    sync(new)
    os.replace(new, path)
    sync(path.parent)


def migrate(home, args):
    # The caller holds .maintenance until the new engine answers or exits.
    disk = home / 'data.img'
    current = home / 'storage-version'
    pending = home / 'upgrade-pending'
    if args.phase == 'finish':
        write_marker(current, str(VERSION))
        pending.unlink(missing_ok=True)
        sync(home)
        return
    if pending.exists():
        name = pending.read_text().strip()
        require(re.fullmatch(r'pre-upgrade-[0-9a-f]{32}\.img', name), 'Invalid upgrade marker')
        snapshot = home / name
        require(snapshot.is_file() and not snapshot.is_symlink(), 'Missing upgrade snapshot')
        # A crash between publication and removing the marker is harmless.
        if not current.exists():
            failed = home / ('failed-' + uuid.uuid4().hex + '.img')
            os.link(disk, failed)
            sync(home)
            restored = home / ('.restoring-' + uuid.uuid4().hex)
            require(subprocess.run(['/bin/cp', '-c', snapshot, restored]).returncode == 0, 'Rollback clone failed')
            sync(restored)
            os.replace(restored, disk)
            sync(home)
            print(f'Rolled back the interrupted upgrade. Attempt retained at {failed}')
        pending.unlink()
        sync(home)
        if not current.exists():
            snapshot.unlink()
    if args.phase == 'abort':
        return
    if current.exists():
        require(current.read_text().strip() == str(VERSION), 'Unknown disk format. Use a compatible Vial build.')
        return
    name = 'pre-upgrade-' + uuid.uuid4().hex + '.img'
    snapshot = home / name
    require(subprocess.run(['/bin/cp', '-c', disk, snapshot]).returncode == 0,
            'Could not snapshot the previous disk. Upgrade cancelled.')
    sync(snapshot)
    write_marker(pending, name)
    print(f'Upgrading legacy storage. Snapshot retained at {snapshot}')
