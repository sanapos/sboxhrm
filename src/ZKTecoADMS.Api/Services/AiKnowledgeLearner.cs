using System.Text;
using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Trợ lý tự học:
///  1. Câu hỏi cách dùng mà kho hướng dẫn trả lời không chắc (hoặc người dùng bấm «Chưa đúng») được ghi lại, gộp câu trùng.
///  2. Super Admin bấm «Nhờ AI soạn bài»: AI (Claude nếu đã bật, không thì Gemini) đọc các bài liên quan trong kho + tên
///     menu thật của app, soạn bài mới CHỈ từ tài liệu đó; tài liệu không đủ thì ghi «cần bổ sung» thay vì bịa.
///  3. Super Admin duyệt → bài nạp vào kho ngay (không cần deploy), câu hỏi đó lần sau trả lời thẳng.
/// </summary>
public static class AiKnowledgeLearner
{
    public const string StepPrefix = "learn_";
    const int MinQuestionChars = 8;
    // Mỗi lần ít câu: nginx cắt /api/ ở 60 giây, Claude soạn 6 bài đã mất vài chục giây.
    const int BatchSize = 6;
    const int MaxContextChunks = 28;

    public static string NormalizeKey(string question)
    {
        var folded = VnSearch.FoldText(question ?? "");
        var sb = new StringBuilder();
        var space = false;
        foreach (var ch in folded)
        {
            if (char.IsLetterOrDigit(ch)) { sb.Append(ch); space = false; }
            else if (!space && sb.Length > 0) { sb.Append(' '); space = true; }
        }
        var key = sb.ToString().Trim();
        return key.Length > 200 ? key[..200] : key;
    }

    /// <summary>Câu hỏi đáng ghi: kho không có bài, hoặc bài đứng đầu khớp yếu và không đủ chắc để trả thẳng.</summary>
    public static (bool Weak, string Source, string? TopStepId, int TopScore) Assess(string question)
    {
        var hits = AiAssistantHelpCorpus.SearchScored(question, 1);
        if (hits.Count == 0) return (true, "none", null, 0);
        var top = hits[0];
        var weak = top.Score < AiAssistantHelpCorpus.ConfidentScore && AiAssistantHelpCorpus.DirectAnswerScore(question) == 0;
        return (weak, "weak", $"{top.Chunk.Mode}/{top.Chunk.StepId}", top.Score);
    }

    /// <summary>Ghi câu hỏi yếu (bỏ qua lỗi: bảng chưa có, mất kết nối — không được làm hỏng câu trả lời).</summary>
    public static async Task NoteIfWeakAsync(ZKTecoDbContext db, Guid? storeId, string question, ILogger logger, CancellationToken ct)
    {
        var q = (question ?? "").Trim();
        if (q.Length < MinQuestionChars) return;
        var (weak, source, top, score) = Assess(q);
        if (!weak) return;
        await UpsertAsync(db, storeId, q, source, top, score, logger, ct);
    }

    /// <summary>Người dùng bấm «Chưa đúng» ở một câu hỏi cách dùng → đứng đầu danh sách nhờ AI soạn bài, kể cả khi kho tưởng đã có bài.</summary>
    public static Task NoteThumbsDownAsync(ZKTecoDbContext db, Guid? storeId, string question, ILogger logger, CancellationToken ct)
    {
        var (_, _, top, score) = Assess(question);
        return UpsertAsync(db, storeId, question.Trim(), "thumbs_down", top, score, logger, ct);
    }

