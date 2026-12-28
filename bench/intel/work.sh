#!/bin/bash
# Prints how long each of these takes, as a name, a tab, and milliseconds.
cd /tmp || exit 1
starts() { printf '%s\t%s\n' "$1" "$(/b/spawn "${@:2}")"; }
starts "a program that only exits" 200 /b/small
starts "true" 100 /bin/true
starts "bash -c 'echo \$((1+1))'" 50 bash -c 'echo $((1+1))'
starts "perl -e 'print 1'" 50 perl -e 'print 1'
starts "git --version" 50 git --version
starts "python3 -c 'print(1)'" 20 python3 -c 'print(1)'
starts "node -e 'console.log(1)'" 10 node -e 'console.log(1)'
starts "gcc with a program of 2 lines" 5 gcc -O2 -o /tmp/hello /b/hello.c
starts "bash that starts 200 programs" 3 bash -c 'for i in $(seq 200); do /bin/true; done'
starts "Python counts" 1 python3 /b/loop.py
starts "Node.js sorts 2 million objects" 1 node /b/work.js
starts "gcc with 1,500 functions" 1 gcc -O2 -c /b/big.c -o /dev/null
starts "SQLite with 500,000 rows" 1 python3 /b/sql.py
starts "xz packs 12 MB" 1 xz -3 -T1 -c /b/text
starts "matrices and sines" 1 /b/numbers
