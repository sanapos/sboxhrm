#!/bin/bash
# Sao lưu tự động + cấu hình an toàn cho PostgreSQL trên máy chủ SBOX. Chạy bằng root; cần sbox-db-backup.sh và
# patch_compose_db_safety.py nằm cùng thư mục.
#   install-sbox-db-safety.sh           Bước 1: cài sao lưu nhiều lần mỗi ngày, sao lưu ngay một bản, soạn cấu hình mới. KHÔNG khởi
#                                       động lại gì, các máy vẫn bán bình thường.
#   install-sbox-db-safety.sh --apply   Bước 2: khởi động lại PostgreSQL và API với cấu hình mới (ngừng khoảng 1 phút).
#                                       Có lỗi thì tự quay về cấu hình cũ.
# Không đụng container web (zkteco_flutter): tệp web chép thẳng vào đó, dựng lại là mất.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="${SBOX_ROOT:-/opt/zkteco}"
COMPOSE="$ROOT/docker-compose.prod.yml"
NEW="$ROOT/docker-compose.prod.yml.new"
BACKUP_BIN="$ROOT/bin/sbox-db-backup.sh"
CRON="${SBOX_CRON:-/etc/cron.d/sbox-db-backup}"

compose() { (cd "$ROOT" && docker compose -f "$COMPOSE" "$@"); }
psql_pg() { docker exec zkteco_postgres sh -c "psql -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\" -XAtq -c \"$1\""; }
wait_for() { # giây lệnh…
  local n=$1; shift
  while [ "$n" -gt 0 ]; do "$@" > /dev/null 2>&1 && return 0; sleep 2; n=$((n - 2)); done
  return 1
}
pg_ready() { docker exec zkteco_postgres sh -c 'pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB"' && psql_pg "select 1"; }
api_ready() { docker exec zkteco_api bash -c 'echo > /dev/tcp/localhost/7070'; }

[ -f "$COMPOSE" ] || { echo "Không thấy $COMPOSE"; exit 1; }

echo "== 1. Cài sao lưu tự động"
mkdir -p "$ROOT/bin" "$ROOT/backups" "$ROOT/gc"
install -m 755 "$HERE/sbox-db-backup.sh" "$BACKUP_BIN"
cat > "$CRON" <<CRON_EOF
# Sao lưu DB nhiều lần mỗi ngày (HOURS trong sbox-db-backup.sh) và khi Super Admin bấm «Backup toàn bộ».
* * * * * root $BACKUP_BIN tick >> $ROOT/backups/backup.log 2>&1
CRON_EOF
chmod 644 "$CRON"

# rclone chính thức, đúng phiên bản và mã kiểm ghi sẵn (bản trong kho Ubuntu 22.04 quá cũ).
RCLONE_VER=v1.76.1
RCLONE_SHA=76e009a1d5d9325eeec3f9e0f6140c48f7b06a8cc66cec4d8ce8f1024ffa6c31
if [ "$("$ROOT/bin/rclone" version 2>/dev/null | head -1)" != "rclone $RCLONE_VER" ]; then
  tmp=$(mktemp -d)
  if [ "$(uname -m)" = x86_64 ] \
    && curl -fsSL -m 300 -o "$tmp/r.zip" "https://downloads.rclone.org/$RCLONE_VER/rclone-$RCLONE_VER-linux-amd64.zip" \
    && echo "$RCLONE_SHA  $tmp/r.zip" | sha256sum -c --quiet - \
    && python3 -m zipfile -e "$tmp/r.zip" "$tmp"; then
    install -m 755 "$tmp/rclone-$RCLONE_VER-linux-amd64/rclone" "$ROOT/bin/rclone"; echo "   rclone $RCLONE_VER"
  else
    echo "   CHƯA cài được rclone — sao lưu tại máy chủ vẫn chạy, chưa đẩy được lên Google Drive"
  fi
  rm -rf "$tmp"
fi

echo "== 2. Sao lưu ngay một bản"
"$BACKUP_BIN" run
grep -q '"ok":true' "$ROOT/backups/status.json" || { echo "Sao lưu chưa đạt — dừng ở đây, chưa đổi cấu hình."; exit 1; }
"$BACKUP_BIN" list

echo "== 3. Soạn cấu hình mới"
ARGS=()
docker exec zkteco_postgres sh -c 'ls "$(pg_config --pkglibdir)/pg_stat_statements.so"' > /dev/null 2>&1 \
  || { echo "   (PostgreSQL này không có pg_stat_statements — bỏ qua mục đó)"; ARGS+=(--no-stat-statements); }
python3 "$HERE/patch_compose_db_safety.py" "$COMPOSE" "$NEW" ${ARGS[@]+"${ARGS[@]}"}
chmod --reference="$COMPOSE" "$NEW"
(cd "$ROOT" && docker compose -f "$NEW" config -q)
diff "$COMPOSE" "$NEW" | sed -E 's/([Pp]assword|PASSWORD|Secret|SECRET)([^=:;]*)[=:][^;]*/\1\2=***/g' || true

if [ "${1:-}" != "--apply" ]; then
  rm -f "$NEW"
  echo "DB_SAFETY_STEP1_OK — chưa khởi động lại gì. Lúc vắng khách chạy lại với --apply để dùng cấu hình mới."
  exit 0
fi

echo "== 4. Khởi động lại PostgreSQL và API"
exec 9> "$ROOT/backups/.lock"
flock -w 600 9 || { echo "Đang có lần sao lưu khác chạy — thử lại sau."; rm -f "$NEW"; exit 1; }
OLD="$COMPOSE.before-db-safety-$(date +%Y%m%d-%H%M%S)"
cp -p "$COMPOSE" "$OLD"
rollback() {
  echo "LỖI: $1 — quay về cấu hình cũ ($OLD)"
  cp -p "$OLD" "$COMPOSE"
  compose up -d --no-deps postgres || true
  wait_for 120 pg_ready || true
  compose up -d --no-deps zktecoadms-api || true
  wait_for 180 api_ready && echo "Đã chạy lại bằng cấu hình cũ." || echo "CẢNH BÁO: API chưa lên, kiểm tra ngay: docker logs zkteco_api"
  exit 1
}
mv "$NEW" "$COMPOSE"
compose up -d --no-deps postgres || rollback "không dựng được PostgreSQL"
wait_for 120 pg_ready || rollback "PostgreSQL không lên sau 2 phút"
compose up -d --no-deps zktecoadms-api || rollback "không dựng được API"
wait_for 180 api_ready || rollback "API không lên sau 3 phút"

echo "== 5. Kiểm tra"
if [ "$(psql_pg 'show shared_preload_libraries')" = pg_stat_statements ]; then
  psql_pg "create extension if not exists pg_stat_statements" || echo "   (chưa bật được pg_stat_statements)"
fi
for s in max_connections log_min_duration_statement log_lock_waits shared_preload_libraries; do echo "   $s = $(psql_pg "show $s")"; done
docker exec zkteco_postgres df -h /dev/shm | tail -1
docker exec zkteco_api ls /app/backups | tail -3
echo "DB_SAFETY_APPLIED — cấu hình cũ: $OLD"
