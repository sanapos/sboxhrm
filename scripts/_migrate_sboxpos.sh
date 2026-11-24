#!/bin/bash
# Chay cac script SQL liet ke trong sboxpos-migrations.txt tren CSDL sboxpos.com.
#
# Chay tren server, tu goi do deploy-sboxpos-server.ps1 day len:
#   bash /root/sbox_migrations/_migrate_sboxpos.sh /root/sbox_migrations
#
# Nguyen tac: KHONG bao gio bo qua im lang. Mot script loi -> exit 1 -> deploy dung.
# Day la cho EF MigrateAsync that bai nhung ZKTecoDbInitializer bat loi roi di tiep,
# va la cach add_pos_print_multi_route.sql bi mat tren may chu nay ca thang.
set -uo pipefail

SRC="${1:-$(cd "$(dirname "$0")" && pwd)}"
MANIFEST="$SRC/sboxpos-migrations.txt"
PG_CONTAINER="${PG_CONTAINER:-zkteco_postgres}"
PG_DB="${PG_DB:-ZKTecoADMS}"
PG_USER="${PG_USER:-postgres}"

echo "=== DB migrations (container=$PG_CONTAINER db=$PG_DB src=$SRC) ==="

if [ ! -f "$MANIFEST" ]; then
  echo "FATAL: khong thay manifest $MANIFEST"
  exit 1
fi

if ! docker ps --format '{{.Names}}' | grep -qx "$PG_CONTAINER"; then
  echo "FATAL: container postgres '$PG_CONTAINER' khong chay - khong migrate duoc."
  exit 1
fi

psql_q() {
  docker exec "$PG_CONTAINER" psql -U "$PG_USER" -d "$PG_DB" -t -A -F'|' -c "$1" 2>&1 | tr -d ' \r'
}

# CSDL moi tinh: de EF bootstrap dung bang, cac script o day can bang Stores da co.
has_stores="$(psql_q "SELECT count(*) FROM information_schema.tables WHERE table_name = 'Stores';")"
if [ "$has_stores" != "1" ]; then
  echo "CSDL con trong (chua co bang Stores) -> bo qua SQL migrations, EF se tao luoc do."
  exit 0
fi

docker exec "$PG_CONTAINER" mkdir -p /tmp/sboxmig >/dev/null 2>&1 || true

applied=0
fail_count=0
fail_list=""

while IFS= read -r raw || [ -n "$raw" ]; do
  line="${raw%%#*}"
  line="$(printf '%s' "$line" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  [ -n "$line" ] || continue

  base="$(basename "$line")"
  f="$SRC/sql/$base"
  if [ ! -f "$f" ]; then
    echo "--- $base: THIEU trong goi migration"
    fail_count=$((fail_count + 1))
    fail_list="$fail_list $base(thieu)"
    continue
  fi

  echo "--- $base"
  if ! docker cp "$f" "$PG_CONTAINER:/tmp/sboxmig/$base" >/dev/null 2>&1; then
    echo "    FAIL docker cp"
    fail_count=$((fail_count + 1))
    fail_list="$fail_list $base(cp)"
    continue
  fi

  if out="$(docker exec "$PG_CONTAINER" psql -U "$PG_USER" -d "$PG_DB" \
              -v ON_ERROR_STOP=1 -f "/tmp/sboxmig/$base" 2>&1)"; then
    # In du dong de thay script co lam gi that khong. Luu y: NOTICE di theo stderr,
    # cac dong CREATE/ALTER theo stdout, nen THU TU giua chung khong dang tin - doc
    # theo co/khong co NOTICE "already exists, skipping", khong doc theo vi tri.
    printf '%s\n' "$out" | tail -14 | sed 's/^/    /'
    echo "    OK"
    applied=$((applied + 1))
  else
    printf '%s\n' "$out" | tail -25 | sed 's/^/    /'
    echo "    FAIL"
    fail_count=$((fail_count + 1))
    fail_list="$fail_list $base"
  fi
done < "$MANIFEST"

# Bat buoc kiem lai dung cai da hong thang 11/2026: vai tro may in phai la chi muc
# 3 cot, va rang buoc 2 cot doi cu phai khong con. Sai la POS 409 khi luu vai Bao bep.
echo "=== Kiem lai luoc do vai tro may in ==="
inv="$(psql_q "SELECT (SELECT count(*) FROM pg_indexes WHERE indexname = 'IX_PosPrinterDocumentRoutes_StoreId_DocumentType_PrinterId'), (SELECT count(*) FROM pg_constraint WHERE conname = 'PosPrinterDocumentRoutes_StoreId_DocumentType_key');")"
echo "chi muc 3 cot | rang buoc 2 cot doi cu = $inv"
if [ "$inv" = "1|0" ]; then
  echo "    OK"
else
  echo "    FAIL: mong doi 1|0. Con rang buoc 2 cot thi may in thu hai xin vai Bao bep se 409."
  fail_count=$((fail_count + 1))
  fail_list="$fail_list kiem-vai-tro-may-in"
fi

if [ "$fail_count" -gt 0 ]; then
  echo "=== MIGRATIONS LOI ($fail_count):$fail_list ==="
  exit 1
fi

echo "=== MIGRATIONS OK ($applied script) ==="
