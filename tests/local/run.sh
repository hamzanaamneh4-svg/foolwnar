#!/usr/bin/env bash
# يشغّل Postgres مؤقت، يطبّق الهجرات والبذور، ثم الاختبارات
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BIN=$(ls -d /usr/lib/postgresql/*/bin | tail -1)
D=$(mktemp -d); trap '$BIN/pg_ctl -D $D/db stop -m immediate >/dev/null 2>&1; rm -rf $D' EXIT
$BIN/initdb -D $D/db -U postgres -A trust >/dev/null
$BIN/pg_ctl -D $D/db -o "-k $D -p 54329 -c listen_addresses=''" -l $D/log start -w >/dev/null
P="psql -o /dev/null -h $D -p 54329 -U postgres -d postgres -v ON_ERROR_STOP=1 -q"
$P -f "$ROOT/tests/local/shim.sql"
for f in "$ROOT"/supabase/migrations/*.sql "$ROOT"/supabase/seed/*.sql; do $P -f "$f"; done
$P -f "$ROOT/tests/local/test.sql"
