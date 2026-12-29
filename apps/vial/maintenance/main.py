"""Entry point for the bundled Vial maintenance commands. Run via the CLI."""

import argparse
import os
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import storage
import disk
import repair
import resources
import diagnostics
import upgrade


def main():
    os.umask(0o077)
    home = Path(sys.argv[1])
    parser = argparse.ArgumentParser(prog='vial')
    commands = parser.add_subparsers(required=True)
    disk.register(commands)
    repair.register(commands)
    resources.register(commands)
    diagnostics.register(commands)
    for name, function in [('backup', storage.backup), ('restore', storage.restore)]:
        command = commands.add_parser(name)
        command.add_argument('directory', type=Path)
        command.add_argument('--volume')
        if name == 'restore':
            command.add_argument('--replace', action='store_true')
            command.add_argument('--verify', action='store_true')
        command.set_defaults(function=function)
    migration = commands.add_parser('migrate')
    migration.add_argument('phase', choices=['prepare', 'finish', 'abort'])
    migration.set_defaults(function=upgrade.migrate)
    args = parser.parse_args(sys.argv[2:])
    args.function(home, args)


if __name__ == '__main__':
    try:
        main()
    except (OSError, KeyError, TypeError, ValueError) as error:
        sys.exit(str(error))
