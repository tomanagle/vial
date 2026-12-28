#!/bin/sh
set -eu
psql -v ON_ERROR_STOP=1 -c 'CREATE TABLE IF NOT EXISTS messages (id serial PRIMARY KEY, body text NOT NULL)'
while true; do
  message=$(psql -At -v ON_ERROR_STOP=1 -c 'SELECT body FROM messages ORDER BY id DESC LIMIT 1')
  printf 'v1 %s\n' "$message" >/output/next
  mv /output/next /output/latest
  sleep 1
done