    static async Task UpsertAsync(ZKTecoDbContext db, Guid? storeId, string q, string source, string? top, int score,
        ILogger logger, CancellationToken ct)
    {
        var key = NormalizeKey(q);
        if (key.Length < MinQuestionChars) return;
        if (q.Length > 500) q = q[..500];
        try
        {
            // Một câu lệnh, không qua bộ theo dõi của DbContext (request đang dùng chung).
            await db.Database.ExecuteSqlInterpolatedAsync($"""
                INSERT INTO "AiKnowledgeGaps" ("Id", "CreatedAt", "StoreId", "Question", "NormalizedKey", "Source", "TopStepId", "TopScore", "AskCount", "LastAskedAt", "Status")
                VALUES ({Guid.NewGuid()}, {DateTime.UtcNow}, {storeId}, {q}, {key}, {source}, {top}, {score}, 1, {DateTime.UtcNow}, 'open')
                ON CONFLICT ("NormalizedKey") DO UPDATE SET
                    "AskCount" = "AiKnowledgeGaps"."AskCount" + 1,
                    "LastAskedAt" = EXCLUDED."LastAskedAt",
                    "StoreId" = EXCLUDED."StoreId",
                    "TopStepId" = EXCLUDED."TopStepId",
                    "TopScore" = EXCLUDED."TopScore",
                    "Source" = CASE WHEN EXCLUDED."Source" = 'thumbs_down' THEN 'thumbs_down' ELSE "AiKnowledgeGaps"."Source" END,
                    "Status" = CASE WHEN "AiKnowledgeGaps"."Status" = 'resolved'
                                      OR (EXCLUDED."Source" = 'thumbs_down' AND "AiKnowledgeGaps"."Status" = 'ignored') THEN 'open'
                                    ELSE "AiKnowledgeGaps"."Status" END
                """, ct);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogDebug(ex, "Không ghi được câu hỏi cho trợ lý tự học");
        }
    }

    // ── Bài đã duyệt → kho hướng dẫn ─────────────────────────────────────────────

    static readonly HashSet<string> ValidTags = AiAssistantPermissionRules
        .AllowedActionTags(new Dictionary<string, ModulePermissionDto>(), isSuperUser: true).ToHashSet(StringComparer.Ordinal);

    public static HelpChunk ToChunk(AiLearnedArticle a) => new(
        AiAssistantHelpCorpus.ServerMode, a.StepId, a.Title, a.Summary,
        [.. ReadList(a.BulletsJson)], a.Tip, a.Keywords,
        [.. ReadList(a.ActionTagsJson).Where(ValidTags.Contains)], [], "sbox");

    public static async Task<int> ReloadAsync(ZKTecoDbContext db, CancellationToken ct)
    {
        var rows = await db.AiLearnedArticles.IgnoreQueryFilters().AsNoTracking()
            .Where(a => a.Status == "approved").OrderBy(a => a.CreatedAt).ToListAsync(ct);
        AiAssistantHelpCorpus.SetLearned(rows.Select(ToChunk));
        return rows.Count;
    }

    static List<string> ReadList(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        try
        {
            return JsonSerializer.Deserialize<List<string>>(json)?.Where(s => !string.IsNullOrWhiteSpace(s)).Select(s => s.Trim()).ToList() ?? [];
        }
        catch (JsonException)
        {
            return [];
        }
    }

    // ── Nhờ AI soạn bài ──────────────────────────────────────────────────────────

    public sealed record DraftResult(int Drafted, int NeedsInfo, int Questions, string? Error = null);

    const string DraftSystem = """
        Bạn là biên tập viên hướng dẫn sử dụng phần mềm SBOX (bán hàng POS + nhân sự HRM, tiếng Việt).
        Nhiệm vụ: từ các CÂU HỎI người dùng mà trợ lý chưa trả lời được, soạn bài hướng dẫn ngắn.

        QUY TẮC BẮT BUỘC:
        - CHỈ dùng thông tin có trong TÀI LIỆU (các bài hướng dẫn hiện có) và DANH SÁCH MENU bên dưới. Tên nút, tên màn,
          đường dẫn phải chép đúng như tài liệu, đặt trong «». KHÔNG bịa nút, màn, chức năng.
        - Tài liệu không đủ để trả lời chắc một câu → đưa câu đó vào "unanswerable" kèm lý do (chức năng có thể chưa có, hoặc
          tài liệu thiếu). Thà bỏ còn hơn đoán.
        - Gộp các câu cùng ý vào một bài. Mỗi bài 3–6 bước, mỗi bước một dòng, bắt đầu bằng chỗ bấm.
        - "keywords": nhiều cách hỏi đời thường (có dấu, chữ thường, cách nhau dấu cách) để lần sau tìm ra bài.
        - "action_tags": chỉ chọn trong DANH SÁCH NÚT MỞ MÀN; không chắc thì để [].
        - "source_steps": mã các bài tài liệu đã dựa vào (dạng mode/stepId).

        Trả về JSON:
        {"articles":[{"questions":["..."],"title":"...","summary":"...","bullets":["..."],"tip":"...","keywords":"...","action_tags":[],"source_steps":["..."]}],
         "unanswerable":[{"question":"...","reason":"..."}]}
        """;

