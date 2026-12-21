-- Cách tính thuế TNCN từng nhân viên: NULL = lũy tiến; flat10 = khấu trừ 10%; nonresident20 = không cư trú 20%.
ALTER TABLE "EmployeeTaxDeductions" ADD COLUMN IF NOT EXISTS "TaxMethod" character varying(20) NULL;
