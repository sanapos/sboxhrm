#!/bin/bash
set -euo pipefail
cd /root
rm -rf api_src
mkdir api_src
tar -xzf api_src.tar.gz -C api_src
# Keep the running image as a rollback before building the new one.
if docker image inspect zktecoadms-api:latest >/dev/null 2>&1; then
  docker tag zktecoadms-api:latest "zktecoadms-api:rollback-$(date +%Y%m%d-%H%M%S)"
fi
cd api_src
docker build -t zktecoadms-api:latest -f ZKTecoADMS.Api/Dockerfile . 2>&1 | tail -5
cd /opt/zkteco
# API sửa bảng lúc khởi động: gặp lúc đang sao lưu DB thì phải chờ khóa và chặn luôn mọi máy bán. Đợi sao lưu xong đã.
if [ -e backups/.lock ] && ! flock -w 3600 backups/.lock true; then
  echo "DEPLOY STOPPED: database backup still running after 1 hour (image is built, run the compose command again later)"
  exit 1
fi
docker compose -f docker-compose.prod.yml up -d --force-recreate zktecoadms-api
echo "DEPLOY DONE"
# --force-recreate creates an empty wwwroot/downloads: the APK, Print Agent and Windows setup links
# would return 404 after every API deploy. Put back what was published earlier (never fails the deploy).
{
  CID=$(docker ps -qf name=zkteco_api | head -1)
  [ -n "$CID" ] || CID=$(docker ps -qf name=zktecoadms-api | head -1)
  if [ -n "$CID" ]; then
    docker exec -u 0 "$CID" mkdir -p /app/wwwroot/downloads
    for f in /root/sbox-pos-release/* /root/sbox-print-agent-release/* /root/sbox-zk-gateway-release/* /root/sbox-windows-release/*; do
      [ -f "$f" ] || continue
      n=$(basename "$f")
      docker exec "$CID" test -f "/app/wwwroot/downloads/$n" && continue
      docker exec -u 0 -i "$CID" sh -c "cat > '/app/wwwroot/downloads/$n'" < "$f" && echo "Restored download: $n"
    done
  fi
} || true
# Disk housekeeping (never fails the deploy): keep the 3 newest rollback tags,
# drop dangling images and build cache older than 48h.
{
  docker images zktecoadms-api --format "{{.Tag}}" | grep "^rollback-" | sort -r | tail -n +4 \
    | while read -r t; do docker rmi "zktecoadms-api:$t" >/dev/null 2>&1 && echo "Removed old rollback: $t"; done
  docker image prune -f >/dev/null 2>&1
  docker builder prune -f --filter until=48h >/dev/null 2>&1
  df -h / | tail -1
} || true
