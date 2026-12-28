-- Tìm mã công việc lớn nhất trong ngày («TASK-20261227-%») khi tạo việc: CSDL sắp xếp chữ tiếng Việt nên LIKE 'x%' không
-- dùng được chỉ mục duy nhất sẵn có → mỗi việc mới đọc hết bảng công việc của mọi cửa hàng.
CREATE INDEX IF NOT EXISTS "IX_WorkTasks_TaskCodePattern"
    ON "WorkTasks" ("TaskCode" text_pattern_ops);
