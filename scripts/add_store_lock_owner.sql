-- Ai khóa / ngừng cửa hàng (SuperAdmin / Agent; NULL = dữ liệu cũ, coi như SuperAdmin).
-- API mới thiếu 2 cột này thì mọi truy vấn bảng "Stores" đổ lỗi — chạy TRƯỚC khi cài bản API mới.
ALTER TABLE "Stores" ADD COLUMN IF NOT EXISTS "LockedByRole" text NULL;
ALTER TABLE "Stores" ADD COLUMN IF NOT EXISTS "DeactivatedByRole" text NULL;
-- Chức danh riêng gán cho tài khoản (NULL = quyền theo vai trò). Thiếu cột này thì đăng nhập đổ lỗi.
ALTER TABLE "AspNetUsers" ADD COLUMN IF NOT EXISTS "PermissionRole" text NULL;
