-- Trợ lý tự học: câu hỏi chưa trả lời được + bài AI soạn chờ Super Admin duyệt
CREATE TABLE IF NOT EXISTS "AiKnowledgeGaps" (
    "Id" uuid NOT NULL PRIMARY KEY,
    "CreatedAt" timestamp without time zone NOT NULL DEFAULT NOW(),
    "UpdatedAt" timestamp without time zone NULL,
    "UpdatedBy" text NULL,
    "CreatedBy" text NULL,
    "StoreId" uuid NULL,
    "Question" character varying(500) NOT NULL DEFAULT '',
    "NormalizedKey" character varying(200) NOT NULL DEFAULT '',
    "Source" character varying(20) NOT NULL DEFAULT 'weak',
    "TopStepId" character varying(120) NULL,
    "TopScore" integer NOT NULL DEFAULT 0,
    "AskCount" integer NOT NULL DEFAULT 1,
    "LastAskedAt" timestamp without time zone NOT NULL DEFAULT NOW(),
    "Status" character varying(20) NOT NULL DEFAULT 'open',
    "Note" text NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS "IX_AiKnowledgeGaps_Key" ON "AiKnowledgeGaps" ("NormalizedKey");
CREATE INDEX IF NOT EXISTS "IX_AiKnowledgeGaps_Status_Count" ON "AiKnowledgeGaps" ("Status", "AskCount");

CREATE TABLE IF NOT EXISTS "AiLearnedArticles" (
    "Id" uuid NOT NULL PRIMARY KEY,
    "CreatedAt" timestamp without time zone NOT NULL DEFAULT NOW(),
    "UpdatedAt" timestamp without time zone NULL,
    "UpdatedBy" text NULL,
    "CreatedBy" text NULL,
    "StepId" character varying(120) NOT NULL DEFAULT '',
    "Title" character varying(200) NOT NULL DEFAULT '',
    "Summary" text NOT NULL DEFAULT '',
    "BulletsJson" text NOT NULL DEFAULT '[]',
    "Tip" text NOT NULL DEFAULT '',
    "Keywords" text NOT NULL DEFAULT '',
    "ActionTagsJson" text NOT NULL DEFAULT '[]',
    "SourceQuestionsJson" text NOT NULL DEFAULT '[]',
    "SourceStepsJson" text NOT NULL DEFAULT '[]',
    "Status" character varying(20) NOT NULL DEFAULT 'draft',
    "Model" character varying(60) NULL,
    "ReviewedBy" character varying(200) NULL,
    "ReviewedAt" timestamp without time zone NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS "IX_AiLearnedArticles_StepId" ON "AiLearnedArticles" ("StepId");
CREATE INDEX IF NOT EXISTS "IX_AiLearnedArticles_Status" ON "AiLearnedArticles" ("Status");
