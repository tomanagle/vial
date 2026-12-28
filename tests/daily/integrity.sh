#!/bin/bash
. "$(dirname "$0")/lab.sh"
. tests/test_vm.sh
cp tests/daily/apps/compose.yaml "$lab/compose.yaml"
c() { d compose -f "$lab/compose.yaml" -p integrity "$@"; }
pg() { c exec -T postgres psql -U postgres -At -v ON_ERROR_STOP=1 -c "$1"; }
mysql() { c exec -T -e MYSQL_PWD=local mysql mysql -uwordpress -N wordpress -e "$1"; }
redis() { c exec -T redis redis-cli --raw "$@"; }
up() {
  c up -d --wait --wait-timeout 150 mysql redis postgres
  for n in {1..60}; do
    if pg 'SELECT 1' >/dev/null 2>&1 && [ "$(redis ping)" = PONG ]; then return; fi
    sleep 1
  done
  return 1
}
up
pg 'CREATE TABLE records (id int PRIMARY KEY, payload text)'
mysql 'CREATE TABLE records (id int PRIMARY KEY, payload text) ENGINE=InnoDB'
write_batch() {
  local id=$1
  pg "INSERT INTO records VALUES ($id, 'record$id')" >/dev/null
  mysql "INSERT INTO records VALUES ($id, 'record$id')"
  test "$(redis set "key$id" "record$id")" = OK
}
for i in {1..12}; do write_batch "$i" & jobs[$i]=$!; done
for pid in "${jobs[@]}"; do wait "$pid"; done
pid=$(test_vm_pid)
# Take the VM down while a schema change and a write are uncommitted.
pg "BEGIN; ALTER TABLE records ADD COLUMN pending int; INSERT INTO records VALUES (13,'partial'); SELECT pg_sleep(90); COMMIT" >"$lab/migration" 2>&1 &
migration=$!
for n in {1..100}; do
  if [ "$(pg "SELECT count(*) FROM pg_stat_activity WHERE wait_event='PgSleep'")" = 1 ]; then break; fi
  sleep .1
done
test "$(pg "SELECT count(*) FROM pg_stat_activity WHERE wait_event='PgSleep'")" = 1
kill -KILL "$pid"
wait "$migration" && exit 1
for i in {1..100}; do kill -0 "$pid" 2>/dev/null || break; sleep .1; done
start_lab
up
test "$(pg "SELECT count(*) FROM records WHERE payload='record'||id")" = 12
test "$(pg "SELECT count(*) FROM information_schema.columns WHERE table_name='records' AND column_name='pending'")" = 0
test "$(pg 'SELECT count(*) FROM records')" = 12
test "$(mysql "SELECT count(*) FROM records WHERE payload=CONCAT('record',id)")" = 12
mysql 'CHECK TABLE records' | grep OK
for i in {1..12}; do test "$(redis get "key$i")" = "record$i"; done
write_batch 13
pg 'ALTER TABLE records ADD COLUMN pending int'
c down -v
up
test "$(pg "SELECT to_regclass('public.records') IS NULL")" = t
test -z "$(mysql 'SHOW TABLES LIKE "records"')"
test "$(redis dbsize)" = 0
echo "ok: three stores survived the VM crash and recreated volumes are empty"
c down -v
