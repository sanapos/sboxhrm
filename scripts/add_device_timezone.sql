-- Múi giờ riêng cho từng máy chấm công, tính bằng PHÚT lệch so với UTC.
-- NULL = mặc định Việt Nam (UTC+07:00) — đúng cho gần như toàn bộ máy đang chạy,
-- nên không cần UPDATE dữ liệu cũ. Máy đặt ở nước ngoài mới đặt giá trị riêng.
--
-- Server đọc cột này khi trả giờ cho máy lúc bắt tay (SyncTime=1 / ?type=time).
-- Thiếu cột là mọi truy vấn bảng Devices đổ lỗi, nên script này BẮT BUỘC chạy
-- trên CSDL sboxpos.com (nơi EF MigrateAsync không dùng được).

ALTER TABLE "Devices"
    ADD COLUMN IF NOT EXISTS "TimeZoneMinutes" integer NULL;
