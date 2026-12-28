-- Trợ lý học riêng từng cửa hàng: tên gọi riêng / điều cần nhớ + người dùng chấm câu trả lời
CREATE TABLE IF NOT EXISTS "AiStoreMemories" (
    "Id" uuid NOT NULL PRIMARY KEY,
    "CreatedAt" timestamp without time zone NOT NULL DEFAULT NOW(),
    "UpdatedAt" timestamp without time zone NULL,
    "UpdatedBy" text NULL,
    "CreatedBy" text NULL,
    "StoreId" uuid NOT NULL,
    "Kind" character varying(10) NOT NULL DEFAULT 'fact',
    "Phrase" character varying(200) NOT NULL DEFAULT '',
    "Key" character varying(200) NOT NULL DEFAULT '',
    "Meaning" character varying(500) NOT NULL DEFAULT '',
    "TargetId" uuid NULL,
    "Source" character varying(20) NOT NULL DEFAULT 'manual',
    "Status" character varying(10) NOT NULL DEFAULT 'active',
    "UseCount" integer NOT NULL DEFAULT 0,
    "LastUsedAt" timestamp without time zone NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS "IX_AiStoreMemories_Store_Kind_Key" ON "AiStoreMemories" ("StoreId", "Kind", "Key");

CREATE TABLE IF NOT EXISTS "AiAnswerFeedbacks" (
    "Id" uuid NOT NULL PRIMARY KEY,
    "CreatedAt" timestamp without time zone NOT NULL DEFAULT NOW(),
    "UpdatedAt" timestamp without time zone NULL,
    "UpdatedBy" text NULL,
    "CreatedBy" text NULL,
    "StoreId" uuid NOT NULL,
    "UserId" uuid NOT NULL,
    "Question" character varying(1000) NOT NULL DEFAULT '',
    "QuestionKey" character varying(200) NOT NULL DEFAULT '',
    "Answer" text NOT NULL DEFAULT '',
    "Rating" integer NOT NULL DEFAULT 0,
    "Correction" character varying(500) NULL,
    "Provider" character varying(20) NOT NULL DEFAULT '',
    "Reports" character varying(300) NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS "IX_AiAnswerFeedbacks_Store_Created" ON "AiAnswerFeedbacks" ("StoreId", "CreatedAt");
