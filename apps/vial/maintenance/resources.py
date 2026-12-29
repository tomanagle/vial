"""Configure defaults between boots and report per-project runtime counters."""

import json

from disk import api, project_usage
from storage import offline, require
from upgrade import write_marker


DEFAULTS = dict(log_mib=0, log_files=1, cache_mb=0, reclaim_seconds=30)


def resources(home, args):
    config = home / 'resources.json'
    if args.action == 'set':
        with offline(home, allow_missing=True):
            current = json.loads(config.read_text()) if config.exists() else DEFAULTS.copy()
            for key in DEFAULTS:
                value = getattr(args, key)
                if value is not None:
                    current[key] = value
            for key, low, high in [('log_mib', 0, 1048576), ('log_files', 1, 64),
                                   ('cache_mb', 0, 1048576), ('reclaim_seconds', 5, 3600)]:
                require(low <= current[key] <= high, f'{key} must be between {low} and {high}')
            write_marker(config, json.dumps(current, sort_keys=True))
        print('Saved resource defaults for the next start')
        return
    print('Defaults', config.read_text().strip() if config.exists() else json.dumps(DEFAULTS))
    try:
        overview = api(home, '/vial/overview')
    except (FileNotFoundError, ConnectionRefusedError):
        print('Start Vial to see project usage.')
        return
    sizes = project_usage(home)
    print('PROJECT  CONTAINERS  MEMORY_BYTES  CPU_SECONDS  WRITABLE_BYTES  VOLUME_BYTES')
    for project in overview['Projects']:
        containers = project['Containers']
        key = project['Key'] if project['Composed'] else containers[0]['Name']
        memory = sum(c['Memory'] for c in containers)
        cpu = sum(c['Worked'] for c in containers)/1e9
        usage = sizes.pop(key, (0, 0)) if project['Composed'] else ('-', '-')
        print(key, len(containers), memory, f'{cpu:.3f}', *usage)
    for name, usage in sizes.items():
        print(name, '-', '-', '-', *usage)


def register(commands):
    command = commands.add_parser('resources')
    command.set_defaults(function=resources)
    update = command.add_subparsers(dest='action').add_parser('set')
    for key in DEFAULTS:
        update.add_argument('--' + key.replace('_', '-'), type=int)