    // ── Tự soạn bài nháp ─────────────────────────────────────────────────────

    public const string AutoDraftKey = "ai_learning_auto_draft", AutoDraftLastKey = "ai_learning_auto_draft_last";

    static Task<string?> SettingAsync(ZKTecoDbContext db, string key, CancellationToken ct) =>
        db.AppSettings.IgnoreQueryFilters().AsNoTracking().Where(s => s.StoreId == null && s.Deleted == null && s.Key == key)
            .Select(s => s.Value).FirstOrDefaultAsync(ct);

    /// <summary>Mặc định bật: mỗi ngày nhiều nhất một lời gọi AI, chỉ khi có câu hỏi đáng soạn.</summary>
    public static async Task<bool> AutoDraftOnAsync(ZKTecoDbContext db, CancellationToken ct) =>
        !string.Equals(await SettingAsync(db, AutoDraftKey, ct), "false", StringComparison.OrdinalIgnoreCase);

    public static Task SetAutoDraftAsync(ZKTecoDbContext db, bool on, string? by, CancellationToken ct) =>
        PutSettingAsync(db, AutoDraftKey, on ? "true" : "false", by, ct);

    /// <returns>Số dòng đổi: 0 = giá trị đã đúng như vậy từ trước (máy chủ khác vừa ghi).</returns>
    static async Task<int> PutSettingAsync(ZKTecoDbContext db, string key, string value, string? by, CancellationToken ct)
    {
        var now = DateTime.UtcNow;
        var rows = db.AppSettings.IgnoreQueryFilters().Where(s => s.StoreId == null && s.Deleted == null && s.Key == key);
        if (await rows.AnyAsync(ct))
            return await rows.Where(s => s.Value != value)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.Value, value).SetProperty(x => x.LastModified, now).SetProperty(x => x.LastModifiedBy, by), ct);
        db.AppSettings.Add(new AppSettings
        {
            Id = Guid.NewGuid(), Key = key, Value = value, Description = "Trợ lý tự học", Group = "AI", DataType = "text",
            IsPublic = false, IsActive = true, StoreId = null, CreatedAt = now, CreatedBy = by,
        });
        return await db.SaveChangesAsync(ct);
    }

    /// <summary>
    /// Có câu hỏi đáng soạn (bị chấm sai, hỏi từ 2 lần, hoặc đã dồn đủ một lượt) và hôm nay chưa soạn → nhờ AI soạn bài NHÁP. Bài vẫn
    /// chờ Super Admin duyệt mới vào kho. Trả null = hôm nay không cần làm.
    /// </summary>
    public static async Task<DraftResult?> AutoDraftAsync(ZKTecoDbContext db, Func<IGeminiAiService> ai, DateOnly today, ILogger logger, CancellationToken ct)
    {
        if (!await AutoDraftOnAsync(db, ct)) return null;
        var day = today.ToString("yyyy-MM-dd");
        if (await SettingAsync(db, AutoDraftLastKey, ct) == day) return null;
        var open = db.AiKnowledgeGaps.IgnoreQueryFilters().AsNoTracking().Where(g => g.Status == "open");
        if (!await open.AnyAsync(g => g.Source == "thumbs_down" || g.AskCount >= 2, ct) && await open.CountAsync(ct) < BatchSize) return null;
        var service = ai();
        if (!service.IsConfigured || !service.IsEnabled) return null;
        // Ghi ngày trước khi gọi: AI lỗi thì mai làm lại, không gọi lặp mỗi 10 phút tốn tiền.
        if (await PutSettingAsync(db, AutoDraftLastKey, day, "ai", ct) == 0) return null;
        return await DraftAsync(db, service, service is TenantScopedGeminiAiService { UsingClaude: true } ? "claude" : "gemini", logger, ct);
    }

    public static async Task<DraftResult> DraftAsync(ZKTecoDbContext db, IGeminiAiService ai, string? modelName, ILogger logger,
        CancellationToken ct)
    {
        var gaps = await db.AiKnowledgeGaps.IgnoreQueryFilters().AsNoTracking()
            .Where(g => g.Status == "open")
            .OrderByDescending(g => g.Source == "thumbs_down").ThenByDescending(g => g.AskCount).ThenByDescending(g => g.LastAskedAt)
            .Take(BatchSize).ToListAsync(ct);
        if (gaps.Count == 0) return new DraftResult(0, 0, 0);

        var prompt = BuildDraftPrompt(gaps.Select(g => g.Question).ToList());
        string json;
        try
        {
            json = await ai.GenerateJsonAsync(DraftSystem, prompt, null, 12000, ct);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogWarning(ex, "AI soạn bài tự học lỗi");
            return new DraftResult(0, 0, gaps.Count, UserErrorText.For(ex, "AI chưa soạn được bài. Thử lại sau ít phút."));
        }

        var (articles, unanswerable) = ParseDraft(json);
        var byKey = gaps.ToDictionary(g => NormalizeKey(g.Question), g => g.Id);
        var drafted = 0;
        var touched = new HashSet<Guid>();
        foreach (var a in articles)
        {
            var article = new AiLearnedArticle
            {
                Id = Guid.NewGuid(),
                StepId = NewStepId(a.Title),
                Title = Cut(a.Title, 200),
                Summary = a.Summary,
                BulletsJson = JsonSerializer.Serialize(a.Bullets),
                Tip = a.Tip,
                Keywords = a.Keywords,
                ActionTagsJson = JsonSerializer.Serialize(a.ActionTags.Where(ValidTags.Contains).ToList()),
                SourceQuestionsJson = JsonSerializer.Serialize(a.Questions),
                SourceStepsJson = JsonSerializer.Serialize(a.SourceSteps),
                Status = "draft",
                Model = Cut(modelName ?? "", 60),
                CreatedAt = DateTime.UtcNow,
                CreatedBy = "ai",
            };
            db.AiLearnedArticles.Add(article);
            drafted++;
            foreach (var q in a.Questions)
                if (byKey.TryGetValue(NormalizeKey(q), out var id)) touched.Add(id);
        }
        await db.SaveChangesAsync(ct);
        if (touched.Count > 0)
            await db.AiKnowledgeGaps.IgnoreQueryFilters().Where(g => touched.Contains(g.Id))
                .ExecuteUpdateAsync(s => s.SetProperty(g => g.Status, "drafted").SetProperty(g => g.UpdatedAt, DateTime.UtcNow), ct);

        var needs = 0;
        foreach (var (q, reason) in unanswerable)
        {
            if (!byKey.TryGetValue(NormalizeKey(q), out var id) || touched.Contains(id)) continue;
            needs++;
            var note = Cut(reason, 1000);
            await db.AiKnowledgeGaps.IgnoreQueryFilters().Where(g => g.Id == id)
                .ExecuteUpdateAsync(s => s.SetProperty(g => g.Status, "needs_info").SetProperty(g => g.Note, note)
                    .SetProperty(g => g.UpdatedAt, DateTime.UtcNow), ct);
        }
        return new DraftResult(drafted, needs, gaps.Count);
    }

    public static string BuildDraftPrompt(IReadOnlyList<string> questions)
    {
        var chunks = new List<HelpChunk>();
        foreach (var q in questions)
            foreach (var (c, _) in AiAssistantHelpCorpus.SearchScored(q, 4))
                if (!chunks.Contains(c)) chunks.Add(c);
        var sb = new StringBuilder();
        sb.AppendLine("=== CÂU HỎI CHƯA TRẢ LỜI ĐƯỢC ===");
        foreach (var q in questions) sb.AppendLine("- " + q);
        sb.AppendLine().AppendLine("=== TÀI LIỆU (bài hướng dẫn hiện có liên quan) ===");
        foreach (var c in chunks.Take(MaxContextChunks))
        {
            sb.AppendLine($"[{c.Mode}/{c.StepId}] {c.Title}");
            if (c.Summary.Length > 0) sb.AppendLine(c.Summary);
            foreach (var b in c.Bullets) sb.AppendLine("  • " + b);
            if (c.Tip.Length > 0) sb.AppendLine("  Mẹo: " + c.Tip);
            sb.AppendLine();
        }
        sb.AppendLine("=== DANH SÁCH MENU (tên thật trên app) ===");
        foreach (var p in AiAssistantMenuMap.Paths.Values.Distinct().OrderBy(p => p, StringComparer.Ordinal))
            sb.AppendLine("- " + p);
        sb.AppendLine().AppendLine("=== DANH SÁCH NÚT MỞ MÀN (action_tags) ===");
        sb.AppendLine(string.Join(", ", ValidTags.Order(StringComparer.Ordinal)));
        return sb.ToString();
    }

    public sealed record DraftArticle(List<string> Questions, string Title, string Summary, List<string> Bullets, string Tip,
        string Keywords, List<string> ActionTags, List<string> SourceSteps);

    public static (List<DraftArticle> Articles, List<(string Question, string Reason)> Unanswerable) ParseDraft(string json)
    {
        var articles = new List<DraftArticle>();
        var unanswerable = new List<(string, string)>();
        JsonDocument doc;
        try { doc = JsonDocument.Parse(ClaudeGeminiBridge.StripJsonFence(json)); }
        catch (JsonException) { return (articles, unanswerable); }
        using (doc)
        {
            var root = doc.RootElement;
            static string S(JsonElement e, string k) =>
                e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? (v.GetString() ?? "").Trim() : "";
            static List<string> L(JsonElement e, string k) =>
                e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Array
                    ? v.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String).Select(x => x.GetString()!.Trim())
                        .Where(x => x.Length > 0).ToList()
                    : [];
            if (root.ValueKind == JsonValueKind.Object && root.TryGetProperty("articles", out var arr) && arr.ValueKind == JsonValueKind.Array)
                foreach (var a in arr.EnumerateArray())
                {
                    if (a.ValueKind != JsonValueKind.Object) continue;
                    var title = S(a, "title");
                    var bullets = L(a, "bullets");
                    if (title.Length == 0 || bullets.Count == 0) continue;
                    articles.Add(new DraftArticle(L(a, "questions"), title, S(a, "summary"), bullets.Take(8).ToList(), S(a, "tip"),
                        S(a, "keywords").ToLowerInvariant(), L(a, "action_tags"), L(a, "source_steps")));
                }
            if (root.ValueKind == JsonValueKind.Object && root.TryGetProperty("unanswerable", out var un) && un.ValueKind == JsonValueKind.Array)
                foreach (var u in un.EnumerateArray())
                    if (u.ValueKind == JsonValueKind.Object && S(u, "question") is { Length: > 0 } q)
                        unanswerable.Add((q, S(u, "reason")));
        }
        return (articles, unanswerable);
    }

    static string NewStepId(string title)
    {
        var slug = NormalizeKey(title).Replace(' ', '_');
        if (slug.Length > 40) slug = slug[..40].TrimEnd('_');
        return $"{StepPrefix}{slug}_{Guid.NewGuid().ToString("N")[..6]}";
    }

    static string Cut(string s, int max) => s.Length > max ? s[..max] : s;
}

