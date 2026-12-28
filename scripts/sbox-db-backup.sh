#!/bin/bash
# Sao lưu cơ sở dữ liệu SBOX trên máy chủ (chạy bằng root, ngoài container).
#   sbox-db-backup.sh tick                     cron mỗi phút: tới giờ hoặc có yêu cầu từ Super Admin thì sao lưu
#   sbox-db-backup.sh run                      sao lưu ngay (và đẩy lên Google Drive nếu đã kết nối)
#   sbox-db-backup.sh push                     đẩy lên Google Drive các bản chưa có
#   sbox-db-backup.sh list                     các bản đang có trên máy chủ và trên Google Drive
#   sbox-db-backup.sh drive-get <tệp>          tải một bản từ Google Drive về máy chủ
#   sbox-db-backup.sh test-restore [tệp]       phục hồi thử vào DB tạm, đếm dữ liệu rồi xóa DB tạm
#   sbox-db-backup.sh restore-as <tệp> <tên>   phục hồi vào DB MỚI (không bao giờ ghi đè DB đang chạy)
# Thiết lập riêng (không bắt buộc): /opt/zkteco/backup.env — xem docs/SAO-LUU-DB.md.
set -uo pipefail
umask 027

ROOT="${SBOX_ROOT:-/opt/zkteco}"
DIR="$ROOT/backups"
REQUEST="$ROOT/gc/db-backup.request"
API_GID=1654          # nhóm của tiến trình API trong container: chỉ được đọc
PG=zkteco_postgres
# Giờ sao lưu (giờ Việt Nam). Máy chủ đã có bản lúc 1 giờ đêm; các mốc này để ban ngày chỉ mất tối đa 3 giờ dữ liệu, tránh
# giờ đông khách 12h và 18–19h.
HOURS="8 11 14 17 20 23"
KEEP_DAYS=2           # chỉ giữ các bản trong chừng này ngày gần nhất, trên máy chủ và trên Google Drive
MIN_FREE_MB=3072      # luôn chừa lại chừng này cho máy chủ
DRIVE="sboxbackup:SBOX-Sao-luu/$(hostname -s)"   # thư mục riêng từng máy chủ; chỉ chạy khi có $ROOT/rclone.conf
DRIVE_BWLIMIT=4M      # MB/giây, chừa đường truyền cho máy bán
DRIVE_SPARE_MB=100
# shellcheck disable=SC1091
[ -f "$ROOT/backup.env" ] && . "$ROOT/backup.env"

STATUS="$DIR/status.json"
ERR="$DIR/.last-error"
DRIVE_ERR="$DIR/.drive-error"
RCLONE_CONF="$ROOT/rclone.conf"
mkdir -p "$DIR" && chown root:"$API_GID" "$DIR" 2>/dev/null
chmod 750 "$DIR"

