using System.Collections.Generic;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/print-templates")]
[Authorize]
public class PosPrintTemplatesController(ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    public record PrintTemplateDto(
        Guid Id,
        string Name,
        string DocumentType,
        string PaperSize,
        string HtmlContent,
        bool IsDefault,
        bool IsActive,
        int SortOrder,
        DateTime CreatedAt,
        DateTime? UpdatedAt,
        Guid? SourceCatalogId = null,
        bool IsDocx = false);

    public record PrintTemplateCatalogDto(
        Guid Id,
        string Name,
        string DocumentType,
        string PaperSize,
        string HtmlContent,
        bool IsRecommended,
        bool IsActive,
        int SortOrder);

    public record PrintTemplateSaveDto(
        string Name,
        PosPrintDocumentType DocumentType,
        PosPrintPaperSize PaperSize,
        string HtmlContent,
        bool IsDefault,
        bool IsActive,
        int SortOrder);

    public record AdoptCatalogDto(bool SetAsDefault = true);

    public record PrintTemplatePresetDto(
        string PaperSize,
        string Name,
        string HtmlContent);

    static PrintTemplateDto ToDto(PosPrintTemplate t) => new(
        t.Id, t.Name, t.DocumentType.ToString(), t.PaperSize.ToString(),
        t.HtmlContent, t.IsDefault, t.IsActive, t.SortOrder,
        t.CreatedAt, t.UpdatedAt, t.SourceCatalogId, t.DocxFilePath != null);

    static PrintTemplateCatalogDto ToCatalogDto(PosPrintTemplateCatalog t) => new(
        t.Id, t.Name, t.DocumentType.ToString(), t.PaperSize.ToString(),
        t.HtmlContent, t.IsRecommended, t.IsActive, t.SortOrder);

    /// <summary>Mẫu của cửa hàng (đã clone / tự soạn) — sửa chỉ ảnh hưởng store này.</summary>
    [HttpGet]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> List(
        [FromQuery] PosPrintDocumentType? documentType,
        [FromQuery] bool? activeOnly)
    {
        var storeId = RequiredStoreId;
        await EnsureCatalogSeededAsync(documentType ?? PosPrintDocumentType.SaleInvoice);

        // Không còn auto-seed 4 khổ vào store — cửa hàng chọn từ catalog.
        // Nếu store chưa có mẫu: clone sẵn mẫu recommended (1 lần) để in không bị trống.
        if (documentType.HasValue)
        {
            await EnsureStoreHasAtLeastOneAsync(storeId, documentType.Value);
            await EnsureStoreHasK58Async(storeId, documentType.Value);
        }

        var query = dbContext.PosPrintTemplates.AsNoTracking()
            .Where(t => t.StoreId == storeId && t.Deleted == null);
        if (documentType.HasValue)
            query = query.Where(t => t.DocumentType == documentType.Value);
        if (activeOnly != false)
            query = query.Where(t => t.IsActive);

        var items = await query
            .OrderBy(t => t.DocumentType)
            .ThenBy(t => t.SortOrder)
            .ThenBy(t => t.Name)
            .Select(t => ToDto(t))
            .ToListAsync();

        return Ok(AppResponse<object>.Success(items));
    }

    /// <summary>Mẫu chung (1–3 / loại) — chỉ đọc khi chọn; sửa catalog không qua API store.</summary>
    [HttpGet("catalog")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ListCatalog(
        [FromQuery] PosPrintDocumentType documentType = PosPrintDocumentType.SaleInvoice)
    {
        await EnsureCatalogSeededAsync(documentType);
        var items = await dbContext.PosPrintTemplateCatalogs.AsNoTracking()
            .Where(t => t.DocumentType == documentType && t.Deleted == null && t.IsActive)
            .OrderBy(t => t.SortOrder)
            .ThenBy(t => t.Name)
            .Select(t => ToCatalogDto(t))
            .ToListAsync();
        return Ok(AppResponse<object>.Success(items));
    }

    /// <summary>Clone mẫu chung → bản cửa hàng (có thể đặt mặc định toàn store).</summary>
    [HttpPost("catalog/{catalogId:guid}/adopt")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Create)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> AdoptCatalog(
        Guid catalogId, [FromBody] AdoptCatalogDto? dto)
    {
        var storeId = RequiredStoreId;
        var setDefault = dto?.SetAsDefault ?? true;
        var catalog = await dbContext.PosPrintTemplateCatalogs.AsNoTracking()
            .FirstOrDefaultAsync(t => t.Id == catalogId && t.Deleted == null && t.IsActive);
        if (catalog == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy mẫu chung"));

        // Đã adopt cùng catalog → trả bản hiện có (hoặc tạo bản mới nếu user muốn nhiều bản chỉnh).
        var existing = await dbContext.PosPrintTemplates.AsTracking()
            .FirstOrDefaultAsync(t =>
                t.StoreId == storeId &&
                t.SourceCatalogId == catalogId &&
                t.Deleted == null);
        if (existing != null)
        {
            if (setDefault && (!existing.IsDefault || !existing.IsActive))
            {
                await ClearDefaultAsync(storeId, catalog.DocumentType, existing.Id);
                existing.IsDefault = true;
                existing.IsActive = true;
                existing.UpdatedAt = DateTime.UtcNow;
                existing.UpdatedBy = CurrentUserEmail;
                await dbContext.SaveChangesAsync();
            }
            return Ok(AppResponse<object>.Success(ToDto(existing)));
        }

        var now = DateTime.UtcNow;
        var entity = new PosPrintTemplate
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Name = catalog.Name,
            DocumentType = catalog.DocumentType,
            PaperSize = catalog.PaperSize,
            HtmlContent = catalog.HtmlContent,
            IsDefault = setDefault,
            IsActive = true,
            SortOrder = catalog.SortOrder,
            SourceCatalogId = catalog.Id,
            CreatedAt = now,
            CreatedBy = CurrentUserEmail,
        };
        if (setDefault)
            await ClearDefaultAsync(storeId, catalog.DocumentType, null);

        dbContext.PosPrintTemplates.Add(entity);
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(ToDto(entity)));
    }

    [HttpGet("{id:guid}")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Get(Guid id)
    {
        var storeId = RequiredStoreId;
        var t = await dbContext.PosPrintTemplates.AsNoTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (t == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy mẫu in"));
        return Ok(AppResponse<object>.Success(ToDto(t)));
    }

    [HttpGet("presets")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.View)]
    public ActionResult<AppResponse<object>> Presets(
        [FromQuery] PosPrintDocumentType documentType = PosPrintDocumentType.SaleInvoice)
    {
        var presets = PosPrintTemplateDefaults.CatalogSpecs(documentType)
            .Select(s => new PrintTemplatePresetDto(
                s.PaperSize.ToString(),
                s.Name,
                PosPrintTemplateDefaults.BuildHtml(documentType, s.PaperSize)))
            .ToList();
        return Ok(AppResponse<object>.Success(presets));
    }

    [HttpPost]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Create)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> Create([FromBody] PrintTemplateSaveDto dto)
    {
        if (string.IsNullOrWhiteSpace(dto.Name))
            return BadRequest(AppResponse<object>.Fail("Tên mẫu in không được trống"));
        if (string.IsNullOrWhiteSpace(dto.HtmlContent))
            return BadRequest(AppResponse<object>.Fail("Nội dung mẫu in không được trống"));
        if (dto.HtmlContent.Length > MaxTemplateHtmlChars)
            return BadRequest(AppResponse<object>.Fail("Mẫu in quá lớn — bớt ảnh nhúng / nội dung."));

        var storeId = RequiredStoreId;
        var now = DateTime.UtcNow;
        var entity = new PosPrintTemplate
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Name = FitName(dto.Name),
            DocumentType = dto.DocumentType,
            PaperSize = dto.PaperSize,
            HtmlContent = OfficePdfConverter.StripActiveContent(dto.HtmlContent),
            IsDefault = dto.IsDefault,
            IsActive = dto.IsActive,
            SortOrder = dto.SortOrder,
            CreatedAt = now,
            CreatedBy = CurrentUserEmail,
        };

        if (dto.IsDefault)
            await ClearDefaultAsync(storeId, dto.DocumentType, null);

        dbContext.PosPrintTemplates.Add(entity);
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(ToDto(entity)));
    }

    [HttpPut("{id:guid}")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> Update(Guid id, [FromBody] PrintTemplateSaveDto dto)
    {
        if (string.IsNullOrWhiteSpace(dto.Name))
            return BadRequest(AppResponse<object>.Fail("Tên mẫu in không được trống"));
        if (string.IsNullOrWhiteSpace(dto.HtmlContent))
            return BadRequest(AppResponse<object>.Fail("Nội dung mẫu in không được trống"));
        if (dto.HtmlContent.Length > MaxTemplateHtmlChars)
            return BadRequest(AppResponse<object>.Fail("Mẫu in quá lớn — bớt ảnh nhúng / nội dung."));

        var storeId = RequiredStoreId;
        var entity = await dbContext.PosPrintTemplates.AsTracking()
            .FirstOrDefaultAsync(t => t.Id == id && t.StoreId == storeId && t.Deleted == null);
        if (entity == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy mẫu in"));

        if (dto.IsDefault)
            await ClearDefaultAsync(storeId, dto.DocumentType, id);

        // Chỉ sửa bản cửa hàng — không đụng catalog / store khác.
        entity.Name = FitName(dto.Name);
        entity.DocumentType = dto.DocumentType;
        entity.PaperSize = dto.PaperSize;
        entity.HtmlContent = OfficePdfConverter.StripActiveContent(dto.HtmlContent);
        entity.IsDefault = dto.IsDefault;
        entity.IsActive = dto.IsActive;
        entity.SortOrder = dto.SortOrder;
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserEmail;

        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(ToDto(entity)));
    }

    [HttpPost("{id:guid}/set-default")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> SetDefault(Guid id)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosPrintTemplates.AsTracking()
            .FirstOrDefaultAsync(t => t.Id == id && t.StoreId == storeId && t.Deleted == null);
        if (entity == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy mẫu in"));
        // Mẫu đang tắt / mẫu Word nháp chưa xem lại: đặt mặc định là in bằng mẫu chưa dùng được.
        if (!entity.IsActive)
            return BadRequest(AppResponse<object>.Fail("Mẫu đang tắt (hoặc mẫu Word chưa lưu xong) — bật mẫu trước khi đặt mặc định."));

        await ClearDefaultAsync(storeId, entity.DocumentType, id);
        entity.IsDefault = true;
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(ToDto(entity)));
    }

    [HttpDelete("{id:guid}")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Delete)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> Delete(Guid id)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosPrintTemplates.AsTracking()
            .FirstOrDefaultAsync(t => t.Id == id && t.StoreId == storeId && t.Deleted == null);
        if (entity == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy mẫu in"));

        var wasDefault = entity.IsDefault;
        entity.Deleted = DateTime.UtcNow;
        entity.DeletedBy = CurrentUserEmail;
        entity.IsActive = false;
        entity.IsDefault = false;
        // Xóa đúng mẫu mặc định: chọn mẫu đang bật gần nhất cùng loại làm mặc định (trước đây loại chứng từ đó
        // không còn mẫu mặc định nào → máy in rơi về mẫu dựng sẵn, khác mẫu cửa hàng đang dùng).
        if (wasDefault)
        {
            var next = await dbContext.PosPrintTemplates.AsTracking()
                .Where(t => t.StoreId == storeId && t.Id != id && t.Deleted == null && t.IsActive
                    && t.DocumentType == entity.DocumentType)
                .OrderByDescending(t => t.UpdatedAt ?? t.CreatedAt)
                .FirstOrDefaultAsync();
            if (next != null) next.IsDefault = true;
        }
        await dbContext.SaveChangesAsync();
        // Mẫu Word: bỏ tệp mẫu, bản gốc và PDF xem trước lưu tạm (nằm trong wwwroot).
        if (entity.DocxFilePath != null)
            PosDocxTemplatesController.DeleteTemplateFiles(
                HttpContext.RequestServices.GetRequiredService<IWebHostEnvironment>(), entity.DocxFilePath);
        return Ok(AppResponse<object>.Success(null));
    }

    public record HtmlPdfPreviewDto(string Html);

    /// <summary>
    /// Xem trước chứng từ khổ trang (A4/A5) = đúng file PDF sẽ in / xuất: cùng HTML, cùng Chromium với
    /// «Xuất PDF» (trước đây xem trước dựng bằng trình hiển thị của app — chữ, giãn dòng, ngắt trang lệch bản in).
    /// Không cần quyền / gói «Mẫu in»: ai mở được chứng từ trong cửa hàng đều xem trước được — đường dẫn nằm
    /// ngoài /api/pos/print-templates để gói không có module mẫu in (chỉ Báo giá) vẫn gọi được.
    /// </summary>
    [HttpPost("/api/pos/print-preview/pdf")]
    [RequestSizeLimit(30_000_000)]
    public async Task<IActionResult> PdfPreview([FromBody] HtmlPdfPreviewDto body, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        if (string.IsNullOrWhiteSpace(body?.Html))
            return BadRequest(new { message = "Thiếu nội dung in" });
        // Dựng PDF tốn ~1 suất Chromium dùng chung toàn máy chủ: chặn một tài khoản gửi dồn làm nghẽn mọi cửa hàng.
        var cache = HttpContext.RequestServices.GetRequiredService<Microsoft.Extensions.Caching.Memory.IMemoryCache>();
        var rateKey = $"pdf-preview:{storeId}:{CurrentUserId}:{DateTime.UtcNow:yyyyMMddHHmm}";
        var used = cache.Get<int>(rateKey);
        if (used >= 20)
            return StatusCode(429, new { message = "Xem trước quá nhiều lần — đợi một phút rồi thử lại." });
        cache.Set(rateKey, used + 1, new MemoryCacheEntryOptions
        {
            AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(2),
            Size = 1,
        });
        try
        {
            var converter = HttpContext.RequestServices.GetRequiredService<OfficePdfConverter>();
            return File(await converter.HtmlToPdfAsync(body.Html, ct), "application/pdf", "preview.pdf");
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
    }

    [HttpPost("seed")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Create)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<object>>> Seed(
        [FromQuery] PosPrintDocumentType documentType = PosPrintDocumentType.SaleInvoice)
    {
        var storeId = RequiredStoreId;
        await EnsureCatalogSeededAsync(documentType);
        var adopted = await EnsureStoreHasAtLeastOneAsync(storeId, documentType);
        await EnsureStoreHasK58Async(storeId, documentType);
        return Ok(AppResponse<object>.Success(new { created = adopted ? 1 : 0 }));
    }

    /// <summary>Tem (sản phẩm / cân / thông số / tem ly): mẫu do trình soạn tem trên ứng dụng tạo (đặt tự do theo mm)
    /// — máy chủ không tạo mẫu HTML (trước đây tạo sẵn → hiện thành «mẫu kiểu cũ»).</summary>
    static bool IsDesignerLabel(PosPrintDocumentType t) => t is PosPrintDocumentType.BarcodeLabel
        or PosPrintDocumentType.ScaleLabel or PosPrintDocumentType.SpecLabel or PosPrintDocumentType.KitchenLabel;

    async Task EnsureCatalogSeededAsync(PosPrintDocumentType documentType)
    {
        if (IsDesignerLabel(documentType))
        {
            // Mẫu chung HTML cũ của tem → ẩn (không cho chọn nữa).
            var stale = await dbContext.PosPrintTemplateCatalogs.AsTracking()
                .Where(t => t.DocumentType == documentType && t.Deleted == null && t.IsActive)
                .ToListAsync();
            foreach (var t in stale)
            {
                t.IsActive = false;
                t.UpdatedAt = DateTime.UtcNow;
                t.UpdatedBy = "system";
            }
            if (stale.Count > 0) await dbContext.SaveChangesAsync();
            return;
        }
        var specs = PosPrintTemplateDefaults.CatalogSpecs(documentType);
        // AsTracking: DbContext mặc định NoTracking — thiếu là sửa tên / HTML / tắt mẫu thừa không bao giờ lưu
        // (báo giá còn mẫu chung «K80 ★» từ trước khi có A4, cửa hàng mới có thể nhận nhầm).
        var existing = await dbContext.PosPrintTemplateCatalogs.AsTracking()
            .Where(t => t.DocumentType == documentType && t.Deleted == null)
            .ToListAsync();

        var now = DateTime.UtcNow;
        var created = 0;
        var updated = 0;
        var used = new HashSet<Guid>();
        // HTML mẫu chung trước khi cập nhật — bản cửa hàng còn y hệt (chưa ai sửa) mới được theo bản mới.
        var oldHtmlByCatalog = existing.ToDictionary(c => c.Id, c => c.HtmlContent);
        foreach (var spec in specs)
        {
            var html = PosPrintTemplateDefaults.BuildHtml(documentType, spec.PaperSize);
            var row = existing.FirstOrDefault(t => t.PaperSize == spec.PaperSize);
            if (row != null)
            {
                used.Add(row.Id);
                var dirty = false;
                if (!string.Equals(row.Name, spec.Name, StringComparison.Ordinal))
                {
                    row.Name = spec.Name;
                    dirty = true;
                }
                if (!string.Equals(row.HtmlContent, html, StringComparison.Ordinal))
                {
                    row.HtmlContent = html;
                    dirty = true;
                }
                if (row.IsRecommended != spec.IsRecommended)
                {
                    row.IsRecommended = spec.IsRecommended;
                    dirty = true;
                }
                if (row.SortOrder != spec.SortOrder)
                {
                    row.SortOrder = spec.SortOrder;
                    dirty = true;
                }
                if (!row.IsActive)
                {
                    row.IsActive = true;
                    dirty = true;
                }
                if (dirty)
                {
                    row.UpdatedAt = now;
                    row.UpdatedBy = "system";
                    updated++;
                }
                continue;
            }
            dbContext.PosPrintTemplateCatalogs.Add(new PosPrintTemplateCatalog
            {
                Id = Guid.NewGuid(),
                Name = spec.Name,
                DocumentType = documentType,
                PaperSize = spec.PaperSize,
                HtmlContent = html,
                IsRecommended = spec.IsRecommended,
                IsActive = true,
                SortOrder = spec.SortOrder,
                CreatedAt = now,
                CreatedBy = "system",
            });
            created++;
        }
        foreach (var leftover in existing.Where(t => !used.Contains(t.Id) && t.IsActive))
        {
            leftover.IsActive = false;
            leftover.UpdatedAt = now;
            leftover.UpdatedBy = "system";
            updated++;
        }
        if (created > 0 || updated > 0)
            await dbContext.SaveChangesAsync();

        // Đồng bộ bản cửa hàng gắn mẫu chung (A6/A7 cùng mẫu) — chỉ bản còn nguyên như mẫu chung cũ;
        // bản cửa hàng đã tự sửa (lời văn, lề, logo…) giữ nguyên.
        // Cập nhật cho MỌI cửa hàng (IgnoreQueryFilters): lượt này chỉ chạy một lần ngay sau khi mẫu chung đổi —
        // trước đây bộ lọc cửa hàng chỉ trả bản của người gọi đầu tiên, các cửa hàng khác giữ HTML cũ mãi.
        if (updated > 0)
        {
            var storeTouched = 0;
            foreach (var cat in existing.Where(c => used.Contains(c.Id)))
            {
                if (!oldHtmlByCatalog.TryGetValue(cat.Id, out var oldHtml)
                    || string.Equals(oldHtml, cat.HtmlContent, StringComparison.Ordinal))
                    continue;
                // Chỉ nạp bản còn y nguyên mẫu chung cũ (lọc trong SQL) — bản cửa hàng đã tự sửa giữ nguyên.
                var rows = await dbContext.PosPrintTemplates.IgnoreQueryFilters().AsTracking()
                    .Where(t => t.DocumentType == documentType
                        && t.Deleted == null
                        && t.SourceCatalogId == cat.Id
                        && t.HtmlContent == oldHtml)
                    .ToListAsync();
                foreach (var st in rows)
                {
                    st.HtmlContent = cat.HtmlContent;
                    st.UpdatedAt = now;
                    st.UpdatedBy = "system";
                    storeTouched++;
                }
            }
            if (storeTouched > 0)
                await dbContext.SaveChangesAsync();
        }

        if (IsCommercialDoc(documentType))
            await RepairThermalCommercialTemplatesAsync(documentType, now);
    }

    static bool IsCommercialDoc(PosPrintDocumentType t) => t is PosPrintDocumentType.Quote
        or PosPrintDocumentType.Contract or PosPrintDocumentType.Handover
        or PosPrintDocumentType.Acceptance or PosPrintDocumentType.PaymentRequest;

    /// <summary>Tên mẫu chung khổ nhiệt cũ — bản cửa hàng clone nhầm cho báo giá / hợp đồng mang tên này.</summary>
    static readonly string[] ThermalCatalogNames = ["K80 ★", "K80", "K58", "K58 ★"];

    /// <summary>
    /// Báo giá / hợp đồng / biên bản là chứng từ A4: bản cửa hàng clone nhầm mẫu chung K80/K58 (mẫu chung cũ chưa
    /// tắt được) → khổ A4, gắn mẫu chung A4. Nội dung còn là mẫu nhiệt (JSON V2, không dùng được cho A4) thì thay
    /// bằng mẫu chuẩn A4; nội dung HTML (app đã tự đổi sang A4, có thể đã sửa) giữ nguyên — chỉ đổi tên «K80 ★».
    /// </summary>
    async Task<int> RepairThermalCommercialTemplatesAsync(PosPrintDocumentType documentType, DateTime now)
    {
        var rows = await dbContext.PosPrintTemplates.AsTracking()
            .Where(t => t.DocumentType == documentType && t.Deleted == null
                && (t.PaperSize == PosPrintPaperSize.K58 || t.PaperSize == PosPrintPaperSize.K80
                    || ThermalCatalogNames.Contains(t.Name)))
            .ToListAsync();
        if (rows.Count == 0) return 0;

        var catalogs = await dbContext.PosPrintTemplateCatalogs.AsNoTracking()
            .Where(c => c.DocumentType == documentType && c.Deleted == null && c.IsActive)
            .ToListAsync();

        var touched = 0;
        foreach (var t in rows)
        {
            var thermalPaper = t.PaperSize is PosPrintPaperSize.K58 or PosPrintPaperSize.K80;
            var paper = thermalPaper ? PosPrintPaperSize.A4 : t.PaperSize;
            var cat = catalogs.FirstOrDefault(c => c.IsActive && c.PaperSize == paper)
                      ?? catalogs.FirstOrDefault(c => c.IsActive && c.PaperSize == PosPrintPaperSize.A4);
            if (cat == null) continue;
            var raw = (t.HtmlContent ?? "").TrimStart();
            var unusable = raw.Length == 0 || raw.StartsWith("<!--POS_TEMPLATE_V2", StringComparison.Ordinal)
                           || !raw.StartsWith('<');
            if (string.IsNullOrEmpty(t.DocxFilePath) && unusable)
                t.HtmlContent = cat.HtmlContent;
            t.PaperSize = paper;
            if (ThermalCatalogNames.Contains(t.Name)) t.Name = cat.Name;
            t.SourceCatalogId = cat.Id;
            t.UpdatedAt = now;
            t.UpdatedBy = "system";
            touched++;
        }
        if (touched > 0) await dbContext.SaveChangesAsync();
        return touched;
    }

    async Task<bool> EnsureStoreHasAtLeastOneAsync(Guid storeId, PosPrintDocumentType documentType)
    {
        if (IsDesignerLabel(documentType)) return false;
        var hasAny = await dbContext.PosPrintTemplates.AsNoTracking()
            .AnyAsync(t => t.StoreId == storeId && t.DocumentType == documentType && t.Deleted == null && t.IsActive);
        if (hasAny) return false;

        await EnsureCatalogSeededAsync(documentType);
        var catalog = await dbContext.PosPrintTemplateCatalogs.AsNoTracking()
            .Where(t => t.DocumentType == documentType && t.Deleted == null && t.IsActive)
            .OrderByDescending(t => t.IsRecommended)
            .ThenBy(t => t.SortOrder)
            .FirstOrDefaultAsync();
        if (catalog == null) return false;

        var now = DateTime.UtcNow;
        dbContext.PosPrintTemplates.Add(new PosPrintTemplate
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Name = catalog.Name,
            DocumentType = catalog.DocumentType,
            PaperSize = catalog.PaperSize,
            HtmlContent = catalog.HtmlContent,
            IsDefault = true,
            IsActive = true,
            SortOrder = 0,
            SourceCatalogId = catalog.Id,
            CreatedAt = now,
            CreatedBy = "system",
        });
        await dbContext.SaveChangesAsync();
        return true;
    }

    /// <summary>Máy K58 không dùng mẫu K80 (vỡ chữ). Clone catalog K58, không đổi mặc định K80.</summary>
    async Task EnsureStoreHasK58Async(Guid storeId, PosPrintDocumentType documentType)
    {
        if (documentType is not (PosPrintDocumentType.SaleInvoice
            or PosPrintDocumentType.SaleReturn
            or PosPrintDocumentType.KitchenSlip
            or PosPrintDocumentType.KitchenVoid))
            return;

        var hasK58 = await dbContext.PosPrintTemplates.AsNoTracking().AnyAsync(t =>
            t.StoreId == storeId &&
            t.DocumentType == documentType &&
            t.Deleted == null &&
            t.IsActive &&
            t.PaperSize == PosPrintPaperSize.K58);
        if (hasK58) return;

        await EnsureCatalogSeededAsync(documentType);
        var catalog = await dbContext.PosPrintTemplateCatalogs.AsNoTracking()
            .FirstOrDefaultAsync(t =>
                t.DocumentType == documentType &&
                t.Deleted == null &&
                t.IsActive &&
                t.PaperSize == PosPrintPaperSize.K58);
        if (catalog == null) return;

        var name = documentType switch
        {
            PosPrintDocumentType.SaleInvoice => "HĐ K58",
            PosPrintDocumentType.SaleReturn => "Trả K58",
            PosPrintDocumentType.KitchenSlip => "Bếp K58",
            PosPrintDocumentType.KitchenVoid => "Hủy bếp K58",
            _ => catalog.Name,
        };

        dbContext.PosPrintTemplates.Add(new PosPrintTemplate
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Name = name,
            DocumentType = catalog.DocumentType,
            PaperSize = PosPrintPaperSize.K58,
            HtmlContent = catalog.HtmlContent,
            IsDefault = false,
            IsActive = true,
            SortOrder = catalog.SortOrder,
            SourceCatalogId = catalog.Id,
            CreatedAt = DateTime.UtcNow,
            CreatedBy = "system",
        });
        await dbContext.SaveChangesAsync();
    }

    [HttpPost("import-file")]
    [RequireModulePermission("PosPrintTemplates", ModulePermissionAction.Create)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    [RequestSizeLimit(20_000_000)]
    public async Task<ActionResult<AppResponse<object>>> ImportFile(
        IFormFile? file,
        [FromForm] PosPrintDocumentType documentType = PosPrintDocumentType.Quote,
        [FromForm] string? name = null)
    {
        if (file == null || file.Length == 0)
            return BadRequest(AppResponse<object>.Fail("Chọn file Word (.docx) hoặc PDF."));
        await using var ms = new MemoryStream();
        await file.CopyToAsync(ms);
        var logger = HttpContext.RequestServices.GetRequiredService<ILogger<PosPrintTemplatesController>>();
        if (!PosCommercialTemplateImport.TryImport(file.FileName, ms.ToArray(), logger, out var html, out var error))
            return BadRequest(AppResponse<object>.Fail(error));

        var storeId = RequiredStoreId;
        var now = DateTime.UtcNow;
        var entity = new PosPrintTemplate
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Name = FitName(string.IsNullOrWhiteSpace(name)
                ? Path.GetFileNameWithoutExtension(file.FileName)
                : name),
            DocumentType = documentType,
            PaperSize = PosPrintPaperSize.A4,
            HtmlContent = html,
            IsDefault = false,
            IsActive = true,
            SortOrder = 0,
            CreatedAt = now,
            CreatedBy = CurrentUserEmail,
        };
        dbContext.PosPrintTemplates.Add(entity);
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(ToDto(entity)));
    }

    /// <summary>Mẫu lớn nhất nhận lưu (ảnh logo/con dấu base64 vẫn đủ chỗ); HTML khổng lồ làm chậm mọi lần in / render.</summary>
    const int MaxTemplateHtmlChars = 3_000_000;

    /// <summary>Cột Name varchar(120) — tên file / tên nhập dài hơn trước đây làm 500.</summary>
    internal static string FitName(string? name)
    {
        var n = (name ?? "").Trim();
        return n.Length <= 120 ? n : n[..120].TrimEnd();
    }

    async Task ClearDefaultAsync(Guid storeId, PosPrintDocumentType docType, Guid? exceptId)
    {
        var q = dbContext.PosPrintTemplates.AsTracking().Where(t =>
            t.StoreId == storeId && t.DocumentType == docType && t.IsDefault && t.Deleted == null);
        if (exceptId.HasValue)
            q = q.Where(t => t.Id != exceptId.Value);
        var list = await q.ToListAsync();
        foreach (var t in list) t.IsDefault = false;
    }
}