/// <summary>Nạp bài tự học đã duyệt khi khởi động và định kỳ (nhiều máy chủ / duyệt từ máy khác vẫn cập nhật).</summary>
public sealed class AiLearnedKnowledgeLoader(IServiceScopeFactory scopes, ILogger<AiLearnedKnowledgeLoader> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Chờ khởi tạo CSDL (patch tạo bảng) xong.
        try { await Task.Delay(TimeSpan.FromSeconds(30), stoppingToken); }
        catch (OperationCanceledException) { return; }
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                using var scope = scopes.CreateScope();
                var db = scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>();
                var n = await AiKnowledgeLearner.ReloadAsync(db, stoppingToken);
                if (n > 0) logger.LogInformation("Trợ lý tự học: nạp {Count} bài đã duyệt", n);
                if (await AiKnowledgeLearner.AutoDraftAsync(db, scope.ServiceProvider.GetRequiredService<IGeminiAiService>,
                        DateOnly.FromDateTime(DateTime.UtcNow.AddHours(7)), logger, stoppingToken) is { } d)
                    logger.LogInformation("Trợ lý tự học: AI soạn {Drafted} bài nháp, {Needs} câu cần bổ sung tài liệu", d.Drafted, d.NeedsInfo);
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                logger.LogDebug(ex, "Chưa nạp được bài trợ lý tự học");
            }
            try { await Task.Delay(TimeSpan.FromMinutes(10), stoppingToken); }
            catch (OperationCanceledException) { return; }
        }
    }
}
