-- Token đọc lại từ bộ nhớ đệm của Google / Claude (phần của PromptTokens, tính giá rẻ hơn nhiều)
ALTER TABLE "GeminiUsageLogs" ADD COLUMN IF NOT EXISTS "CachedTokens" integer NOT NULL DEFAULT 0;
