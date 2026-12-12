-- Máy in nội bộ «In hộ máy khác»: bản cloud (IsDeviceLocal=false) ghi Id bản nội bộ nó được tạo ra từ đó.
-- Thiếu cột là MỌI truy vấn bảng PosStorePrinters đổ lỗi (danh sách máy in, gửi lệnh in, báo bếp),
-- nên script này BẮT BUỘC chạy trên CSDL sboxpos.com. Chạy lại nhiều lần vẫn đúng.

ALTER TABLE "PosStorePrinters"
    ADD COLUMN IF NOT EXISTS "SharedFromPrinterId" uuid NULL;
