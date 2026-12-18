-- Mã cửa hàng cũ (PreviousCodes) sau khi Super Admin đổi mã cửa hàng: chữ thường, cách nhau dấu phẩy.
-- Mã cũ vẫn đăng nhập được, cửa hàng khác không đăng ký lại được, tệp ở stores/{mã cũ}/ vẫn thuộc cửa hàng.
--
-- Thiếu cột là MỌI truy vấn bảng Stores đổ lỗi, nên script này BẮT BUỘC chạy trên CSDL sboxpos.com
-- (API cũng tự thêm cột lúc khởi động trong ZKTecoDbInitializer). Chạy lại nhiều lần vẫn đúng.

ALTER TABLE "Stores"
    ADD COLUMN IF NOT EXISTS "PreviousCodes" text NULL;
