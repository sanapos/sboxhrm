-- Agent Windows nhận lệnh in thẳng từ trình duyệt cùng máy (127.0.0.1): cổng + khóa Agent tự tạo.
ALTER TABLE "PosPrintAgents" ADD COLUMN IF NOT EXISTS "LocalPort" integer NULL;
ALTER TABLE "PosPrintAgents" ADD COLUMN IF NOT EXISTS "LocalKey" character varying(64) NULL;
