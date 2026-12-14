-- Token FCM ghi app SBOX đã đăng ký (pos / kds / boss / staff / hrm). Một máy cài nhiều app SBOX (cùng
-- DeviceKey) chỉ nhận MỘT bản mỗi thông báo, ở app hợp với loại thông báo. Null = app bản cũ → gửi như trước.
-- Thiếu cột là mọi truy vấn bảng UserDeviceTokens lỗi (đăng ký token, gửi thông báo đẩy).
-- Chạy lại nhiều lần vẫn đúng.

ALTER TABLE "UserDeviceTokens"
    ADD COLUMN IF NOT EXISTS "App" character varying(16) NULL;
