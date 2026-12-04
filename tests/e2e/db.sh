#!/usr/bin/env bash
# بيجهّز قاعدة محلية لاختبار الواجهات: نفس الهجرات والبذور + موظفين تجريبيين.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BIN=$(ls -d /usr/lib/postgresql/*/bin | tail -1)
D=/tmp/fn-e2e
if [ "${1:-}" = stop ]; then $BIN/pg_ctl -D $D/db stop -m immediate >/dev/null 2>&1 || true; rm -rf $D; exit 0; fi
rm -rf $D; mkdir -p $D
$BIN/initdb -D $D/db -U postgres -A trust >/dev/null
$BIN/pg_ctl -D $D/db -o "-k $D -p 54330 -c listen_addresses=''" -l $D/log start -w >/dev/null
P="psql -o /dev/null -h $D -p 54330 -U postgres -d postgres -v ON_ERROR_STOP=1 -q"
$P -f "$ROOT/tests/local/shim.sql"
for f in "$ROOT"/supabase/migrations/*.sql "$ROOT"/supabase/seed/*.sql; do $P -f "$f"; done
$P -f "$ROOT/tests/e2e/fixtures.sql"
# الاختبار نفسه بيشغّل postgres كعملية تابعة له (cashier.e2e.js)
$BIN/pg_ctl -D $D/db stop -m fast >/dev/null
chmod a+rwx $D
echo "e2e db prepared in $D"
