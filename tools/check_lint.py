"""Fail on Blood lint advice for workspace members, keeping dependency output visible."""

import re
import subprocess
import sys

from blood_deps import packages


def main():
    local = {name for name, _, _, _ in packages()}
    result = subprocess.run([*sys.argv[1:], 'lint'], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    print(result.stdout, end='')
    if result.returncode:
        return result.returncode
    # Blood 0.0.19 reports some diagnostics with a filename, others
    # with just a symbol. Both carry the qualified name in parentheses.
    findings = re.findall(r'advice lint\[[^]]+\] \((\w+)\.', result.stdout)
    count = sum(name in local for name in findings)
    print(f'Workspace lint advisories: {count}')
    return int(count != 0)


if __name__ == '__main__':
    sys.exit(main())
