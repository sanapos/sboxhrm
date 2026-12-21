-- Xóa khỏi hồ sơ nhân sự (NV đã nghỉ việc còn dữ liệu lương / chấm công): ẩn khỏi danh sách, giữ lịch sử.
ALTER TABLE "Employees" ADD COLUMN IF NOT EXISTS "ArchivedAt" timestamp without time zone NULL;
ALTER TABLE "Employees" ADD COLUMN IF NOT EXISTS "ArchivedBy" character varying(256) NULL;
