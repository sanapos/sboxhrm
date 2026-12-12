-- Phiếu kiểm kho nhớ các lô mã quét (batchId do máy kiểm kho gửi) đã cộng vào số đếm.
-- Máy mất mạng gửi lại cùng một lô → máy chủ thấy batchId đã có thì bỏ qua, không cộng đôi.
-- NULL = phiếu chưa quét lô nào, nên không cần UPDATE dữ liệu cũ.
--
-- Thiếu cột là MỌI truy vấn bảng PosStockCounts (danh sách / mở / cân bằng phiếu kiểm) đổ lỗi,
-- nên script này BẮT BUỘC chạy trên CSDL sboxpos.com. Chạy lại nhiều lần vẫn đúng.

ALTER TABLE "PosStockCounts"
    ADD COLUMN IF NOT EXISTS "ScanBatchIds" text NULL;
