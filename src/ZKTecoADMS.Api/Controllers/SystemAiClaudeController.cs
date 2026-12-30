using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Claude (Anthropic) dùng chung toàn hệ thống — Super Admin nhập khóa API. Bật thì mọi tính năng AI đang chạy bằng khóa
/// chung chuyển sang Claude (Claude lỗi → Gemini). Khóa chỉ trả về dạng che.
/// </summary>
[ApiController]
[Authorize(Roles = nameof(Roles.SuperAdmin))]
[Route("api/system-admin/ai-claude")]
public class SystemAiClaudeController(ZKTecoDbContext db, IConfiguration configuration, ILogger<SystemAiClaudeController> logger)
    : AuthenticatedControllerBase
{
    public sealed record SaveDto(string? ApiKey, bool? RemoveApiKey, string? Model, string? Effort, bool? Enabled);

    public static string[] Models => ClaudeConfigLoader.Models;

    [HttpGet]
    public async Task<ActionResult<AppResponse<object>>> Get(CancellationToken ct)
    {
        var cfg = await ClaudeConfigLoader.LoadPlatformAsync(db, configuration, ct);
        return Ok(AppResponse<object>.Success(new
        {
            apiKey = GeminiKeyPool.Mask(cfg?.ApiKey ?? ""),
            isConfigured = cfg?.IsConfigured ?? false,
            enabled = cfg?.Enabled ?? false,
            model = cfg?.Model ?? ClaudeConfig.DefaultModel,
            models = Models,
            effort = cfg?.Effort ?? "medium",
            efforts = ClaudeConfigLoader.Efforts,
        }));
    }

    /// <summary>ApiKey để trống = giữ khóa cũ; RemoveApiKey = xóa khóa (tắt Claude).</summary>
    [HttpPut]
    public async Task<ActionResult<AppResponse<object>>> Save([FromBody] SaveDto dto, CancellationToken ct)
    {
        var key = dto.ApiKey?.Trim();
        if (!string.IsNullOrEmpty(key) && !key.StartsWith("sk-ant-", StringComparison.Ordinal))
            return BadRequest(AppResponse<object>.Fail("Khóa Claude phải bắt đầu bằng «sk-ant-» (tạo ở console.anthropic.com › API Keys)."));
        var values = new Dictionary<string, string?>
        {
            // Khóa lưu mã hóa (AES-GCM theo bí mật máy chủ); API chỉ trả dạng che.
            [ClaudeConfigLoader.KeyApiKey] = dto.RemoveApiKey == true ? ""
                : string.IsNullOrEmpty(key) ? null
                : PlatformSecrets.Protect(key, configuration, PlatformSecrets.PurposeClaude),
            [ClaudeConfigLoader.KeyModel] = dto.Model == null ? null : ClaudeConfigLoader.NormalizeModel(dto.Model),
            [ClaudeConfigLoader.KeyEffort] = dto.Effort == null ? null : ClaudeConfigLoader.NormalizeEffort(dto.Effort),
            [ClaudeConfigLoader.KeyEnabled] = dto.RemoveApiKey == true ? "false" : dto.Enabled?.ToString(),
        };
        var existing = await db.AppSettings.IgnoreQueryFilters().AsTracking()
            .Where(s => s.StoreId == null && s.Deleted == null && ClaudeConfigLoader.Keys.Contains(s.Key))
            .ToListAsync(ct);
        var now = DateTime.UtcNow;
        foreach (var (k, value) in values)
        {
            if (value == null) continue;
            var row = existing.FirstOrDefault(s => s.Key == k);
            if (row != null)
            {
                row.Value = value;
                row.LastModified = now;
                row.LastModifiedBy = CurrentUserEmail;
                continue;
            }
            db.AppSettings.Add(new AppSettings
            {
                Id = Guid.NewGuid(),
                Key = k,
                Value = value,
                Description = "Claude dùng chung toàn hệ thống",
                Group = "AI",
                DataType = "text",
                IsPublic = false,
                IsActive = true,
                StoreId = null,
                CreatedAt = now,
                CreatedBy = CurrentUserEmail,
            });
        }
        await db.SaveChangesAsync(ct);
        // Vừa sửa khóa / model → dùng ngay, không chờ hết thời gian nghỉ của lần lỗi trước.
        ClaudeBreaker.Clear();
        return await Get(ct);
    }

    /// <summary>Gọi thử Claude bằng khóa đã lưu (một câu ngắn).</summary>
    [HttpPost("test")]
    public async Task<ActionResult<AppResponse<object>>> Test(CancellationToken ct)
    {
        var cfg = await ClaudeConfigLoader.LoadPlatformAsync(db, configuration, ct);
        if (cfg is not { IsConfigured: true })
            return BadRequest(AppResponse<object>.Fail("Chưa nhập khóa Claude."));
        try
        {
            var reply = await new ClaudeAiService(cfg, logger).GeneratePlainTextAsync(
                "Trả lời đúng một câu ngắn bằng tiếng Việt.", "Chào bạn, bạn là ai?", 200);
            ClaudeBreaker.Clear();
            return Ok(AppResponse<object>.Success(new { ok = true, model = cfg.Model, reply }));
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogWarning(ex, "Claude test call failed");
            return Ok(AppResponse<object>.Fail(UserErrorText.For(ex, "Chưa gọi được Claude. Thử lại sau ít phút, vẫn lỗi thì kiểm tra lại API Key.")));
        }
    }
}

