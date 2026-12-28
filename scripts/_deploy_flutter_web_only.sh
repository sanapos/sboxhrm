#!/bin/bash
# Dua ban web moi vao container zkteco_flutter ma khong co luc nao trang bi trong:
#   - tep moi chep de len tep cu, index.html va flutter_bootstrap.js chep SAU CUNG;
#   - giu 3 ban ma ung dung gan nhat trong /app-code/ de tab dang mo tu truoc van tai duoc phan con thieu;
#   - tai thu ma ung dung moi QUA TEN MIEN truoc khi dung den trang cu, khong duoc thi dung lai;
#   - cau hinh nginx duoc kiem (nginx -t + tai thu) roi moi dung, hong thi tu quay lai cau hinh cu.
# KHONG tao lai container: tep web nam trong chinh container do.
set -euo pipefail
cd /root

API_URL="${API_BASE_URL:?API_BASE_URL required}"
C=zkteco_flutter
HTML=/usr/share/nginx/html
CONF=/etc/nginx/conf.d/default.conf
PORT="${FLUTTER_PORT:-3000}"

echo "=== Deploy Flutter web (API_BASE_URL=$API_URL) ==="
rm -rf web
tar -xzf flutter_web.tar.gz
rm -f web/flutter_service_worker.js
[ -f web/index.html ] && [ -f web/home.html ] || { echo "LOI: goi web thieu index.html / home.html"; exit 1; }
CODE=app-code
BUILD="$(ls -1 "web/$CODE" 2>/dev/null | sort | tail -1 || true)"

# Sua ten mien ngay tai day (truoc luc chep) nen khach khong bao gio nhan tep con cho trong.
for f in web/index.html web/config.js web/home.html; do
  [ -f "$f" ] || continue
  sed -i "s|__API_BASE_URL__|${API_URL}|g; s|https://sbox.sana.vn|${API_URL}|g" "$f"
  if [ "$API_URL" = "https://sboxpos.com" ]; then
    sed -i "s|https://sboxhrm.com|${API_URL}|g" "$f"
  fi
  rm -f "$f.br" "$f.gz"
done
grep -E 'API_BASE_URL|SITE_URL' web/config.js | head -6 || true

docker exec "$C" mkdir -p "$HTML"

# Nginx ngoai cung co luat rieng cho mot so duong dan (vd /v/... la link QR, do API tra loi). Ma ung dung ma roi vao luat do
# thi ca trang trang tinh, nen chep rieng ma ung dung len va tai thu nhu trinh duyet cua khach TRUOC khi dung den trang cu.
if [ -n "$BUILD" ]; then
  docker exec "$C" mkdir -p "$HTML/$CODE"
  docker cp "web/$CODE/$BUILD" "$C:$HTML/$CODE/"
  seen="$(curl -s -o /dev/null -w '%{http_code} %{content_type}' "$API_URL/$CODE/$BUILD/main.dart.js" || true)"
  case "$seen" in
    "200 "*javascript*) echo "Qua ten mien: /$CODE/$BUILD/main.dart.js OK" ;;
    *) echo "LOI: $API_URL/$CODE/$BUILD/main.dart.js -> $seen. Dung lai, trang cu con nguyen."
       docker exec "$C" rm -rf "$HTML/$CODE/$BUILD"; exit 1 ;;
  esac
fi

mkdir -p web_last && rm -rf web_last/* && mv web/index.html web/flutter_bootstrap.js web_last/
docker cp web/. "$C:$HTML/"
docker cp web_last/. "$C:$HTML/"
mv web_last/index.html web_last/flutter_bootstrap.js web/ && rmdir web_last

# Don tep cua ban cu. Tep main.dart.js* o goc (kieu cu) giu 14 ngay cho tab dang mo.
(cd web && find . -type f | sort) > /tmp/sbox_web_list.txt
docker cp /tmp/sbox_web_list.txt "$C:/tmp/sbox_web_list.txt"
docker exec "$C" sh -c "
  cd $HTML
  find . -type f ! -path './$CODE/*' ! -name 'main.dart.js*' | sort > /tmp/sbox_web_have.txt
  grep -vxF -f /tmp/sbox_web_list.txt /tmp/sbox_web_have.txt | while IFS= read -r f; do rm -f \"\$f\"; done
  find . -maxdepth 1 -name 'main.dart.js*' -mtime +14 -exec rm -f {} \;
  if [ -d $CODE ]; then ls -1 $CODE | sort -r | tail -n +4 | while IFS= read -r d; do rm -rf \"$CODE/\$d\"; done; fi
  find . -type d -empty -delete 2>/dev/null
  rm -f /tmp/sbox_web_list.txt /tmp/sbox_web_have.txt
" || true

# Tai thu tu chinh may chu: dung ma 200, dung kieu nen.
check() { # $1 duong dan, $2 kieu nen mong doi ("" = khong bat buoc)
  local h; h="$(curl -s -o /dev/null -D - -H 'Accept-Encoding: br, gzip' "http://127.0.0.1:$PORT$1" | tr -d '\r')" || return 1
  echo "$h" | head -1 | grep -q ' 200' || { echo "  $1 -> $(echo "$h" | head -1)"; return 1; }
  [ -z "${2:-}" ] || echo "$h" | grep -qi "^content-encoding: $2" || { echo "  $1 -> khong thay content-encoding: $2"; return 1; }
}

if [ -f /root/flutter_nginx.conf ]; then
  docker exec "$C" cp "$CONF" /tmp/default.conf.truoc
  docker cp /root/flutter_nginx.conf "$C:$CONF"
  ok=1
  docker exec "$C" nginx -t || ok=0
  if [ $ok = 1 ]; then
    docker exec "$C" nginx -s reload
    sleep 2
    check / || ok=0
    check /login-app || ok=0
    check /site-seo.js br || ok=0
    if [ -n "$BUILD" ]; then
      check "/$CODE/$BUILD/main.dart.js" br || ok=0
      # Trinh duyet khong nhan nen van phai mo duoc.
      curl -sf -o /dev/null "http://127.0.0.1:$PORT/$CODE/$BUILD/main.dart.js" || ok=0
    fi
  fi
  if [ $ok = 0 ]; then
    echo "LOI: cau hinh nginx moi khong dat -> tra lai cau hinh cu (web van chay, chi khong co nen san)."
    docker exec "$C" cp /tmp/default.conf.truoc "$CONF"
    docker exec "$C" nginx -t && docker exec "$C" nginx -s reload
    sleep 1
    check / && check /login-app && echo "Da quay lai, trang mo binh thuong."
    exit 1
  fi
fi

if [ -n "$BUILD" ]; then
  enc="$(curl -s -o /dev/null -D - -H 'Accept-Encoding: br, gzip' "$API_URL/$CODE/$BUILD/main.dart.js" | tr -d '\r' | grep -i '^content-encoding' || true)"
  echo "Qua ten mien: /$CODE/$BUILD/main.dart.js ${enc:-KHONG NEN (xem lai nginx ngoai cung)}"
fi
echo "Web files: $(docker exec "$C" sh -c "find $HTML -type f | wc -l")"
echo "DONE flutter-only deploy $API_URL (ban ${BUILD:-khong danh so})"
