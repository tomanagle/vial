#!/bin/sh
# Checks one disk as a power cut would have left it, for tests/power.sh. replay.c says which in DISK, and what it is in CUT.
at=/t/mount.$WORKER; db=/t/db.$WORKER; log=/t/log.$WORKER; ok=0
wrong() { echo "WRONG $CUT: $1"; ok=1; }
is_named() { [ "$(sha256sum <"$1" | cut -c 1-64)" = "$(basename "$1")" ] || wrong "$1 has something else in it, and $(wc -c <"$1") bytes"; }
mkdir -p "$at" "$db"
if ! mount -t ext4 -o loop,noinit_itable "$DISK" "$at"; then wrong "Linux can't mount it"; exit 1; fi

# Files that were written with care.
said=$(/tools/ledger check "$at/volumes/ledger/_data") || wrong "$said"
echo "$said" | tail -1 >>/t/entries

# What Vial itself knows about images, containers, networks and volumes.
for f in $(find "$at/images" "$at/containers" "$at/networks" "$at/volumes" -maxdepth 2 -name '*.json'); do
  case $(tr -d '\0' <"$f" | tail -c 1) in '}' | ']') ;; *) wrong "$f is broken: $(wc -c <"$f") bytes" ;; esac
  [ "$(tr -d '\0' <"$f" | wc -c)" = "$(wc -c <"$f")" ] || wrong "$f has zeros"
done
twice=$(cat "$at"/images/*.json | jq -r '.names[]' | sort | uniq -d); [ -z "$twice" ] || wrong "two images are $twice"
for f in $(cat "$at"/images/*.json | jq -r '.manifest, .config' | sort -u | cut -d : -f 2); do is_named "$at/images/documents/$f"; done
for layer in $(cat "$at"/images/*.json | jq -r '.layers[]' | sort -u | cut -d : -f 2); do
  [ -s "$at/layers/$layer/archive" ] && [ -s "$at/layers/$layer/size" ] || wrong "layer $layer isn't whole"
  [ ! -d "$at/layers/$layer/files/sums" ] || { echo layer >>/t/layers; for f in "$at/layers/$layer/files/sums"/*; do is_named "$f"; done; }
done
# Files of an image that containers have changed. Each copy has to be whole, or not be there at all.
copies=0
for f in "$at"/containers/*/upper/named/*; do [ -f "$f" ] || continue; copies=$((copies + 1)); is_named "$f"; done
echo $copies >>/t/copies
# Translations of Intel programs. A file has its size at 16. One that's cut short isn't used, but the others have to be whole:
# there is never as much as 4 KB of nothing in them.
for f in "$at"/translations/*-*; do
  [ -e "$f" ] && [ "$(od -An -tu4 -j16 -N4 "$f" | tr -d ' ')" = "$(stat -c %s "$f")" ] || continue
  echo whole >>/t/translations
  [ "$(od -An -v -tx8 -w4096 "$f" | grep -c '^[ 0]*$')" = 0 ] || wrong "$f has zeros"
done

# A database that was busy. It takes longer, so not each time.
if [ $((NUMBER % 4)) = 0 ]; then
  data=$at/volumes/db/_data; chown postgres "$db"; rm -f "$db/log"
  if su postgres -c "pg_ctl -D '$data' -l '$db/log' -o \"-k $db -c listen_addresses='' -c fsync=off -c logging_collector=off -c log_destination=stderr\" -t 60 -w start" >"$log" 2>&1; then
    got=$(su postgres -c "psql -h $db -U postgres -At -c 'with done as (select coalesce(sum(delta), 0) from pgbench_history) select (select sum(abalance) from pgbench_accounts) = (table done), (select sum(bbalance) from pgbench_branches) = (table done), (select sum(tbalance) from pgbench_tellers) = (table done), (select count(*) from pgbench_accounts), (select count(*) from pgbench_history)'" 2>&1)
    case $got in "t|t|t|200000|"*) echo "${got##*|}" >>/t/transactions ;; *) wrong "the database says $got" ;; esac
    su postgres -c "pg_ctl -D '$data' -m immediate -w stop" >/dev/null 2>&1
  else
    wrong "the database doesn't start: $(grep -v "LOG:" "$db/log" | head -5)"
  fi
fi

umount "$at" || wrong "umount"
if ! e2fsck -fn "$DISK" >"$log" 2>&1; then wrong "the file system: $(grep -v '^Pass\|^e2fsck' "$log" | head -5)"; fi
exit $ok
