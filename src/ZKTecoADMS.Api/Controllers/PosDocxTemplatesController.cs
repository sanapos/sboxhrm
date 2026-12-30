using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Mẫu Word báo giá / hợp đồng / biên bản giữ nguyên bố cục: tải .docx lên → AI chỉ chỗ dữ liệu động
/// → chèn mã trường {Field} vào đúng vị trí trong file → người dùng xem lại / bỏ chỗ nhận sai.
/// </summary>
[ApiController]
[Authorize]
[Route("api/pos/print-templates/docx")]
public class PosDocxTemplatesController(
    ZKTecoDbContext db,
    IWebHostEnvironment env,
    PosDocxTemplateAiService ai,
    ILogger<PosDocxTemplatesController> logger) : AuthenticatedControllerBase
{
    const long MaxBytes = 15 * 1024 * 1024;
    static readonly JsonSerializerOptions JsonOpts = new(JsonSerializerDefaults.Web);

    public sealed record MappingItem(string ParagraphId, string Find, string Field, string? Context, int? Start = null, string? Text = null);

    public sealed record MappingDto(
        Guid TemplateId,
        string Name,
        string DocumentType,
        List<MappingItem> Replacements,
        List<string> RemoveRowParagraphIds,
        List<string> Warnings,
        bool AiUsed,
        List<ParagraphItem> Paragraphs,
        // false = mẫu nháp vừa tải lên, chưa dùng để in (bật khi người dùng Lưu ở màn xem lại).
        bool IsActive,
        // Mã trường dùng được cho loại chứng từ của mẫu (ô chọn trường chỉ hiện các trường này).
        List<string> AllowedFields);

    public sealed record ParagraphItem(string Id, string Text, bool InTable);

    /// <param name="Activate">Mẫu nháp (vừa tải lên) → bật dùng để in sau khi người dùng đã xem lại và bấm «Lưu &amp; dùng mẫu».</param>
    public sealed record SaveMappingRequest(List<MappingItem> Replacements, List<string>? RemoveRowParagraphIds, bool Activate = false);

    sealed record StoredMapping(List<DocxReplacement> Replacements, List<string> RemoveRowParagraphIds);

    /// <summary>Danh mục trường cho ô chọn trên màn xem lại.</summary>
    [HttpGet("fields")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.View)]
    public ActionResult<AppResponse<object>> Fields() => Ok(AppResponse<object>.Success(new
    {
        document = PosDocxTemplateAiService.DocumentFields.Select(x => new { key = x.Key, label = x.Value }),
        line = PosDocxTemplateAiService.LineFields.Select(x => new { key = x.Key, label = x.Value }),
        stage = PosDocxTemplateAiService.StageFields.Select(x => new { key = x.Key, label = x.Value }),
    }));

    /// <summary>Thời gian tối đa chờ AI đọc mẫu (client chờ 200 giây — trả kết quả trước khi client bỏ cuộc).</summary>
    static readonly TimeSpan AiTimeout = TimeSpan.FromSeconds(150);

    [HttpPost("import")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Create)]
    [RequestSizeLimit(MaxBytes + 1_000_000)]
    public async Task<ActionResult<AppResponse<MappingDto>>> Import(
        IFormFile? file,
        [FromForm] PosPrintDocumentType documentType = PosPrintDocumentType.Quote,
        [FromForm] string? name = null,
        [FromForm] bool useAi = true,
        CancellationToken ct = default)
    {
        if (file == null || file.Length == 0)
            return BadRequest(AppResponse<MappingDto>.Fail("Chọn file Word (.docx)."));
        if (!string.Equals(Path.GetExtension(file.FileName), ".docx", StringComparison.OrdinalIgnoreCase))
            return BadRequest(AppResponse<MappingDto>.Fail("Chỉ nhận file .docx (Word 2007 trở lên). File .doc cũ: mở bằng Word → Lưu thành .docx."));
        if (file.Length > MaxBytes)
            return BadRequest(AppResponse<MappingDto>.Fail("File quá lớn (tối đa 15 MB)."));
        if (!PosDocxTemplateAiService.SupportsWord(documentType))
            return BadRequest(AppResponse<MappingDto>.Fail("Loại chứng từ này chưa in bằng mẫu Word — dùng mẫu HTML."));

        byte[] original;
        await using (var ms = new MemoryStream())
        {
            await file.CopyToAsync(ms, ct);
            original = ms.ToArray();
        }

        List<DocxParagraph> paragraphs;
        try
        {
            paragraphs = DocxTemplateEngine.ExtractParagraphs(original);
        }
        catch (Exception ex) when (ex is InvalidOperationException or InvalidDataException or System.Xml.XmlException)
        {
            logger.LogWarning(ex, "Read docx template failed for store {StoreId}", CurrentStoreId);
            return BadRequest(AppResponse<MappingDto>.Fail(UserErrorText.For(ex, "File Word bị lỗi hoặc có mật khẩu. Mở bằng Word, lưu lại rồi tải lên lần nữa.")));
        }
        if (paragraphs.Count == 0)
            return BadRequest(AppResponse<MappingDto>.Fail("File Word không có nội dung chữ."));

        // AI đọc mẫu dài > 60 giây — giữ kết nối để nginx không cắt (504).
        return KeepAliveJsonResult.For(ImportCoreAsync);

        async Task<ActionResult<AppResponse<MappingDto>>> ImportCoreAsync()
        {
            // Lưu file + mẫu NHÁP (chưa dùng để in) TRƯỚC khi gọi AI: client hết giờ chờ rồi gửi lại cũng không sinh
            // mẫu đang dùng trùng lặp; báo giá / hóa đơn chỉ tự chọn mẫu đang bật → không in nhầm file gốc của khách cũ.
            var template = new PosPrintTemplate
            {
                Id = Guid.NewGuid(),
                StoreId = RequiredStoreId,
                Name = PosPrintTemplatesController.FitName(string.IsNullOrWhiteSpace(name) ? Path.GetFileNameWithoutExtension(file.FileName) : name),
                DocumentType = documentType,
                PaperSize = DocxTemplateEngine.DetectPaperSize(original) ?? PosPrintPaperSize.A4,
                IsActive = false,
                CreatedBy = CurrentUserEmail,
            };
            template.DocxFilePath = RelativePath(template.StoreId, template.Id);
            await System.IO.File.WriteAllBytesAsync(OrigPath(template), original, ct);

            // Quy tắc (nhãn + chỗ trống «……») bổ sung chỗ AI chưa gắn — và vẫn chạy khi AI lỗi / hết lượt.
            var rules = PosDocxTemplateAiService.AdaptToDocumentType(DocxRuleDetector.Detect(paragraphs), documentType);
            var applied = await ApplyAndSaveAsync(template, original, rules, [], ct);
            db.PosPrintTemplates.Add(template);
            await db.SaveChangesAsync(ct);

            var analysis = new DocxTemplateAnalysis([], [], []);
            var aiUsed = false;
            if (useAi)
            {
                using var aiCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                aiCts.CancelAfter(AiTimeout);
                try
                {
                    var title = PosDocxTemplateAiService.IsCommercial(documentType)
                        ? PosQuoteDocumentHtml.TitleOf(KindOf(documentType))
                        : PosPrintTemplateDefaults.DocumentTitle(documentType);
                    analysis = await ai.AnalyzeAsync(paragraphs, title, documentType, aiCts.Token);
                    aiUsed = true;
                }
                catch (Exception ex) when (ex is AiApiException or InvalidOperationException or JsonException)
                {
                    // Vẫn lưu mẫu (chưa gắn trường) để người dùng tự gắn / thử lại AI.
                    logger.LogWarning(ex, "AI docx analysis failed");
                    analysis = new DocxTemplateAnalysis([], [], [UserErrorText.For(ex, "AI trả kết quả không đọc được — gắn trường thủ công hoặc thử lại.")]);
                }
                catch (OperationCanceledException) when (!ct.IsCancellationRequested)
                {
                    // Hết thời gian chờ AI (không phải người dùng hủy): mẫu đã lưu dạng nháp → gắn tay / thử lại.
                    logger.LogWarning("AI docx analysis timed out after {Seconds}s", AiTimeout.TotalSeconds);
                    analysis = new DocxTemplateAnalysis([], [], [
                        $"AI đọc mẫu quá lâu (quá {AiTimeout.TotalSeconds:0} giây) nên đã dừng — mẫu đã lưu dạng nháp, gắn trường thủ công "
                        + "hoặc xóa mẫu rồi tải lại để thử AI lần nữa."]);
                }
                catch (HttpRequestException ex)
                {
                    logger.LogWarning("AI docx analysis network error: {Message}", ex.Message);
                    analysis = new DocxTemplateAnalysis([], [], [
                        "Không kết nối được dịch vụ AI — mẫu đã lưu dạng nháp, gắn trường thủ công hoặc thử lại sau."]);
                }
            }

            var warnings = analysis.Warnings.ToList();
            var removeRows = new List<string>();
            if (aiUsed)
            {
                var replacements = DocxRuleDetector.Merge(paragraphs, analysis.Replacements, rules);
                var ruleAdded = replacements.Count - analysis.Replacements.Count;
                if (ruleAdded > 0)
                    warnings.Add($"Nhận thêm {ruleAdded} chỗ trống theo nhãn (Họ tên, MST, Địa chỉ…) — kiểm tra lại.");
                removeRows = analysis.RemoveRowParagraphIds;
                applied = await ApplyAndSaveAsync(template, original, replacements, removeRows, ct);
                await db.SaveChangesAsync(ct);
            }
            else if (applied.Count > 0)
                warnings.Add($"Nhận {applied.Count} chỗ trống theo nhãn (Họ tên, MST, Địa chỉ…) — kiểm tra lại.");
            // Luôn soát sau khi gộp (kể cả AI lỗi): số tiền / tên còn chữ cứng, bảng hàng / tổng cộng chưa gắn.
            warnings.AddRange(PosDocxTemplateAiService.ReviewWarnings(applied, paragraphs, documentType));
            return Ok(AppResponse<MappingDto>.Success(ToDto(template, applied, removeRows, paragraphs, warnings, aiUsed)));
        }
    }

    [HttpGet("{id:guid}/mapping")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<MappingDto>>> GetMapping(Guid id, CancellationToken ct)
    {
        var t = await FindAsync(id, ct);
        if (t == null) return NotFound(AppResponse<MappingDto>.Fail("Không tìm thấy mẫu Word"));
        var stored = ReadMapping(t);
        var paragraphs = DocxTemplateEngine.ExtractParagraphs(await System.IO.File.ReadAllBytesAsync(OrigPath(t), ct));
        var resolved = Resolve(stored.Replacements, paragraphs);
        return Ok(AppResponse<MappingDto>.Success(ToDto(t, resolved, stored.RemoveRowParagraphIds, paragraphs,
            PosDocxTemplateAiService.ReviewWarnings(resolved, paragraphs, t.DocumentType), false)));
    }

    /// <summary>
    /// Trang HTML soạn mẫu (dựng từ file GỐC + các chỗ đã gắn): bôi đen chữ để gắn trường, bấm ô trường để đổi / bỏ,
    /// chuột phải một dòng bảng để bỏ / giữ dòng mẫu. Trang báo thao tác lên màn cha qua postMessage.
    /// </summary>
    [HttpGet("{id:guid}/editor")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Editor(Guid id, CancellationToken ct)
    {
        var t = await FindAsync(id, ct);
        if (t == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy mẫu Word"));
        var original = await System.IO.File.ReadAllBytesAsync(OrigPath(t), ct);
        var stored = ReadMapping(t);
        var paragraphs = DocxTemplateEngine.ExtractParagraphs(original);
        var ranges = Resolve(stored.Replacements, paragraphs)
            .GroupBy(r => r.ParagraphId)
            .ToDictionary(g => g.Key, g => g.Select(r => new DocxHtmlRenderer.Range(r.Start!.Value, r.Find.Length, r.Field, r.Text)).ToList());
        try
        {
            var html = DocxHtmlRenderer.Render(original, ranges, stored.RemoveRowParagraphIds.ToHashSet(), FieldLabels(),
                PosDocxTemplateAiService.LineFields.Keys.Concat(PosDocxTemplateAiService.StageFields.Keys).ToHashSet());
            return Ok(AppResponse<object>.Success(new { html }));
        }
        catch (Exception ex) when (ex is InvalidOperationException or InvalidDataException or System.Xml.XmlException)
        {
            logger.LogWarning(ex, "Docx editor render failed for {Id}", id);
            return BadRequest(AppResponse<object>.Fail("Không dựng được trang soạn cho file Word này — dùng tab «Trường đã gắn»."));
        }
    }

    /// <summary>Gắn vị trí (Start) cho các chỗ đã lưu theo chữ gốc của đoạn — giống lúc áp vào file.</summary>
    static List<DocxReplacement> Resolve(List<DocxReplacement> stored, List<DocxParagraph> paragraphs)
    {
        var text = paragraphs.ToDictionary(p => p.Id, p => p.Text);
        return stored.GroupBy(r => r.ParagraphId)
            // Đoạn trống (ô bảng trống) không có trong danh sách đoạn chữ → vẫn giữ chỗ chèn trường.
            .SelectMany(g => DocxTemplateEngine.ResolveRanges(text.TryGetValue(g.Key, out var tx) ? tx : "", g))
            .ToList();
    }

    /// <summary>Áp lại từ file gốc theo danh sách người dùng đã duyệt.</summary>
    [HttpPut("{id:guid}/mapping")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<MappingDto>>> SaveMapping(Guid id, [FromBody] SaveMappingRequest request, CancellationToken ct)
    {
        var t = await FindAsync(id, ct, track: true);
        if (t == null) return NotFound(AppResponse<MappingDto>.Fail("Không tìm thấy mẫu Word"));
        // Trường dùng được cho loại chứng từ (kể cả đợt thanh toán) + trường đã lưu sẵn trong mẫu
        // (mẫu cũ gắn trường ngoài danh sách vẫn giữ — bỏ đi thì in ra chữ cứng của mẫu gốc).
        var typeFields = PosDocxTemplateAiService.FieldsFor(t.DocumentType);
        var storedFields = ReadMapping(t).Replacements.Select(r => r.Field).ToHashSet();
        var allowed = typeFields.AllKeys.Concat(storedFields)
            .Append(DocxTemplateEngine.TextField).Append(DocxTemplateEngine.ClearField).ToHashSet();
        var requested = (request.Replacements ?? [])
            .Where(r => !string.IsNullOrEmpty(r.Find) || r.Start != null)
            .ToList();
        var replacements = requested
            .Where(r => allowed.Contains(r.Field))
            .Select(r => new DocxReplacement(r.ParagraphId, r.Find ?? "", r.Field, r.Start, r.Text))
            .ToList();
        var original = await System.IO.File.ReadAllBytesAsync(OrigPath(t), ct);
        var applied = await ApplyAndSaveAsync(t, original, replacements, request.RemoveRowParagraphIds ?? [], ct);
        if (request.Activate) t.IsActive = true;
        t.UpdatedAt = DateTime.UtcNow;
        t.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync(ct);
        var paragraphs = DocxTemplateEngine.ExtractParagraphs(original);
        var warnings = new List<string>();
        var rejected = requested.Where(r => !allowed.Contains(r.Field)).Select(r => r.Field).Distinct().ToList();
        if (rejected.Count > 0)
            warnings.Add($"Bỏ {rejected.Count} trường không dùng cho loại chứng từ này: {string.Join(", ", rejected.Take(5))}");
        var outOfType = applied.Select(r => r.Field)
            .Where(f => f is not (DocxTemplateEngine.TextField or DocxTemplateEngine.ClearField) && !typeFields.Contains(f))
            .Distinct().ToList();
        if (outOfType.Count > 0)
            warnings.Add($"Trường không có dữ liệu ở loại chứng từ này (in ra để trống): {string.Join(", ", outOfType.Take(5))}");
        var skipped = replacements.Count - applied.Count;
        if (skipped > 0) warnings.Add($"{skipped} chỗ không tìm thấy trong file gốc");
        warnings.AddRange(PosDocxTemplateAiService.ReviewWarnings(applied, paragraphs, t.DocumentType));
        return Ok(AppResponse<MappingDto>.Success(ToDto(t, applied, request.RemoveRowParagraphIds ?? [], paragraphs, warnings, false)));
    }

    /// <summary>Tải file mẫu đã gắn mã trường để chỉnh tay trong Word.</summary>
    [HttpGet("{id:guid}/file")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.View)]
    public async Task<IActionResult> Download(Guid id, CancellationToken ct)
    {
        var t = await FindAsync(id, ct);
        if (t == null) return NotFound();
        var bytes = await System.IO.File.ReadAllBytesAsync(TemplatePath(t), ct);
        return File(bytes, "application/vnd.openxmlformats-officedocument.wordprocessingml.document", $"{t.Name}.docx");
    }

    /// <summary>Tải lên bản mẫu đã chỉnh tay (giữ nguyên mã {Field} đã có) — thay mẫu hiện tại, không gọi AI.</summary>
    [HttpPost("{id:guid}/file")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Edit)]
    [RequestSizeLimit(MaxBytes + 1_000_000)]
    public async Task<ActionResult<AppResponse<object>>> Replace(Guid id, IFormFile? file, CancellationToken ct)
    {
        var t = await FindAsync(id, ct, track: true);
        if (t == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy mẫu Word"));
        if (file == null || file.Length == 0 || file.Length > MaxBytes)
            return BadRequest(AppResponse<object>.Fail("Chọn file .docx (tối đa 15 MB)."));
        if (!string.Equals(Path.GetExtension(file.FileName), ".docx", StringComparison.OrdinalIgnoreCase))
            return BadRequest(AppResponse<object>.Fail("Chỉ nhận file .docx (Word 2007 trở lên). File .doc cũ: mở bằng Word → Lưu thành .docx."));
        byte[] bytes;
        await using (var ms = new MemoryStream())
        {
            await file.CopyToAsync(ms, ct);
            bytes = ms.ToArray();
        }
        try
        {
            DocxTemplateEngine.ExtractParagraphs(bytes);
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
        catch (Exception)
        {
            return BadRequest(AppResponse<object>.Fail("File Word không hợp lệ."));
        }
        // Bản chỉnh tay là mẫu mới → cũng làm "gốc" (ánh xạ cũ không còn đúng vị trí).
        await System.IO.File.WriteAllBytesAsync(OrigPath(t), bytes, ct);
        await System.IO.File.WriteAllBytesAsync(TemplatePath(t), bytes, ct);
        t.DocxMappingJson = JsonSerializer.Serialize(new StoredMapping([], []), JsonOpts);
        t.HtmlContent = DocxTemplateEngine.ToPlainHtml(bytes);
        if (DocxTemplateEngine.DetectPaperSize(bytes) is { } paper) t.PaperSize = paper;
        t.UpdatedAt = DateTime.UtcNow;
        t.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync(ct);
        return Ok(AppResponse<object>.Success(new { ok = true }));
    }

    /// <summary>
    /// PDF xem trước giống bản in (dựng từ đúng file Word bằng LibreOffice):
    /// <c>original</c> = file gốc khách tải lên; <c>fields</c> = mẫu với các trường tô màu [Tên trường];
    /// <c>sample</c> = mẫu điền dữ liệu mẫu (in thử). Lưu tạm theo thời điểm sửa file để mở lại nhanh.
    /// </summary>
    [HttpGet("{id:guid}/preview")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.View)]
    public async Task<IActionResult> Preview(Guid id, [FromQuery] string view = "fields",
        [FromQuery] Guid? quoteId = null, CancellationToken ct = default)
    {
        var t = await FindAsync(id, ct);
        if (t == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy mẫu Word"));
        if (quoteId is { } qid) return await PreviewWithQuoteAsync(t, qid, ct);
        view = view is "original" or "sample" ? view : "fields";
        var source = view == "original" ? OrigPath(t) : TemplatePath(t);
        if (!System.IO.File.Exists(source))
            return NotFound(AppResponse<object>.Fail("Thiếu file mẫu trên máy chủ — tải lại file Word."));

        // Bản PDF lưu tạm: đuôi lạ (máy chủ tĩnh không phát file đuôi lạ) → chỉ đọc được qua API có đăng nhập.
        // Bản cũ «.pdf» nằm trong wwwroot ai có link cũng tải được → xóa.
        DeleteLegacyPreviewCache(TemplatePath(t));
        var cache = PreviewCachePath(TemplatePath(t), view);
        var stamp = System.IO.File.GetLastWriteTimeUtc(source);
        // Dữ liệu mẫu có ngày hôm nay → chỉ dùng lại trong ngày.
        var fresh = System.IO.File.Exists(cache)
            && System.IO.File.GetLastWriteTimeUtc(cache) >= stamp
            && (view != "sample" || System.IO.File.GetLastWriteTimeUtc(cache).AddHours(7).Date == DateTime.UtcNow.AddHours(7).Date);
        if (!fresh)
        {
            var bytes = await System.IO.File.ReadAllBytesAsync(source, ct);
            var docx = view switch
            {
                "fields" => DocxTemplateEngine.HighlightFields(bytes, FieldLabels()),
                "sample" => RenderSample(bytes),
                _ => bytes,
            };
            try
            {
                var converter = HttpContext.RequestServices.GetRequiredService<OfficePdfConverter>();
                var pdf = await converter.ToPdfAsync(docx, ".docx", ct);
                await System.IO.File.WriteAllBytesAsync(cache, pdf, ct);
            }
            catch (InvalidOperationException ex)
            {
                return BadRequest(AppResponse<object>.Fail(ex.Message));
            }
        }
        return File(await System.IO.File.ReadAllBytesAsync(cache, ct), "application/pdf", $"{t.Name}-{view}.pdf");
    }

    /// <summary>In thử mẫu Word với một báo giá thật của cửa hàng (đủ đợt thanh toán, số đã thu…) — không lưu cache.</summary>
    async Task<IActionResult> PreviewWithQuoteAsync(PosPrintTemplate t, Guid quoteId, CancellationToken ct)
    {
        var quote = await db.PosQuotes.AsNoTracking().Include(x => x.Lines)
            .FirstOrDefaultAsync(x => x.Id == quoteId && x.StoreId == t.StoreId && x.Deleted == null, ct);
        if (quote == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy báo giá"));
        // Như màn báo giá: phải có quyền Xem báo giá, và chỉ quản lý xem được báo giá của người khác.
        // Trước đây chỉ cần quyền Xem mẫu in (thu ngân có sẵn) → xem PDF đầy đủ báo giá của nhân viên khác.
        var ownsQuote = (EmployeeId is Guid empId && quote.QuotedByEmployeeId == empId)
            || string.Equals(quote.QuotedBy, CurrentUserEmail, StringComparison.OrdinalIgnoreCase)
            || string.Equals(quote.CreatedBy, CurrentUserEmail, StringComparison.OrdinalIgnoreCase);
        if (!await HasModuleActionAsync("PosQuotes", ModulePermissionAction.View, ct) || (!IsManager && !ownsQuote))
            return StatusCode(403, AppResponse<object>.Fail("Không có quyền xem báo giá này"));
        var path = TemplatePath(t);
        if (!System.IO.File.Exists(path))
            return NotFound(AppResponse<object>.Fail("Thiếu file mẫu trên máy chủ — tải lại file Word."));
        var kind = PosDocxTemplateAiService.IsCommercial(t.DocumentType) ? KindOf(t.DocumentType) : PosQuoteDocumentKind.Quote;
        var (data, lines) = await PosQuoteDocumentHtml.BuildFieldsAsync(
            db, quote, kind, quote.QuoteNo, quote.Note, quote.IncludeImages, env.ContentRootPath);
        var docx = DocxTemplateEngine.Render(await System.IO.File.ReadAllBytesAsync(path, ct), data,
            lines.Cast<IReadOnlyDictionary<string, string>>().ToList());
        try
        {
            var converter = HttpContext.RequestServices.GetRequiredService<OfficePdfConverter>();
            return File(await converter.ToPdfAsync(docx, ".docx", ct), "application/pdf", $"{t.Name}-{quote.QuoteNo}.pdf");
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
    }

    public sealed record RenderRequest(
        Dictionary<string, string?>? Data,
        List<Dictionary<string, string?>>? Lines,
        string? Format,
        string? FileName);

    /// <summary>
    /// Điền dữ liệu chứng từ do máy bán hàng dựng sẵn (cùng bộ trường như mẫu HTML: hóa đơn, trả hàng, giao hàng…)
    /// vào mẫu Word → PDF (mặc định) hoặc .docx. Giá trị là chữ thuần; HTML (ảnh, con dấu) bị bỏ qua.
    /// </summary>
    [HttpPost("{id:guid}/render")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "PosSell", "PosSaleOrders", "PosSaleReturns", "PosPrintTemplates")]
    [RequestSizeLimit(5_000_000)]
    public async Task<IActionResult> RenderWithData(Guid id, [FromBody] RenderRequest body, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var t = await db.PosPrintTemplates.AsNoTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null && x.DocxFilePath != null, ct);
        if (t == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy mẫu Word"));
        var path = TemplatePath(t);
        if (!System.IO.File.Exists(path))
            return NotFound(AppResponse<object>.Fail("Thiếu file mẫu trên máy chủ — tải lại file Word."));

        static string Clean(string? v) => (v ?? "").Length > 4000 ? v![..4000] : v ?? "";
        // Logo / con dấu (ảnh nhúng data:) dài hơn chữ thường — cắt 4000 ký tự là hỏng ảnh.
        static string CleanImage(string? v) => (v ?? "").Length > 3_000_000 ? "" : v ?? "";
        var data = (body.Data ?? []).Where(kv => kv.Key.Length <= 60)
            .ToDictionary(kv => kv.Key, kv => DocxTemplateEngine.ImageKeys.Contains(kv.Key) ? CleanImage(kv.Value) : Clean(kv.Value));
        var lines = (body.Lines ?? []).Take(2000)
            .Select(l => (IReadOnlyDictionary<string, string>)l.Where(kv => kv.Key.Length <= 60)
                .ToDictionary(kv => kv.Key, kv => Clean(kv.Value)))
            .ToList();
        var filled = DocxTemplateEngine.Render(await System.IO.File.ReadAllBytesAsync(path, ct), data, lines);

        var name = string.Concat((body.FileName ?? t.Name).Where(c => char.IsLetterOrDigit(c) || c is '_' or '-'));
        if (name.Length == 0) name = "ChungTu";
        if (string.Equals(body.Format, "docx", StringComparison.OrdinalIgnoreCase))
            return File(filled, "application/vnd.openxmlformats-officedocument.wordprocessingml.document", name + ".docx");
        try
        {
            var converter = HttpContext.RequestServices.GetRequiredService<OfficePdfConverter>();
            return File(await converter.ToPdfAsync(filled, ".docx", ct), "application/pdf", name + ".pdf");
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<object>.Fail(ex.Message));
        }
    }

    static Dictionary<string, string> FieldLabels()
    {
        var labels = new Dictionary<string, string>();
        foreach (var (k, v) in PosDocxTemplateAiService.LineFields) labels[k] = v;
        foreach (var (k, v) in PosDocxTemplateAiService.StageFields) labels[k] = v;
        foreach (var (k, v) in PosDocxTemplateAiService.DocumentFields) labels[k] = v;
        return labels;
    }

    static byte[] RenderSample(byte[] template)
    {
        var (data, lines) = DocxTemplateEngine.SampleData();
        return DocxTemplateEngine.Render(template, data, lines);
    }

    // ─── Nội bộ ──────────────────────────────────────────────────────

    async Task<List<DocxReplacement>> ApplyAndSaveAsync(
        PosPrintTemplate t, byte[] original, List<DocxReplacement> replacements, List<string> removeRows, CancellationToken ct)
    {
        var (tokenized, applied) = DocxTemplateEngine.ApplyReplacements(original, replacements, removeRows);
        await System.IO.File.WriteAllBytesAsync(TemplatePath(t), tokenized, ct);
        t.DocxMappingJson = JsonSerializer.Serialize(new StoredMapping(applied, removeRows), JsonOpts);
        t.HtmlContent = DocxTemplateEngine.ToPlainHtml(tokenized);
        return applied;
    }

    Task<PosPrintTemplate?> FindAsync(Guid id, CancellationToken ct, bool track = false)
    {
        var storeId = RequiredStoreId;
        var q = track ? db.PosPrintTemplates.AsTracking() : db.PosPrintTemplates.AsNoTracking();
        return q.FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null && x.DocxFilePath != null, ct);
    }

    static StoredMapping ReadMapping(PosPrintTemplate t)
    {
        if (string.IsNullOrWhiteSpace(t.DocxMappingJson)) return new StoredMapping([], []);
        try
        {
            return JsonSerializer.Deserialize<StoredMapping>(t.DocxMappingJson, JsonOpts) ?? new StoredMapping([], []);
        }
        catch (JsonException)
        {
            return new StoredMapping([], []);
        }
    }

    static MappingDto ToDto(
        PosPrintTemplate t, List<DocxReplacement> applied, List<string> removeRows,
        List<DocxParagraph> paragraphs, List<string> warnings, bool aiUsed)
    {
        var textById = paragraphs.ToDictionary(p => p.Id, p => p.Text);
        return new MappingDto(
            t.Id, t.Name, t.DocumentType.ToString(),
            applied.Select(r => new MappingItem(r.ParagraphId, r.Find, r.Field,
                textById.TryGetValue(r.ParagraphId, out var ctx) ? (ctx.Length > 160 ? ctx[..160] + "…" : ctx) : null,
                r.Start, r.Text)).ToList(),
            removeRows, warnings, aiUsed,
            paragraphs.Select(p => new ParagraphItem(p.Id, p.Text, p.InTable)).ToList(),
            t.IsActive,
            PosDocxTemplateAiService.FieldsFor(t.DocumentType).AllKeys.ToList());
    }

    static PosQuoteDocumentKind KindOf(PosPrintDocumentType t) => t switch
    {
        PosPrintDocumentType.Contract => PosQuoteDocumentKind.Contract,
        PosPrintDocumentType.Handover => PosQuoteDocumentKind.Handover,
        PosPrintDocumentType.Acceptance => PosQuoteDocumentKind.Acceptance,
        PosPrintDocumentType.PaymentRequest => PosQuoteDocumentKind.PaymentRequest,
        PosPrintDocumentType.StockIssue => PosQuoteDocumentKind.StockIssue,
        _ => PosQuoteDocumentKind.Quote,
    };

    static string RelativePath(Guid storeId, Guid templateId) =>
        $"stores/{storeId:N}/print-templates/{templateId:N}.docxtpl";

    string WebRoot => Path.Combine(env.ContentRootPath, "wwwroot");

    string TemplatePath(PosPrintTemplate t)
    {
        var full = Path.GetFullPath(Path.Combine(WebRoot, t.DocxFilePath!));
        Directory.CreateDirectory(Path.GetDirectoryName(full)!);
        return full;
    }

    string OrigPath(PosPrintTemplate t) => TemplatePath(t) + ".orig";

    static readonly string[] PreviewViews = ["original", "fields", "sample"];

    static string PreviewCachePath(string templatePath, string view) => $"{templatePath}.{view}.pdfcache";

    static void DeleteLegacyPreviewCache(string templatePath)
    {
        foreach (var v in PreviewViews)
        {
            var legacy = $"{templatePath}.{v}.pdf";
            try
            {
                if (System.IO.File.Exists(legacy)) System.IO.File.Delete(legacy);
            }
            catch (IOException) { /* đang bị đọc — lần sau xóa */ }
            catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>Xóa bản PDF xem trước lưu tạm của mẫu Word (gọi khi xóa mẫu).</summary>
    public static void DeletePreviewCache(IWebHostEnvironment env, string? relativePath)
    {
        if (string.IsNullOrEmpty(relativePath)) return;
        var path = ResolveTemplateFile(env, relativePath);
        // Chỉ xóa trong thư mục mẫu in của cửa hàng (đường dẫn lưu trong DB).
        if (!path.StartsWith(Path.GetFullPath(Path.Combine(env.ContentRootPath, "wwwroot", "stores")), StringComparison.OrdinalIgnoreCase))
            return;
        DeleteLegacyPreviewCache(path);
        foreach (var v in PreviewViews)
        {
            try
            {
                var cache = PreviewCachePath(path, v);
                if (System.IO.File.Exists(cache)) System.IO.File.Delete(cache);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>
    /// Xóa mẫu Word: bỏ cả tệp mẫu (.docxtpl), bản gốc (.orig) và PDF xem trước. Trước đây chỉ xóa bản xem trước —
    /// tệp gốc (có thể chứa dữ liệu khách) nằm lại trên đĩa mãi.
    /// </summary>
    public static void DeleteTemplateFiles(IWebHostEnvironment env, string? relativePath)
    {
        if (string.IsNullOrEmpty(relativePath)) return;
        DeletePreviewCache(env, relativePath);
        var path = ResolveTemplateFile(env, relativePath);
        if (!path.StartsWith(Path.GetFullPath(Path.Combine(env.ContentRootPath, "wwwroot", "stores")), StringComparison.OrdinalIgnoreCase))
            return;
        foreach (var f in new[] { path, path + ".orig" })
        {
            try
            {
                if (System.IO.File.Exists(f)) System.IO.File.Delete(f);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>File mẫu đã gắn mã trường của một PosPrintTemplate (dùng khi xuất chứng từ).</summary>
    public static string ResolveTemplateFile(IWebHostEnvironment env, string relativePath) =>
        Path.GetFullPath(Path.Combine(env.ContentRootPath, "wwwroot", relativePath));
}
