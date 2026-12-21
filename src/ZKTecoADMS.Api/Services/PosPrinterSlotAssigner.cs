using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Gán món theo «mã máy in» (PosProduct.PrinterSlotCodes ← cột Máy in của tệp Excel). Món nhiều mã («KitchenA,BartenderD»):
/// máy phiếu bếp = mã bếp / pha chế ĐẦU TIÊN đã có máy in; máy tem = mã tem đầu tiên đã có máy in.
/// </summary>
public static class PosPrinterSlotAssigner
{
    public record SlotPrinter(Guid Id, Guid? BranchId);

    /// <summary>
    /// Mã → máy in đang bật mang mã đó (mã đặt tường minh trước mã suy từ tên; máy dùng chung trước máy chi nhánh —
    /// món chỉ có một máy gán, đơn chi nhánh khác tự đổi sang máy cùng mã của chi nhánh đó).
    /// </summary>
    public static async Task<Dictionary<string, Guid>> SlotPrintersAsync(ZKTecoDbContext db, Guid storeId, CancellationToken ct = default)
    {
        var printers = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive)
            .Select(p => new { p.Id, p.Name, p.SlotCode, p.BranchId, p.SortOrder, p.CreatedAt })
            .ToListAsync(ct);
        return printers
            .Select(p => new { p.Id, Code = PosPrinterSlots.CodeOf(p.SlotCode, p.Name), Explicit = p.SlotCode != null, p.BranchId, p.SortOrder, p.CreatedAt })
            .Where(p => p.Code != null)
            .GroupBy(p => p.Code!, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(
                g => g.Key,
                g => g.OrderByDescending(p => p.Explicit).ThenBy(p => p.BranchId == null ? 0 : 1)
                    .ThenBy(p => p.SortOrder).ThenBy(p => p.CreatedAt).First().Id,
                StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>Máy phiếu bếp / máy tem của món theo danh sách mã (null = không mã nào có máy in).</summary>
    public static (Guid? Kitchen, Guid? Label, string? KitchenCode, string? LabelCode) Resolve(
        IEnumerable<string> codes, IReadOnlyDictionary<string, Guid> slotPrinters)
    {
        Guid? kitchen = null, label = null;
        string? kCode = null, lCode = null;
        foreach (var c in codes)
        {
            if (!slotPrinters.TryGetValue(c, out var pid)) continue;
            if (PosPrinterSlots.IsLabel(c)) { if (label == null) { label = pid; lCode = c; } }
            else if (kitchen == null) { kitchen = pid; kCode = c; }
        }
        return (kitchen, label, kCode, lCode);
    }

    /// <summary>
    /// Gán lại các món có mã thuộc <paramref name="changedCodes"/> (vừa đặt / đổi mã cho máy in). Món không có máy cho mã
    /// của mình giữ nguyên gán cũ. Trả số món đã đổi.
    /// </summary>
    public static async Task<int> ApplyAsync(ZKTecoDbContext db, Guid storeId,
        IReadOnlyCollection<string> changedCodes, CancellationToken ct = default)
    {
        var changed = changedCodes.Where(c => !string.IsNullOrEmpty(c)).ToHashSet(StringComparer.OrdinalIgnoreCase);
        if (changed.Count == 0) return 0;
        var products = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.PrinterSlotCodes != null)
            .Select(p => new { p.Id, p.PrinterSlotCodes, p.DefaultPrinterId, p.DefaultLabelPrinterId })
            .ToListAsync(ct);
        if (products.Count == 0) return 0;
        var slots = await SlotPrintersAsync(db, storeId, ct);

        var kitchenMoves = new Dictionary<Guid, List<Guid>>();
        var labelMoves = new Dictionary<Guid, List<Guid>>();
        foreach (var p in products)
        {
            var codes = PosPrinterSlots.ParseStored(p.PrinterSlotCodes);
            if (!codes.Any(changed.Contains)) continue;
            var (k, l, kc, lc) = Resolve(codes, slots);
            if (k is Guid kid && kc != null && changed.Contains(kc) && p.DefaultPrinterId != kid)
                (kitchenMoves.TryGetValue(kid, out var a) ? a : kitchenMoves[kid] = []).Add(p.Id);
            if (l is Guid lid && lc != null && changed.Contains(lc) && p.DefaultLabelPrinterId != lid)
                (labelMoves.TryGetValue(lid, out var b) ? b : labelMoves[lid] = []).Add(p.Id);
        }

        var n = 0;
        var now = DateTime.UtcNow;
        foreach (var (pid, ids) in kitchenMoves)
            foreach (var chunk in ids.Chunk(1000))
                n += await db.PosProducts.Where(p => chunk.Contains(p.Id))
                    .ExecuteUpdateAsync(s => s.SetProperty(p => p.DefaultPrinterId, pid).SetProperty(p => p.UpdatedAt, now), ct);
        foreach (var (pid, ids) in labelMoves)
            foreach (var chunk in ids.Chunk(1000))
                n += await db.PosProducts.Where(p => chunk.Contains(p.Id))
                    .ExecuteUpdateAsync(s => s.SetProperty(p => p.DefaultLabelPrinterId, pid).SetProperty(p => p.UpdatedAt, now), ct);
        return n;
    }
}
