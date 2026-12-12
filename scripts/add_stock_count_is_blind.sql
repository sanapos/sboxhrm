-- Phiếu kiểm kho «kiểm mù» (IsBlind): nhân viên đếm không thấy tồn sổ / chênh lệch / giá trị lệch,
-- quản lý / chủ cửa hàng (có quyền sửa phiếu kiểm) vẫn thấy. Phiếu cũ = phiếu thường (false), không cần UPDATE.
--
-- Thiếu cột là MỌI truy vấn bảng PosStockCounts (danh sách / mở / cân bằng phiếu kiểm) đổ lỗi,
-- nên script này BẮT BUỘC chạy trên CSDL sboxpos.com. Chạy lại nhiều lần vẫn đúng.

ALTER TABLE "PosStockCounts"
    ADD COLUMN IF NOT EXISTS "IsBlind" boolean NOT NULL DEFAULT false;
