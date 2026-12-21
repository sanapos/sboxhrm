-- Dòng phân quyền chi nhánh do panel «Phạm vi dữ liệu» (Tài khoản) tạo trước 20/12/2026 có Thêm/Sửa/Xóa = false
-- (panel không có các ô này, màn quyền chi nhánh cũng chưa từng ghi) → tài khoản được gán chi nhánh bị chặn tạo đơn /
-- phiếu kho / thu chi / sửa nhân viên ở chính chi nhánh đó. Mở lại quyền ghi một lần; quyền thao tác do vai trò quyết định.
CREATE TABLE IF NOT EXISTS "__SchemaPatches" (
  "Name" character varying(200) NOT NULL PRIMARY KEY,
  "AppliedAt" timestamp with time zone NOT NULL DEFAULT now()
);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM "__SchemaPatches" WHERE "Name" = 'BranchPermissionScopeWriteFlags'
  ) THEN
    UPDATE "BranchPermissions"
    SET "CanCreate" = true, "CanEdit" = true, "CanDelete" = true
    WHERE "CanView" = true AND "CanCreate" = false AND "CanEdit" = false AND "CanDelete" = false;

    INSERT INTO "__SchemaPatches" ("Name", "AppliedAt")
    VALUES ('BranchPermissionScopeWriteFlags', NOW());
  END IF;
END $$;
