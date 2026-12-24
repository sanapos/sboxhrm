-- Giờ mở cửa theo thứ của chi nhánh (JSON): [{"day":1,"open":"07:00","close":"22:00"},{"day":7,"closed":true}].
-- NULL = mọi ngày theo OpenTime / CloseTime như trước, nên không cần UPDATE dữ liệu cũ.
-- Trợ lý AI dùng cột này khi chia ca theo giờ hoạt động; màn Chi nhánh cho sửa từng thứ.
-- Thiếu cột là mọi truy vấn bảng Branches đổ lỗi, nên script này BẮT BUỘC chạy trên CSDL sboxpos.com.

ALTER TABLE "Branches"
    ADD COLUMN IF NOT EXISTS "WeeklyHoursJson" character varying(1000) NULL;