vn() { TZ=Asia/Ho_Chi_Minh date "$@"; }
utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { echo "$(vn '+%F %T') $*"; }
in_pg() { docker exec "$PG" sh -c "$1"; }
sql() { in_pg "psql -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\" -XAtq -v ON_ERROR_STOP=1 -c \"$1\""; }
backups() { find "$DIR" -maxdepth 1 -type f -name 'sbox_????????_??????.backup' -printf '%f\n' | sort -r; }
status_field() { sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p" "$STATUS" 2>/dev/null | head -1; }
clean() { printf '%s' "$1" | tr '\n\t"\\' "  ''" | cut -c1-300; }
quote() { [ -n "$1" ] && printf '"%s"' "$1" || printf null; }
ts() { echo "${1:5:15}"; } # sbox_20261226_110003.backup → 20261226_110003

slot() { # last = mốc gần nhất đã qua · next = mốc kế tiếp (YYYYMMDD_HH0000)
  local h now today first= last= next= cur=
  now=$((10#$(vn +%H))); today=$(vn +%Y%m%d)
  for h in $(printf '%s\n' $HOURS | sort -n); do
    h=$((10#$h)); : "${first:=$h}"; last=$h
    if [ "$h" -le "$now" ]; then cur=$h; elif [ -z "$next" ]; then next=$h; fi
  done
  if [ "$1" = last ]; then
    [ -n "$cur" ] && printf '%s_%02d0000\n' "$today" "$cur" || printf '%s_%02d0000\n' "$(vn -d yesterday +%Y%m%d)" "$last"
  else
    [ -n "$next" ] && printf '%s_%02d0000\n' "$today" "$next" || printf '%s_%02d0000\n' "$(vn -d tomorrow +%Y%m%d)" "$first"
  fi
}
slot_utc() { local t; t=$(slot next); date -u -d "TZ=\"Asia/Ho_Chi_Minh\" ${t:0:4}-${t:4:2}-${t:6:2} ${t:9:2}:00" +%Y-%m-%dT%H:%M:%SZ; }

emit_status() { # ghép phần sao lưu và phần Google Drive (hai việc chạy lệch nhau)
  [ -f "$DIR/.dump-state" ] || return 0
  printf '{%s,%s,"keepDays":%s}\n' "$(cat "$DIR/.dump-state")" \
    "$(cat "$DIR/.drive-state" 2>/dev/null || printf '"offsite":"off"')" "$KEEP_DAYS" > "$STATUS.new.$$"
  chown root:"$API_GID" "$STATUS.new.$$" 2>/dev/null; chmod 640 "$STATUS.new.$$"; mv -f "$STATUS.new.$$" "$STATUS"
}
write_status() { # ok(true|false) tệp dung_lượng giây lỗi nhỏ_bất_thường(true|false)
  local last_ok last_file
  if [ "$1" = true ]; then last_ok=$(utc); last_file="$2"; else last_ok=$(status_field lastOkAt); last_file=$(status_field lastOkFile); fi
  printf '"ok":%s,"file":"%s","bytes":%s,"seconds":%s,"finishedAt":"%s","lastOkAt":%s,"lastOkFile":"%s","nextDueAt":"%s","error":"%s","shrunk":%s' \
    "$1" "$2" "$3" "$4" "$(utc)" "$(quote "$last_ok")" "$last_file" "$(slot_utc)" "$(clean "$5")" "${6:-false}" > "$DIR/.dump-state"
  emit_status
}
drive_status() { # ok|error tệp lỗi
  local at; [ "$1" = ok ] && at=$(utc) || at=$(status_field offsiteAt)
  printf '"offsite":"%s","offsiteFile":"%s","offsiteAt":%s,"offsiteError":"%s"' "$1" "$2" "$(quote "$at")" "$(clean "$3")" > "$DIR/.drive-state"
  emit_status
}

expired() { # đọc danh sách tệp, in ra các bản quá KEEP_DAYS ngày; 2 bản mới nhất không bao giờ bị xóa
  local f n=0 cutoff; cutoff=$(vn -d "$KEEP_DAYS days ago" +%Y%m%d_%H%M%S)
  sort -r | while read -r f; do
    n=$((n + 1)); [ "$n" -gt 2 ] && [[ "$(ts "$f")" < "$cutoff" ]] && echo "$f"
  done
}
# Chỉ giữ 2 ngày nên phải chặn trường hợp dữ liệu vừa mất hàng loạt: bản mới nhỏ hơn một nửa bản lớn nhất đang có thì không
# xóa bản nào và báo Super Admin. Xong việc thì tự tay xóa bản cũ (hoặc đặt ALLOW_SHRINK=1 trong backup.env).
shrunk() { # đọc danh sách dung lượng (byte) các bản đang có · $1 = dung lượng bản mới
  local big; big=$(sort -n | tail -1); [ "${ALLOW_SHRINK:-0}" != 1 ] && [ "$(($1 * 2))" -lt "${big:-0}" ]
}
rotate() { # dung lượng bản mới
  local f
  if find "$DIR" -maxdepth 1 -name 'sbox_*.backup' -printf '%s\n' | shrunk "$1"; then log "bản mới nhỏ bất thường, giữ lại mọi bản cũ"; return 1; fi
  for f in $(backups | expired); do log "xóa bản cũ $f"; rm -f "$DIR/$f"; done
}

rc() { "${RCLONE:-$ROOT/bin/rclone}" --config "$RCLONE_CONF" --bwlimit "$DRIVE_BWLIMIT" --contimeout 30s --timeout 5m --retries 3 --log-level ERROR "$@" 2>> "$DRIVE_ERR"; }
drive_files() { local o; o=$(rc lsf --files-only "$DRIVE") || return 1; grep -E '^sbox_[0-9]{8}_[0-9]{6}\.backup$' <<< "$o" | sort -r; return 0; }
# Xóa hẳn: thùng rác Google Drive vẫn chiếm dung lượng 30 ngày. Chỉ xóa đúng tệp sao lưu do script này đẩy lên.
drive_delete() { log "xóa bản cũ trên Google Drive: $1"; rc deletefile --drive-use-trash=false "$DRIVE/$1"; }
drive_free_mb() { local n; n=$(rc about --json "${DRIVE%%:*}:" | sed -n 's/.*"free": *\(-\{0,1\}[0-9]*\).*/\1/p'); [ -n "$n" ] && echo $((n / 1048576)); }

drive_fail() { log "Google Drive LỖI: $1"; drive_status error "" "$1"; return 1; }
push_drive() {
  local remote f size free old newest pushed=0 keep_all=
  [ -f "$RCLONE_CONF" ] || return 0
  exec 8> "$DIR/.upload.lock"; flock -n 8 || return 0
  newest=$(backups | head -1); [ -n "$newest" ] || return 0
  : > "$DRIVE_ERR"
  rc mkdir "$DRIVE" && remote=$(drive_files) || { drive_fail "Không vào được Google Drive: $(tail -1 "$DRIVE_ERR")"; return 1; }
  rc lsf --files-only --format s "$DRIVE" | shrunk "$(stat -c %s "$DIR/$newest")" && keep_all=1
  for f in $(backups); do # bản mới nhất trước: đứt giữa chừng thì ít nhất bản quan trọng nhất đã lên
    grep -qx "$f" <<< "$remote" && continue
    [ -f "$DIR/$f" ] || continue
    size=$(($(stat -c %s "$DIR/$f") / 1048576 + 1 + DRIVE_SPARE_MB))
    free=$(drive_free_mb)
    if [ -n "$free" ] && [ "$free" -lt "$size" ]; then
      [ "$f" = "$newest" ] || { log "Google Drive còn $free MB, bỏ qua các bản cũ hơn"; break; }
      # Hết chỗ: nhường cho bản mới, xóa dần bản cũ nhất nhưng luôn để lại ít nhất 1 bản cho tới khi bản mới lên xong.
      while [ -z "$keep_all" ] && [ "$free" -lt "$size" ] && [ "$(grep -c . <<< "$remote")" -gt 1 ]; do
        old=$(tail -1 <<< "$remote"); drive_delete "$old" || break
        remote=$(sed '$d' <<< "$remote"); free=$(drive_free_mb); free=${free:-$size}
      done
      [ "$free" -ge "$size" ] || { drive_fail "Google Drive hết chỗ: còn $free MB, cần $size MB"; return 1; }
    fi
    # rclone tự so mã kiểm MD5 với Google sau khi chép xong.
    rc copyto "$DIR/$f" "$DRIVE/$f" || { drive_fail "Đẩy $f lỗi: $(tail -1 "$DRIVE_ERR")"; return 1; }
    remote=$(printf '%s\n%s' "$remote" "$f" | grep . | sort -r); pushed=$((pushed + 1))
  done
  [ -n "$keep_all" ] || for old in $(expired <<< "$remote"); do drive_delete "$old" || log "chưa xóa được $old"; done
  drive_status ok "$newest" ""
  log "Google Drive: đẩy $pushed bản, đang có $(drive_files | grep -c .) bản"
}
need_push() { # bản mới nhất chưa lên; lỗi thì 15 phút sau thử lại
  local newest
  [ -f "$RCLONE_CONF" ] || return 1
  newest=$(backups | head -1)
  [ -n "$newest" ] && [ "$(status_field offsiteFile)" != "$newest" ] || return 1
  [ "$(status_field offsite)" != error ] || [ $(($(date +%s) - $(stat -c %Y "$DIR/.drive-state"))) -ge 900 ]
}

fail() { log "LỖI: $1"; rm -f "$DIR"/*.partial; write_status false "" 0 "$SECONDS" "$1"; return 1; }

run_backup() {
  local name tmp size db_kb last need_kb free_kb live got small
  SECONDS=0; : > "$ERR"
  rm -f "$DIR"/*.partial
  [ "$(docker inspect -f '{{.State.Running}}' "$PG" 2>/dev/null)" = true ] || { fail "PostgreSQL ($PG) không chạy"; return 1; }
  db_kb=$(sql 'select pg_database_size(current_database())/1024' 2>> "$ERR") || { fail "Không hỏi được PostgreSQL: $(tail -1 "$ERR")"; return 1; }
  last=$(backups | head -1)
  # Bản nén thường bằng 10–25% DB; lần đầu dự phòng một nửa.
  if [ -n "$last" ]; then need_kb=$(( $(stat -c %s "$DIR/$last") / 1024 * 3 / 2 )); else need_kb=$((db_kb / 2)); fi
  need_kb=$((need_kb + MIN_FREE_MB * 1024))
  free_kb=$(df -Pk "$DIR" | awk 'NR==2{print $4}')
  [ "$free_kb" -ge "$need_kb" ] || { fail "Ổ đĩa còn $((free_kb / 1024)) MB, cần $((need_kb / 1024)) MB để sao lưu"; return 1; }

  name="sbox_$(vn +%Y%m%d_%H%M%S).backup"; tmp="$DIR/$name.partial"
  log "bắt đầu $name (DB $((db_kb / 1024)) MB)"
  in_pg 'exec nice -n 10 pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc -Z 6 --lock-wait-timeout=60000' > "$tmp" 2>> "$ERR" \
    || { fail "pg_dump lỗi: $(tail -1 "$ERR")"; return 1; }
  # Đọc lại TOÀN BỘ tệp: ghi thiếu vì hết chỗ thì pg_dump vẫn có thể báo xong.
  docker exec -i "$PG" sh -c 'exec nice -n 10 pg_restore -f /dev/null' < "$tmp" 2>> "$ERR" \
    || { fail "Bản sao lưu đọc lại bị lỗi: $(tail -1 "$ERR")"; return 1; }
  live=$(sql "select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where c.relkind='r' and n.nspname='public'" 2>> "$ERR")
  got=$(docker exec -i "$PG" pg_restore -l < "$tmp" 2>> "$ERR" | grep -c ' TABLE DATA public ')
  [ "${live:-0}" -gt 0 ] && [ "$got" -ge "$live" ] || { fail "Bản sao lưu thiếu bảng: có $got, DB có ${live:-?}"; return 1; }

  chown root:"$API_GID" "$tmp" 2>/dev/null; chmod 640 "$tmp"
  mv "$tmp" "$DIR/$name"; sync "$DIR/$name" 2>/dev/null
  size=$(stat -c %s "$DIR/$name")
  small=false; rotate "$size" || small=true
  write_status true "$name" "$size" "$SECONDS" "" "$small"
  log "xong $name: $((size / 1048576)) MB, $got bảng, ${SECONDS}s"
}

with_lock() { # deploy_api.sh cũng đợi khóa này: sửa bảng lúc đang sao lưu sẽ chặn mọi máy bán
  exec 9> "$DIR/.lock"
  flock -n 9 && return
  [ "$1" = tick ] && exit 0
  log "đang có lần sao lưu khác chạy, đợi xong"
  flock -w 3600 9 || { log "đợi quá 1 giờ"; exit 1; }
}

due() { # đã qua một mốc giờ mà chưa có bản nào sau mốc đó; lỗi thì 15 phút sau thử lại
  local last; last=$(backups | head -1)
  [ -n "$last" ] && [[ ! "$(ts "$last")" < "$(slot last)" ]] && return 1
  ! grep -q '"ok":false' "$STATUS" 2>/dev/null || [ $(($(date +%s) - $(stat -c %Y "$DIR/.dump-state"))) -ge 900 ]
}

restore_into() { # tệp tên_db
  in_pg "createdb -U \"\$POSTGRES_USER\" -T template0 -E UTF8 '$2'" || return 1
  docker exec -i "$PG" sh -c "exec pg_restore -U \"\$POSTGRES_USER\" -d '$2' --no-owner --exit-on-error" < "$DIR/$1"
}
rows() { in_pg "psql -U \"\$POSTGRES_USER\" -d $1 -XAtq -F' ' -c 'select (select count(*) from \"Stores\"), (select count(*) from \"AspNetUsers\"), (select count(*) from \"PosSaleOrders\")'"; }
pick() { # tên tệp hợp lệ, trống = bản mới nhất
  local f; f=$(basename "${1:-$(backups | head -1)}")
  [[ "$f" =~ ^sbox_[0-9]{8}_[0-9]{6}\.backup$ ]] && [ -f "$DIR/$f" ] || { echo "Không có bản sao lưu: ${f:-(trống)}" >&2; return 1; }
  echo "$f"
}

case "${1:-}" in
  tick)
    if [ -e "$REQUEST" ] || due; then with_lock tick; rm -f "$REQUEST"; run_backup; exec 9>&-; fi
    if need_push; then push_drive; fi ;;
  run) with_lock run; rm -f "$REQUEST"; run_backup; rc=$?; exec 9>&-; push_drive; exit $rc ;;
  push) [ -f "$RCLONE_CONF" ] || { echo "Chưa kết nối Google Drive (scripts/connect-google-drive.ps1)"; exit 1; }; push_drive ;;
  list)
    for f in $(backups); do echo "máy chủ  $f  $(($(stat -c %s "$DIR/$f") / 1048576)) MB"; done
    [ -f "$RCLONE_CONF" ] && for f in $(drive_files); do echo "Drive    $f"; done; true ;;
  drive-get)
    f=$(basename "${2:?thiếu tên tệp}"); [[ "$f" =~ ^sbox_[0-9]{8}_[0-9]{6}\.backup$ ]] || { echo "Tên tệp không hợp lệ" >&2; exit 1; }
    rc copyto "$DRIVE/$f" "$DIR/$f" && log "đã tải $f" || { tail -1 "$DRIVE_ERR"; exit 1; } ;;
  test-restore)
    f=$(pick "${2:-}") || exit 1
    db=sbox_restore_test
    in_pg "dropdb -U \"\$POSTGRES_USER\" --if-exists $db"
    log "phục hồi thử $f vào $db"
    if restore_into "$f" "$db"; then log "ĐẠT — cửa hàng / tài khoản / đơn bán: $(rows $db)"; rc=0; else log "HỎNG"; rc=1; fi
    in_pg "dropdb -U \"\$POSTGRES_USER\" --if-exists $db"
    exit $rc ;;
  restore-as)
    f=$(pick "${2:?thiếu tên tệp}") || exit 1
    [[ "${3:-}" =~ ^[A-Za-z][A-Za-z0-9_]{2,40}$ ]] || { echo "Tên DB mới không hợp lệ" >&2; exit 1; }
    restore_into "$f" "$3" && log "xong: DB $3 — cửa hàng / tài khoản / đơn bán: $(rows "$3")" ;;
  *) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