/// <summary>Trợ lý tự học: câu hỏi chưa trả lời được → AI soạn bài → Super Admin duyệt.</summary>
[ApiController]
[Authorize(Roles = nameof(Roles.SuperAdmin))]
[Route("api/system-admin/ai-learning")]
public class SystemAiLearningController(
    ZKTecoDbContext db,
    IConfiguration configuration,
    IGeminiAiService ai,
    ILogger<SystemAiLearningController> logger) : AuthenticatedControllerBase
{
    public sealed record ArticleDto(string? Title, string? Summary, List<string>? Bullets, string? Tip, string? Keywords, List<string>? ActionTags);

    [HttpGet]
    public async Task<ActionResult<AppResponse<object>>> Overview(CancellationToken ct)
    {
        var gaps = await db.AiKnowledgeGaps.IgnoreQueryFilters().AsNoTracking()
            .Where(g => g.Status == "open" || g.Status == "needs_info")
            .OrderByDescending(g => g.Source == "thumbs_down").ThenByDescending(g => g.AskCount).ThenByDescending(g => g.LastAskedAt)
            .Take(100)
            .Select(g => new { g.Id, g.Question, g.Source, g.TopStepId, g.TopScore, g.AskCount, g.LastAskedAt, g.Status, g.Note })
            .ToListAsync(ct);
        var articles = await db.AiLearnedArticles.IgnoreQueryFilters().AsNoTracking()
            .Where(a => a.Status != "rejected")
            .OrderBy(a => a.Status == "approved").ThenByDescending(a => a.CreatedAt)
            .Take(100).ToListAsync(ct);
        var cfg = await ClaudeConfigLoader.LoadPlatformAsync(db, configuration, ct);
        return Ok(AppResponse<object>.Success(new
        {
            openCount = gaps.Count(g => g.Status == "open"),
            gaps,
            articles = articles.Select(View),
            loaded = AiAssistantHelpCorpus.Learned.Count,
            writer = cfg is { Usable: true } ? cfg.Model : "Gemini",
            autoDraft = await AiKnowledgeLearner.AutoDraftOnAsync(db, ct),
        }));
    }

    public sealed record AutoDraftDto(bool Enabled);

    /// <summary>Bật / tắt tự soạn bài nháp mỗi ngày (vẫn phải duyệt mới dùng).</summary>
    [HttpPut("auto-draft")]
    public async Task<ActionResult<AppResponse<object>>> AutoDraft([FromBody] AutoDraftDto dto, CancellationToken ct)
    {
        await AiKnowledgeLearner.SetAutoDraftAsync(db, dto.Enabled, CurrentUserEmail, ct);
        return Ok(AppResponse<object>.Success(new { autoDraft = dto.Enabled }));
    }

    static object View(AiLearnedArticle a) => new
    {
        a.Id, a.StepId, a.Title, a.Summary, a.Tip, a.Keywords, a.Status, a.Model, a.ReviewedBy, a.ReviewedAt, a.CreatedAt,
        bullets = Read(a.BulletsJson), actionTags = Read(a.ActionTagsJson),
        questions = Read(a.SourceQuestionsJson), sourceSteps = Read(a.SourceStepsJson),
    };

    static List<string> Read(string json)
    {
        try { return JsonSerializer.Deserialize<List<string>>(json) ?? []; }
        catch (JsonException) { return []; }
    }

    /// <summary>Nhờ AI soạn bài cho tối đa 6 câu hỏi đang mở (Claude nếu đã bật).</summary>
    [HttpPost("draft")]
    public async Task<ActionResult<AppResponse<object>>> Draft(CancellationToken ct)
    {
        if (!ai.IsConfigured || !ai.IsEnabled)
            return BadRequest(AppResponse<object>.Fail("Chưa cấu hình AI dùng chung (Claude hoặc Gemini)."));
        var model = ai is TenantScopedGeminiAiService { UsingClaude: true } ? (await ClaudeConfigLoader.LoadPlatformAsync(db, configuration, ct))?.Model : "gemini";
        // nginx cắt /api/ ở 60 giây — tự dừng trước để trả lời rõ ràng thay vì trang lỗi 504.
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
        deadline.CancelAfter(TimeSpan.FromSeconds(50));
        AiKnowledgeLearner.DraftResult r;
        try
        {
            r = await AiKnowledgeLearner.DraftAsync(db, ai, model, logger, deadline.Token);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return Ok(AppResponse<object>.Fail("AI soạn quá 50 giây — bấm lại, hoặc chọn mức suy nghĩ «Nhanh» cho Claude."));
        }
        if (r.Error != null) return Ok(AppResponse<object>.Fail("AI soạn bài lỗi: " + r.Error));
        return Ok(AppResponse<object>.Success(new { r.Drafted, r.NeedsInfo, r.Questions }));
    }

    [HttpPut("articles/{id:guid}")]
    public async Task<ActionResult<AppResponse<object>>> Update(Guid id, [FromBody] ArticleDto dto, CancellationToken ct)
    {
        var a = await db.AiLearnedArticles.IgnoreQueryFilters().AsTracking().FirstOrDefaultAsync(x => x.Id == id, ct);
        if (a == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy bài."));
        if (dto.Title is { Length: > 0 } t) a.Title = t.Length > 200 ? t[..200] : t;
        if (dto.Summary != null) a.Summary = dto.Summary;
        if (dto.Bullets != null) a.BulletsJson = JsonSerializer.Serialize(dto.Bullets.Where(b => !string.IsNullOrWhiteSpace(b)).ToList());
        if (dto.Tip != null) a.Tip = dto.Tip;
        if (dto.Keywords != null) a.Keywords = dto.Keywords;
        if (dto.ActionTags != null) a.ActionTagsJson = JsonSerializer.Serialize(dto.ActionTags);
        a.UpdatedAt = DateTime.UtcNow;
        a.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync(ct);
        if (a.Status == "approved") await AiKnowledgeLearner.ReloadAsync(db, ct);
        return Ok(AppResponse<object>.Success(View(a)));
    }

    /// <summary>Duyệt: nạp vào kho hướng dẫn ngay; câu hỏi gốc chuyển «đã có bài».</summary>
    [HttpPost("articles/{id:guid}/approve")]
    public Task<ActionResult<AppResponse<object>>> Approve(Guid id, CancellationToken ct) => SetStatus(id, "approved", ct);

    [HttpPost("articles/{id:guid}/reject")]
    public Task<ActionResult<AppResponse<object>>> Reject(Guid id, CancellationToken ct) => SetStatus(id, "rejected", ct);

    async Task<ActionResult<AppResponse<object>>> SetStatus(Guid id, string status, CancellationToken ct)
    {
        var a = await db.AiLearnedArticles.IgnoreQueryFilters().AsTracking().FirstOrDefaultAsync(x => x.Id == id, ct);
        if (a == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy bài."));
        a.Status = status;
        a.ReviewedAt = DateTime.UtcNow;
        a.ReviewedBy = CurrentUserEmail;
        await db.SaveChangesAsync(ct);
        var keys = Read(a.SourceQuestionsJson).Select(AiKnowledgeLearner.NormalizeKey).ToList();
        if (keys.Count > 0)
        {
            var gapStatus = status == "approved" ? "resolved" : "open";
            await db.AiKnowledgeGaps.IgnoreQueryFilters().Where(g => keys.Contains(g.NormalizedKey) && g.Status == "drafted")
                .ExecuteUpdateAsync(s => s.SetProperty(g => g.Status, gapStatus).SetProperty(g => g.UpdatedAt, DateTime.UtcNow), ct);
        }
        var loaded = await AiKnowledgeLearner.ReloadAsync(db, ct);
        return Ok(AppResponse<object>.Success(new { article = View(a), loaded }));
    }

    /// <summary>Bỏ qua câu hỏi (không cần bài: hỏi lạc đề, đã có cách khác).</summary>
    [HttpPost("gaps/{id:guid}/ignore")]
    public async Task<ActionResult<AppResponse<object>>> Ignore(Guid id, CancellationToken ct)
    {
        var n = await db.AiKnowledgeGaps.IgnoreQueryFilters().Where(g => g.Id == id)
            .ExecuteUpdateAsync(s => s.SetProperty(g => g.Status, "ignored").SetProperty(g => g.UpdatedAt, DateTime.UtcNow), ct);
        return n == 0 ? NotFound(AppResponse<object>.Fail("Không tìm thấy câu hỏi.")) : Ok(AppResponse<object>.Success(new { ok = true }));
    }

    /// <summary>Mở lại câu «cần bổ sung» (sau khi đã viết thêm tài liệu) để AI soạn lại.</summary>
    [HttpPost("gaps/{id:guid}/reopen")]
    public async Task<ActionResult<AppResponse<object>>> Reopen(Guid id, CancellationToken ct)
    {
        var n = await db.AiKnowledgeGaps.IgnoreQueryFilters().Where(g => g.Id == id)
            .ExecuteUpdateAsync(s => s.SetProperty(g => g.Status, "open").SetProperty(g => g.UpdatedAt, DateTime.UtcNow), ct);
        return n == 0 ? NotFound(AppResponse<object>.Fail("Không tìm thấy câu hỏi.")) : Ok(AppResponse<object>.Success(new { ok = true }));
    }
}
