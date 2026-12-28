"""Write Make prerequisites for Vial's local Blood entry points."""

import re
from pathlib import Path


def packages():
    # Vial manifests use literal member globs and Dep { name: "..." }.
    # Remote dependencies and toolchain changes are covered by package.lock
    # and workspace.blood for every program.
    members = re.search(r'members:\s*\[([^]]+)\]', Path('workspace.blood').read_text())
    for glob in re.findall(r'"([^"]+)"', members[1]):
        for manifest in sorted(Path('.').glob(glob + '/package.blood')):
            text = manifest.read_text()
            name = re.search(r'\bname:\s*"([^"]+)"', text)[1]
            deps = re.findall(r'\bDep\s*\{\s*name:\s*"([^"]+)"', text)
            yield name, manifest.parent, deps, 'entry:' in text


def emit():
    graph = {name: (folder, deps, entry) for name, folder, deps, entry in packages()}
    for name, (_, _, entry) in sorted(graph.items()):
        if not entry:
            continue
        pending = [name]
        seen = set()
        while pending:
            dep = pending.pop()
            if dep in seen or dep not in graph:
                continue
            seen.add(dep)
            pending.extend(graph[dep][1])
        # Directories track file additions and deletions. Wildcards also let
        # make -W exercise transitive rebuilds without touching the checkout.
        folders = ' '.join(str(graph[dep][0]) for dep in sorted(seen))
        print(f'build/{name}: workspace.blood package.lock {folders} '
              f'$(filter-out %_tests.blood,$(wildcard $(addsuffix /*.blood,{folders})))')


if __name__ == '__main__':
    emit()
