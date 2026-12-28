# Sao lưu dữ liệu và an toàn PostgreSQL

Áp dụng cho máy chủ chạy Docker tại `/opt/zkteco`. Dịch vụ web (`zkteco_flutter`) **không** được dựng lại: tệp web chép
thẳng vào container đó.

## Cài lên máy chủ

Từ máy Windows (cần `SBOX_DEPLOY_PASSWORD` hoặc `SBOX_DEPLOY_KEY`):

1. `.\scripts\deploy-db-safety.ps1 -Server <ip>` — cài sao lưu tự động và rclone, sao lưu ngay một bản, in ra phần cấu hình sẽ
   đổi. Không khởi động lại gì.
2. `.\scripts\connect-google-drive.ps1 -Server <ip>` — kết nối Google Drive (xem mục dưới).
3. Lúc vắng khách: `.\scripts\deploy-db-safety.ps1 -Server <ip> -Apply` — khởi động lại PostgreSQL và API (ngừng khoảng
   1 phút). Lỗi thì tự quay về cấu hình cũ; tệp cũ giữ lại ở `docker-compose.prod.yml.before-db-safety-<giờ>`.

API bản mới (số luồng, chờ khóa, nút sao lưu, cảnh báo) đưa lên bằng `scripts/deploy-api-only.ps1` như thường lệ. Hai phần
không phụ thuộc nhau, nhưng nên cài sao lưu trước.

## Sao lưu

- Mỗi ngày 6 lần: 8, 11, 14, 17, 20, 23 giờ (giờ Việt Nam) — máy chủ sập ban ngày thì mất tối đa 3 giờ dữ liệu. Bản 1 giờ đêm
  do máy chủ có sẵn vẫn chạy riêng. Lỡ mốc nào thì chạy bù; lỗi thì 15 phút sau thử lại.
- Super Admin bấm «Backup toàn bộ DB» là chạy ngay (trong 1 phút).
- Chỉ giữ các bản trong 2 ngày gần nhất, cả trên máy chủ lẫn Google Drive. 2 bản mới nhất không bao giờ bị xóa.
- Mỗi bản là toàn bộ cơ sở dữ liệu. Bản mới phải đọc lại được trọn vẹn và đủ số bảng mới được tính là thành công.
- Bản mới nhỏ hơn một nửa bản cũ (có thể vừa mất dữ liệu): ngừng xóa bản cũ và báo Super Admin. Kiểm tra xong, nếu đúng là dữ
  liệu nhỏ đi thật thì đặt `ALLOW_SHRINK=1` cho tới lần sao lưu sau rồi bỏ đi.
- Tệp ở `/opt/zkteco/backups/sbox_<ngày>_<giờ>.backup`, nhật ký `backup.log`, trạng thái `status.json`.
- Super Admin nhận thông báo khi sao lưu lỗi, trễ mốc quá 1 giờ, hoặc quá 4 giờ không đẩy được lên Google Drive.

Tùy chọn trong `/opt/zkteco/backup.env`:

```
HOURS="8 11 14 17 20 23"
KEEP_DAYS=2
MIN_FREE_MB=3072      # luôn chừa lại chừng này trên ổ máy chủ
DRIVE_BWLIMIT=4M      # tốc độ đẩy tối đa, MB/giây
```

## Google Drive

Máy chủ đẩy từng bản lên thư mục `SBOX-Sao-luu/<tên máy chủ>` ngay sau khi sao lưu. Kết nối dùng quyền `drive.file`: máy chủ chỉ
thấy tệp do chính nó đẩy lên. Bản quá hạn bị xóa hẳn (không vào thùng rác, vì thùng rác vẫn chiếm dung lượng). Drive hết chỗ thì
xóa dần bản sao lưu cũ nhất để nhường cho bản mới.

Tệp trên Drive **không mã hóa** và chứa dữ liệu mọi cửa hàng: dùng tài khoản Google riêng, bật xác minh 2 bước, không chia sẻ
thư mục.

Tạo mã kết nối riêng (một lần; mã dùng chung của rclone ngừng hoạt động trong năm 2026):

1. Mở <https://console.cloud.google.com>, tạo dự án mới (ví dụ `sbox-backup`), bật **Google Drive API**.
2. **Google Auth Platform**: điền tên ứng dụng và email, chọn đối tượng **External**.
3. **Audience** → **Publish app**. Để ở «Testing» thì cứ 7 ngày kết nối hết hạn một lần.
4. **Clients** → tạo OAuth client loại **Desktop app**, giữ lại Client ID và Client secret.
5. Chạy `.\scripts\connect-google-drive.ps1 -Server <ip>`, dán hai mã đó, đăng nhập Google và bấm Cho phép.

Kết nối nằm ở `/opt/zkteco/rclone.conf` (chỉ root đọc được). Ngắt kết nối: xóa tệp đó và gỡ ứng dụng trong tài khoản Google.

## Phục hồi

```
/opt/zkteco/bin/sbox-db-backup.sh list                         # các bản trên máy chủ và trên Drive
/opt/zkteco/bin/sbox-db-backup.sh drive-get <tệp>              # tải một bản từ Drive về máy chủ
/opt/zkteco/bin/sbox-db-backup.sh test-restore                 # phục hồi thử bản mới nhất vào DB tạm rồi xóa
/opt/zkteco/bin/sbox-db-backup.sh restore-as <tệp> <tên_db>    # phục hồi vào DB MỚI, không đụng DB đang chạy
```

Máy chủ hỏng hẳn: tải tệp mới nhất từ Google Drive bằng trình duyệt, dựng máy chủ mới, chép tệp vào `/opt/zkteco/backups` rồi
chạy `restore-as`. Lấy bản cũ ra trước khi bật sao lưu trên máy mới, vì Drive chỉ giữ 2 ngày.

Lấy lại vài dòng bị xóa nhầm: `restore-as` ra DB phụ rồi chép đúng phần cần. Thay cả DB: dừng API, `restore-as`, đổi tên
hai DB (`ALTER DATABASE … RENAME TO …`), chạy lại API. Nên chạy `test-restore` mỗi tháng một lần (cần chỗ trống bằng DB).

## Giới hạn PostgreSQL và API

| Mục | Trước | Nay |
| --- | --- | --- |
| Kết nối PostgreSQL / API (sboxpos.com) | 1500 / 1000 | 400 / 200 |
| Chờ khóa ở một yêu cầu | tới 120 giây | 30 giây rồi báo «thử lại» (mã 503) |
| Giao dịch mở bỏ không | không giới hạn | 5 phút tự ngắt |
| Số luồng API có sẵn | bằng số nhân CPU | 200 |
| `/dev/shm`, thời gian chờ tắt PostgreSQL | 64 MB, 10 giây | 512 MB, 60 giây |

Lệnh sửa bảng lúc API khởi động không bị giới hạn chờ khóa. Đang sao lưu thì `deploy_api.sh` đợi xong mới khởi động lại API.

Lỗi mã 503 (không phải 409) là có chủ ý: app tự gửi lại đơn bán lúc mất mạng khi gặp 503, còn 409 thì đơn bị đánh dấu «lỗi».

## Xem truy vấn chậm

```
docker logs --since 24h zkteco_postgres 2>&1 | grep -A3 'duration:'          # chậm hơn 1 giây (không ghi dữ liệu khách)
docker logs --since 24h zkteco_postgres 2>&1 | grep 'still waiting for'      # chờ khóa
docker exec zkteco_postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "select calls, round(total_exec_time) ms, round(mean_exec_time) tb, left(query,120) from pg_stat_statements order by total_exec_time desc limit 20"'
```
