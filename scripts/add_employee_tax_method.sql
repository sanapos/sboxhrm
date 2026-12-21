-- Cach tinh thue TNCN tung nhan vien (EmployeeTaxDeductions.TaxMethod): NULL = luy tien; flat10 = khau tru 10%;
-- nonresident20 = khong cu tru 20%. Thieu cot la moi truy van bang EmployeeTaxDeductions do loi (man thiet lap thue,
-- tinh luong) - BAT BUOC chay tren CSDL sboxpos.com. Chay lai nhieu lan van dung.

ALTER TABLE "EmployeeTaxDeductions" ADD COLUMN IF NOT EXISTS "TaxMethod" character varying(20) NULL;
