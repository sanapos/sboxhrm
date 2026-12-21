using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Máy in theo chi nhánh + «mã máy in» kiểu KiotViet (Bếp A–D, Pha chế A–D, Tem A–D).
/// Máy chưa đặt chi nhánh (BranchId null) dùng chung như trước — cửa hàng một chi nhánh không đổi gì.
/// </summary>
public partial class PosPrintersController
{
    /// <summary>12 mã máy in — app hiện ô chọn «Mã máy in»; tệp Excel ghi mã / nhãn này ở cột Máy in.</summary>
    [HttpGet("slot-codes")]
    [RequireModulePermission("PosPrinters", ModulePermissionAction.View)]
    public ActionResult<AppResponse<object>> SlotCodes() =>
        Ok(AppResponse<object>.Success(PosPrinterSlots.All
            .Select(s => new { code = s.Code, label = s.Label, lane = s.Lane }).ToList()));

    /// <summary>
    /// Mặc định: máy dùng chung + máy của chi nhánh đang thao tác (máy bán chi nhánh B không gửi phiếu ra máy chi nhánh A).
    /// allBranches: màn thiết lập máy in — mọi máy người dùng được xem.
    /// </summary>
    List<PosStorePrinter> FilterByBranch(List<PosStorePrinter> printers, bool allBranches)
    {
        if (HttpContext.BranchContext() is not { StoreUsesBranches: true } ctx || printers.All(p => p.BranchId == null))
            return printers;
        if (allBranches || ctx.CurrentBranchId == null)
            return printers.Where(p => p.BranchId == null || ctx.CanAccess(p.BranchId)).ToList();
        return printers.Where(p => p.BranchId == null || p.BranchId == ctx.CurrentBranchId).ToList();
    }

    async Task<List<PrinterDto>> WithBranchInfoAsync(Guid storeId, List<PrinterDto> items, List<PosStorePrinter> allPrinters)
    {
        if (allPrinters.All(p => p.BranchId == null)) return items;
        var branchNames = await db.Branches.AsNoTracking()
            .Where(b => b.StoreId == storeId)
            .Select(b => new { b.Id, b.Name })
            .ToDictionaryAsync(b => b.Id, b => b.Name);
        var coded = allPrinters
            .Where(p => p.IsActive)
            .Select(p => new { p.Id, p.BranchId, Code = PosPrinterSlots.CodeOf(p.SlotCode, p.Name) })
            .Where(p => p.Code != null)
            .ToList();
        return items.Select(i => i with
        {
            BranchName = i.BranchId is Guid b ? branchNames.GetValueOrDefault(b) : null,
            AliasPrinterIds = i.SlotCode == null
                ? null
                : coded.Where(p => p.Id != i.Id && p.BranchId != null && p.BranchId != i.BranchId
                        && string.Equals(p.Code, i.SlotCode, StringComparison.OrdinalIgnoreCase))
                    .Select(p => p.Id).ToList(),
        }).ToList();
    }

    /// <summary>Nhân viên giới hạn chi nhánh không sửa / xóa được máy in của chi nhánh khác.</summary>
    async Task<ActionResult?> DenyBranchEditAsync(PosStorePrinter printer)
    {
        await Task.CompletedTask;
        if (printer.BranchId is Guid b && HttpContext.BranchContext() is { StoreUsesBranches: true } ctx && !ctx.CanAccess(b))
            return StatusCode(403, AppResponse<object>.Fail("Máy in này thuộc chi nhánh khác."));
        return null;
    }

    /// <summary>Đặt chi nhánh + mã máy in theo DTO (null = giữ nguyên). Trả lý do lỗi hoặc null.</summary>
    async Task<string?> ApplyBranchSlotAsync(PosStorePrinter entity, PrinterSaveDto dto, bool isNew)
    {
        var ctx = HttpContext.BranchContext();
        var restricted = ctx is { StoreUsesBranches: true, AllowedBranchIds: not null };
        if (dto.BranchScope == null)
        {
            // App cũ không gửi: nhân viên chỉ thuộc vài chi nhánh tạo máy → máy của chi nhánh đang thao tác.
            if (isNew && restricted && ctx!.CurrentBranchId is Guid cur) entity.BranchId = cur;
        }
        else if (dto.BranchScope.Trim().Length == 0)
        {
            if (restricted && entity.BranchId != null)
                return "Chỉ chủ cửa hàng / người xem được mọi chi nhánh mới đặt máy in dùng chung.";
            entity.BranchId = null;
        }
        else
        {
            if (!Guid.TryParse(dto.BranchScope.Trim(), out var bid))
                return "Chi nhánh không hợp lệ.";
            var exists = await db.Branches.AsNoTracking()
                .AnyAsync(b => b.Id == bid && b.StoreId == entity.StoreId && b.Deleted == null);
            if (!exists) return "Không tìm thấy chi nhánh.";
            if (ctx is { StoreUsesBranches: true } && !ctx.CanAccess(bid))
                return "Bạn không có quyền với chi nhánh này.";
            entity.BranchId = bid;
        }

        if (dto.SlotCode != null)
        {
            var raw = dto.SlotCode.Trim();
            if (raw.Length == 0) entity.SlotCode = null;
            else
            {
                var code = PosPrinterSlots.Find(raw)?.Code ?? PosPrinterSlots.Normalize(raw);
                if (code == null) return $"Mã máy in «{raw}» không hợp lệ — dùng Bếp A–D, Pha chế A–D hoặc Tem A–D.";
                entity.SlotCode = code;
            }
        }
        return null;
    }

    /// <summary>
    /// Sau khi lưu: một mã chỉ thuộc một máy trong cùng phạm vi chi nhánh (gỡ mã khỏi máy khác), rồi gán các món mang
    /// mã cũ / mới theo máy mới.
    /// </summary>
    async Task AfterSlotSaveAsync(PosStorePrinter entity, string? oldCode)
    {
        if (entity.SlotCode != null)
        {
            var dupes = await db.PosStorePrinters.AsTracking()
                .Where(p => p.StoreId == entity.StoreId && p.Id != entity.Id && p.Deleted == null
                    && p.BranchId == entity.BranchId && p.SlotCode == entity.SlotCode)
                .ToListAsync();
            if (dupes.Count > 0)
            {
                foreach (var d in dupes) d.SlotCode = null;
                await db.SaveChangesAsync();
            }
        }
        var newCode = PosPrinterSlots.CodeOf(entity.SlotCode, entity.Name);
        if (string.Equals(oldCode, newCode, StringComparison.OrdinalIgnoreCase) && entity.IsActive) return;
        var changed = new[] { oldCode, newCode }.OfType<string>().ToList();
        try
        {
            var n = await PosPrinterSlotAssigner.ApplyAsync(db, entity.StoreId, changed);
            if (n > 0)
                logger.LogInformation("Printer {PrinterId} slot {Old}→{New}: reassigned {Count} products", entity.Id, oldCode, newCode, n);
        }
        catch (InvalidOperationException ex)
        {
            // InMemory (test) không hỗ trợ ExecuteUpdate — máy thật dùng PostgreSQL.
            logger.LogWarning(ex, "Slot reassignment skipped");
        }
    }
}
