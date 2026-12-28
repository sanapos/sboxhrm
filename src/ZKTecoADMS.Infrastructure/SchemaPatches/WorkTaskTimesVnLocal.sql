-- Giờ của công việc (nhận / bắt đầu / xong / vào ca làm) lưu giờ VN, cùng quy ước với hạn công việc (DueDate).
-- Trước đây ghi bằng DateTime.Now của máy chủ chạy UTC → chậm 7 giờ: việc xong trễ vẫn tính «đúng hạn», nhắc quá hạn
-- trễ 7 giờ. Code đã đổi sang giờ VN → cộng 7 giờ cho dữ liệu cũ, chạy MỘT LẦN.
--
-- Chỉ dòng chắc chắn đang là UTC: CreatedAt luôn là UTC, nên giờ nằm trong ±10 phút của CreatedAt (lượt vào ca) hoặc của
-- một dòng lịch sử cùng công việc. Dòng không đối chiếu được thì giữ nguyên.
CREATE TABLE IF NOT EXISTS "__SchemaPatches" (
  "Name" character varying(200) NOT NULL PRIMARY KEY,
  "AppliedAt" timestamp with time zone NOT NULL DEFAULT now()
);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM "__SchemaPatches" WHERE "Name" = 'WorkTaskTimesVnLocal'
  ) THEN
    UPDATE "TaskTimeLogs"
    SET "StartAt" = "StartAt" + INTERVAL '7 hours',
        "EndAt" = "EndAt" + INTERVAL '7 hours'
    WHERE "StartAt" BETWEEN "CreatedAt" - INTERVAL '10 minutes' AND "CreatedAt" + INTERVAL '10 minutes';

    UPDATE "WorkTasks" t
    SET "CompletedDate" = t."CompletedDate" + INTERVAL '7 hours'
    WHERE t."CompletedDate" IS NOT NULL AND EXISTS (
      SELECT 1 FROM "TaskHistories" h WHERE h."TaskId" = t."Id"
        AND h."CreatedAt" BETWEEN t."CompletedDate" - INTERVAL '10 minutes' AND t."CompletedDate" + INTERVAL '10 minutes');

    UPDATE "WorkTasks" t
    SET "ActualStartDate" = t."ActualStartDate" + INTERVAL '7 hours'
    WHERE t."ActualStartDate" IS NOT NULL AND EXISTS (
      SELECT 1 FROM "TaskHistories" h WHERE h."TaskId" = t."Id"
        AND h."CreatedAt" BETWEEN t."ActualStartDate" - INTERVAL '10 minutes' AND t."ActualStartDate" + INTERVAL '10 minutes');

    UPDATE "WorkTasks" t
    SET "AcceptedAt" = t."AcceptedAt" + INTERVAL '7 hours'
    WHERE t."AcceptedAt" IS NOT NULL AND EXISTS (
      SELECT 1 FROM "TaskHistories" h WHERE h."TaskId" = t."Id"
        AND h."CreatedAt" BETWEEN t."AcceptedAt" - INTERVAL '10 minutes' AND t."AcceptedAt" + INTERVAL '10 minutes');

    INSERT INTO "__SchemaPatches" ("Name", "AppliedAt") VALUES ('WorkTaskTimesVnLocal', NOW());
  END IF;
END $$;
