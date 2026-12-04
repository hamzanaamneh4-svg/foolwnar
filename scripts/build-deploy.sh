#!/usr/bin/env bash
# يبني dist/deploy.sql: كل الهجرات + البذور + توليد مفتاح التشفير داخل Vault، في معاملة واحدة.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/dist/deploy.sql"
{
  echo "-- فول ونار — ملف النشر الكامل لـ Supabase (الهجرات + البيانات الأساسية). يُشغَّل مرة واحدة على قاعدة فارغة."
  echo "begin;"
  for f in "$ROOT"/supabase/migrations/*.sql "$ROOT"/supabase/seed/*.sql; do
    echo; echo "-- ===== ${f#$ROOT/} ====="; cat "$f"
  done
  echo
  echo "-- مفتاح التشفير: يُولَّد داخل Supabase ولا يمر على أحد"
  echo "select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'pii_key', 'مفتاح تشفير البيانات الشخصية — خذ نسخة منه واحفظها خارج Supabase');"
  echo "commit;"
} > "$OUT"
echo "built $OUT ($(wc -c < "$OUT") bytes)"
