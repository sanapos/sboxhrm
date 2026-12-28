using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Trợ lý học từ cửa hàng: chấm câu trả lời đúng / chưa đúng, dạy và quản lý điều đã nhớ. Ai dùng trợ lý cũng chấm được;
/// dạy / duyệt / xóa cần quyền sửa «Trợ lý AI» (như hồ sơ cửa hàng) vì lời dạy ảnh hưởng câu trả lời của mọi người.
/// </summary>
[ApiController]
[Route("api/ai/assistant")]
[Authorize]
public class AiAssistantLearningController(
    ZKTecoDbContext db,
    IModulePermissionService permissions,
    IMemoryCache cache,
    ILogger<AiAssistantLearningController> logger) : AuthenticatedControllerBase
{
    /// <summary>Câu hỏi + câu trả lời vừa gửi cho app — chấm bằng mã, khỏi gửi lại cả đoạn dài và không sửa được nội dung.</summary>
    public sealed record AnswerMeta(string Question, string Answer, string Provider, string Reports, string? CacheKey, bool HowTo);

    internal static string AnswerMetaKey(Guid storeId, Guid userId, Guid id) => $"ai-rate:{storeId}:{userId}:{id}";

    public sealed class FeedbackDto
    {
        public Guid AnswerId { get; set; }
        /// <summary>up | down | none (bỏ chấm).</summary>
        public string Rating { get; set; } = "";
        public string? Correction { get; set; }
        /// <summary>Dự phòng khi máy chủ đã khởi động lại, không còn nhớ câu trả lời.</summary>
        public string? Question { get; set; }
        public string? Answer { get; set; }
    }

    /// <param name="Remembered">Câu sửa đã thành điều trợ lý nhớ (người có quyền); false = đang chờ duyệt hoặc không có câu sửa.</param>
    public sealed record FeedbackResult(string Message, bool Remembered);

    [HttpPost("feedback")]
    public async Task<IActionResult> Feedback([FromBody] FeedbackDto dto, CancellationToken ct)
    {
        var rating = dto.Rating switch { "up" => 1, "down" => -1, "none" => 0, _ => 9 };
        if (rating == 9 || dto.AnswerId == Guid.Empty) return BadRequest(AppResponse<FeedbackResult>.Fail("Thiếu câu trả lời cần chấm."));
        var (storeId, userId) = (RequiredStoreId, CurrentUserId);
        cache.TryGetValue(AnswerMetaKey(storeId, userId, dto.AnswerId), out AnswerMeta? meta);
        var question = AiStoreLearning.Cut((meta?.Question ?? dto.Question ?? "").Trim(), 1000);
        var answer = AiStoreLearning.Cut((meta?.Answer ?? dto.Answer ?? "").Trim(), 4000);
        if (question.Length == 0) return BadRequest(AppResponse<FeedbackResult>.Fail("Câu trả lời này đã cũ — bạn hỏi lại rồi chấm nhé."));
        var correction = rating < 0 ? AiStoreLearning.Cut((dto.Correction ?? "").Trim(), 500) : "";
        if (AiStoreLearning.Sensitive(correction))
            return BadRequest(AppResponse<FeedbackResult>.Fail("Đừng ghi mật khẩu, giấy tờ hay lương của ai vào đây — mọi người dùng trợ lý đều hỏi ra được."));

        var row = await db.AiAnswerFeedbacks.AsTracking().FirstOrDefaultAsync(f => f.Id == dto.AnswerId, ct);
        if (row != null && (row.StoreId != storeId || row.UserId != userId))
            return NotFound(AppResponse<FeedbackResult>.Fail("Không tìm thấy câu trả lời."));
        var firstDown = rating < 0 && (row == null || row.Rating >= 0);
        if (row == null)
        {
            row = new AiAnswerFeedback
            {
                Id = dto.AnswerId, StoreId = storeId, UserId = userId, Question = question, QuestionKey = AiKnowledgeLearner.NormalizeKey(question),
                Answer = answer, Provider = meta?.Provider ?? "", Reports = AiStoreLearning.Cut(meta?.Reports ?? "", 300), CreatedBy = userId.ToString(),
            };
            db.AiAnswerFeedbacks.Add(row);
        }
        row.Rating = rating;
        row.Correction = correction.Length > 0 ? correction : rating < 0 ? row.Correction : null;
        row.UpdatedAt = DateTime.UtcNow;
        row.UpdatedBy = userId.ToString();
        await db.SaveChangesAsync(ct);

        // Hỏi lại đúng câu vừa chê thì phải trả lời lại, không trả bản đang lưu đệm.
        if (rating < 0 && meta?.CacheKey is { } answerKey) cache.Remove(answerKey);
        // Câu hỏi CÁCH DÙNG phần mềm trả lời sai → vào danh sách cho Super Admin nhờ AI soạn bài (dùng chung mọi cửa hàng).
        if (firstDown && (meta?.HowTo ?? AiAssistantQueryTools.LooksLikeHowTo(question.ToLowerInvariant())))
            await AiKnowledgeLearner.NoteThumbsDownAsync(db, storeId, question, logger, ct);

        var remembered = false;
        if (correction.Length > 0)
        {
            var canEdit = await CanEditAsync(ct);
            await SaveMemoryAsync(new MemoryDto { Phrase = question, Meaning = correction, Source = "feedback" }, canEdit, ct);
            remembered = canEdit;
        }
        AiStoreLearning.Forget(cache, storeId);
        return Ok(AppResponse<FeedbackResult>.Success(new FeedbackResult(
            rating > 0 ? "Cảm ơn bạn — câu tương tự trợ lý sẽ trả lời theo cách này."
            : rating == 0 ? "Đã bỏ chấm."
            : correction.Length == 0 ? "Đã ghi nhận câu này chưa đúng."
            : remembered ? "Trợ lý đã nhớ, lần sau sẽ trả lời theo ý này."
            : "Đã gửi cho quản lý duyệt — duyệt xong trợ lý sẽ nhớ.", remembered)));
    }

    // ── Điều đã nhớ ──────────────────────────────────────────────────────────

    public sealed class MemoryDto
    {
        public string Phrase { get; set; } = "";
        public string Meaning { get; set; } = "";
        /// <summary>Có = tên gọi riêng của món này.</summary>
        public Guid? ProductId { get; set; }
        public string? Source { get; set; }
    }

    public sealed record MemoryRow(Guid Id, string Kind, string Phrase, string Meaning, Guid? ProductId, string Source, string Status,
        int UseCount, DateTime At, string? By);

    public sealed record WrongRow(Guid Id, string Question, string Answer, string? Correction, string Provider, DateTime At);

    public sealed record MemoriesDto(bool CanEdit, List<MemoryRow> Items, int Good, int Bad, List<WrongRow> Wrong);

    async Task<bool> CanEditAsync(CancellationToken ct) => await HasAsync(p => p.CanEdit, ct);

    async Task<bool> HasAsync(Func<Application.DTOs.Permissions.ModulePermissionDto, bool> need, CancellationToken ct)
    {
        if (ModulePermissionDefaults.IsSuperRole(CurrentUserRole)) return true;
        var perms = await permissions.GetEffectivePermissionsAsync(CurrentUserId, CurrentUserRole, CurrentStoreId, ct);
        return perms.TryGetValue("AIGemini", out var p) && need(p);
    }

    ObjectResult Forbidden() => StatusCode(403, AppResponse<object>.Fail("Tài khoản không có quyền sửa thiết lập Trợ lý AI."));

    [HttpGet("memories")]
    public async Task<IActionResult> Memories(CancellationToken ct)
    {
        var canEdit = await CanEditAsync(ct);
        if (!canEdit && !await HasAsync(p => p.CanView, ct)) return Forbidden();
        var storeId = RequiredStoreId;
        var rows = await db.AiStoreMemories.AsNoTracking().Where(m => m.StoreId == storeId)
            .OrderByDescending(m => m.Status == AiStoreLearning.PendingStatus).ThenByDescending(m => m.UpdatedAt ?? m.CreatedAt)
            .Take(AiStoreLearning.MaxPerStore).ToListAsync(ct);
        var ids = rows.Select(r => Guid.TryParse(r.CreatedBy, out var u) ? u : Guid.Empty).Where(u => u != Guid.Empty).Distinct().ToList();
        var people = ids.Count == 0 ? [] : await db.Users.AsNoTracking().Where(u => ids.Contains(u.Id))
            .Select(u => new { u.Id, u.FirstName, u.LastName, u.UserName })
            .ToDictionaryAsync(u => u.Id, u => $"{u.FirstName} {u.LastName}".Trim() is { Length: > 0 } n ? n : u.UserName ?? "", ct);
        var since = DateTime.UtcNow.AddDays(-30);
        var rated = db.AiAnswerFeedbacks.AsNoTracking().Where(f => f.StoreId == storeId && f.CreatedAt >= since);
        // Câu trả lời của người khác có thể chứa lương, doanh thu — chỉ người có quyền sửa mới xem danh sách câu sai.
        var wrong = canEdit
            ? await rated.Where(f => f.Rating < 0).OrderByDescending(f => f.CreatedAt).Take(30)
                .Select(f => new WrongRow(f.Id, f.Question, f.Answer.Length > 600 ? f.Answer.Substring(0, 600) + "…" : f.Answer, f.Correction, f.Provider, f.CreatedAt)).ToListAsync(ct)
            : [];
        return Ok(AppResponse<MemoriesDto>.Success(new MemoriesDto(canEdit,
            rows.Select(r => View(r, Guid.TryParse(r.CreatedBy, out var u) ? people.GetValueOrDefault(u) : null)).ToList(),
            await rated.CountAsync(f => f.Rating > 0, ct), await rated.CountAsync(f => f.Rating < 0, ct), wrong)));
    }

    static MemoryRow View(AiStoreMemory m, string? by = null) =>
        new(m.Id, m.Kind, m.Phrase, m.Meaning, m.TargetId, m.Source, m.Status, m.UseCount, m.UpdatedAt ?? m.CreatedAt, by);

    [HttpPost("memories")]
    public async Task<IActionResult> Add([FromBody] MemoryDto dto, CancellationToken ct)
    {
        if (!await CanEditAsync(ct)) return Forbidden();
        if (Problem(dto) is { } why) return BadRequest(AppResponse<MemoryRow>.Fail(why));
        var storeId = RequiredStoreId;
        if (dto.ProductId is Guid pid)
        {
            var name = await db.PosProducts.AsNoTracking().Where(p => p.Id == pid && p.StoreId == storeId && p.Deleted == null).Select(p => p.Name).FirstOrDefaultAsync(ct);
            if (name == null) return BadRequest(AppResponse<MemoryRow>.Fail("Không tìm thấy mặt hàng này."));
            dto.Meaning = name;
        }
        if (await db.AiStoreMemories.CountAsync(m => m.StoreId == storeId, ct) >= AiStoreLearning.MaxPerStore)
            return BadRequest(AppResponse<MemoryRow>.Fail($"Trợ lý nhớ tối đa {AiStoreLearning.MaxPerStore} điều — xóa bớt điều cũ rồi thêm."));
        dto.Source = dto.Source == "taught" ? "taught" : "manual";
        var row = await SaveMemoryAsync(dto, active: true, ct);
        AiStoreLearning.Forget(cache, storeId);
        return Ok(AppResponse<MemoryRow>.Success(View(row)));
    }

    [HttpPut("memories/{id:guid}")]
    public async Task<IActionResult> Update(Guid id, [FromBody] MemoryDto dto, CancellationToken ct)
    {
        if (!await CanEditAsync(ct)) return Forbidden();
        var storeId = RequiredStoreId;
        var row = await db.AiStoreMemories.AsTracking().FirstOrDefaultAsync(m => m.Id == id && m.StoreId == storeId, ct);
        if (row == null) return NotFound(AppResponse<MemoryRow>.Fail("Điều này đã bị xóa."));
        // Tên gọi của món: chỉ đổi được chữ người ta gọi, tên hàng lấy từ danh mục.
        if (row.Kind == AiStoreLearning.Alias) dto.Meaning = row.Meaning;
        if (Problem(dto) is { } why) return BadRequest(AppResponse<MemoryRow>.Fail(why));
        var key = AiStoreLearning.KeyOf(dto.Phrase);
        if (await db.AiStoreMemories.AnyAsync(m => m.StoreId == storeId && m.Kind == row.Kind && m.Key == key && m.Id != id, ct))
            return BadRequest(AppResponse<MemoryRow>.Fail($"Đã có điều khác về «{dto.Phrase.Trim()}»."));
        row.Phrase = AiStoreLearning.Cut(dto.Phrase.Trim(), 200);
        row.Key = key;
        row.Meaning = AiStoreLearning.Cut(dto.Meaning.Trim(), 500);
        row.Status = AiStoreLearning.Active;
        row.UpdatedAt = DateTime.UtcNow;
        row.UpdatedBy = CurrentUserId.ToString();
        await db.SaveChangesAsync(ct);
        AiStoreLearning.Forget(cache, storeId);
        return Ok(AppResponse<MemoryRow>.Success(View(row)));
    }

    /// <summary>Duyệt góp ý của nhân viên → trợ lý dùng ngay.</summary>
    [HttpPost("memories/{id:guid}/approve")]
    public async Task<IActionResult> Approve(Guid id, CancellationToken ct)
    {
        if (!await CanEditAsync(ct)) return Forbidden();
        var storeId = RequiredStoreId;
        var (now, by) = (DateTime.UtcNow, CurrentUserId.ToString());
        var n = await db.AiStoreMemories.Where(m => m.Id == id && m.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(m => m.Status, AiStoreLearning.Active).SetProperty(m => m.UpdatedAt, now).SetProperty(m => m.UpdatedBy, by), ct);
        if (n == 0) return NotFound(AppResponse<bool>.Fail("Điều này đã bị xóa."));
        AiStoreLearning.Forget(cache, storeId);
        return Ok(AppResponse<bool>.Success(true));
    }

    [HttpDelete("memories/{id:guid}")]
    public async Task<IActionResult> Delete(Guid id, CancellationToken ct)
    {
        if (!await CanEditAsync(ct)) return Forbidden();
        var storeId = RequiredStoreId;
        await db.AiStoreMemories.Where(m => m.Id == id && m.StoreId == storeId).ExecuteDeleteAsync(ct);
        AiStoreLearning.Forget(cache, storeId);
        return Ok(AppResponse<bool>.Success(true));
    }

    static string? Problem(MemoryDto dto)
    {
        if (AiStoreLearning.KeyOf(dto.Phrase).Length < 2) return "Nhập tên gọi / chủ đề (ít nhất 2 ký tự).";
        if (dto.ProductId == null && string.IsNullOrWhiteSpace(dto.Meaning)) return "Nhập nội dung cần nhớ.";
        if (dto.Phrase.Trim().Length > 200 || dto.Meaning.Trim().Length > 500) return "Nội dung quá dài (tên gọi 200, nội dung 500 ký tự).";
        return AiStoreLearning.Sensitive(dto.Phrase + " " + dto.Meaning)
            ? "Không ghi nhớ mật khẩu, giấy tờ hay lương của ai — mọi người dùng trợ lý của cửa hàng đều hỏi ra được." : null;
    }

    /// <summary>Thêm hoặc ghi đè điều cùng tên. Góp ý chờ duyệt không đè lên điều đang dùng.</summary>
    async Task<AiStoreMemory> SaveMemoryAsync(MemoryDto dto, bool active, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var kind = dto.ProductId != null ? AiStoreLearning.Alias : AiStoreLearning.Fact;
        var key = AiStoreLearning.KeyOf(dto.Phrase);
        var row = await db.AiStoreMemories.AsTracking().FirstOrDefaultAsync(m => m.StoreId == storeId && m.Kind == kind && m.Key == key, ct);
        if (row != null && !active && row.Status == AiStoreLearning.Active) return row;
        if (row == null)
        {
            row = new AiStoreMemory { Id = Guid.NewGuid(), StoreId = storeId, Kind = kind, Key = key, CreatedBy = CurrentUserId.ToString() };
            db.AiStoreMemories.Add(row);
        }
        else
        {
            row.UpdatedAt = DateTime.UtcNow;
            row.UpdatedBy = CurrentUserId.ToString();
        }
        row.Phrase = AiStoreLearning.Cut(dto.Phrase.Trim(), 200);
        row.Meaning = AiStoreLearning.Cut(dto.Meaning.Trim(), 500);
        row.TargetId = dto.ProductId;
        row.Source = dto.Source ?? "manual";
        row.Status = active ? AiStoreLearning.Active : AiStoreLearning.PendingStatus;
        await db.SaveChangesAsync(ct);
        return row;
    }
}
