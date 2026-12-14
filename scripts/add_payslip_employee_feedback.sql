-- Nhân viên xác nhận / khiếu nại phiếu lương (app SBOX Nhân Viên, màn Phiếu lương):
--   EmployeeFeedbackStatus: 0 = chưa phản hồi, 1 = đã xác nhận đúng, 2 = khiếu nại
--   EmployeeFeedbackNote:   nội dung khiếu nại
--   EmployeeFeedbackAt:     lúc phản hồi (UTC)
-- Phiếu cũ = chưa phản hồi (0), không cần UPDATE.
--
-- Thiếu cột là MỌI truy vấn bảng Payslips (phiếu lương, chốt lương, trả lương) đổ lỗi,
-- nên script này BẮT BUỘC chạy trên CSDL sboxpos.com. Chạy lại nhiều lần vẫn đúng.

ALTER TABLE "Payslips"
    ADD COLUMN IF NOT EXISTS "EmployeeFeedbackStatus" integer NOT NULL DEFAULT 0;

ALTER TABLE "Payslips"
    ADD COLUMN IF NOT EXISTS "EmployeeFeedbackNote" character varying(1000) NULL;

ALTER TABLE "Payslips"
    ADD COLUMN IF NOT EXISTS "EmployeeFeedbackAt" timestamp without time zone NULL;
