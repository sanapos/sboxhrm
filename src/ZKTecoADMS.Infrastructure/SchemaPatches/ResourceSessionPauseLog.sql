-- Nhật ký các khoảng tạm dừng bàn / phòng: tính tiền giờ chỉ trừ phần dừng trùng thời gian từng dòng.
ALTER TABLE "PosResourceSessions" ADD COLUMN IF NOT EXISTS "PauseLogJson" text NULL;
