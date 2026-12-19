-- Tên đăng nhập duy nhất theo TỪNG CỬA HÀNG (17/12/2026).
--
-- Đăng nhập tìm tài khoản theo mã cửa hàng + tên đăng nhập, nhưng chỉ mục "UserNameIndex" mặc định của Identity bắt
-- tên duy nhất TOÀN HỆ THỐNG: cửa hàng mới tạo tài khoản «thungan» bị chặn vì cửa hàng khác đã có «thungan»
-- (trước đó còn vỡ 23505 → lỗi 500). Đổi thành:
--   UX_AspNetUsers_Store_UserName: UNIQUE ("StoreId", "NormalizedUserName") NULLS NOT DISTINCT
--     (tài khoản không thuộc cửa hàng, StoreId NULL, vẫn không được trùng nhau)
--   UserNameIndex: chỉ mục thường (giữ cho tra cứu theo tên).
-- Tạo chỉ mục mới TRƯỚC rồi mới bỏ ràng buộc cũ. Không sửa dữ liệu; chạy lại nhiều lần an toàn. Cần PostgreSQL 15+.

DO $$
BEGIN
    IF to_regclass('"AspNetUsers"') IS NULL THEN
        RETURN;
    END IF;
    CREATE UNIQUE INDEX IF NOT EXISTS "UX_AspNetUsers_Store_UserName"
        ON "AspNetUsers" ("StoreId", "NormalizedUserName") NULLS NOT DISTINCT
        WHERE "NormalizedUserName" IS NOT NULL;
    IF EXISTS (SELECT 1 FROM pg_indexes
               WHERE tablename = 'AspNetUsers'
                 AND indexname = 'UserNameIndex'
                 AND indexdef ILIKE 'CREATE UNIQUE%') THEN
        DROP INDEX "UserNameIndex";
    END IF;
    CREATE INDEX IF NOT EXISTS "UserNameIndex" ON "AspNetUsers" ("NormalizedUserName");
END $$;
