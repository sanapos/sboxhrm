using System.Text.RegularExpressions;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Services;

/// <summary>Phần dùng chung của báo «Hàng cần nhập thêm»: tồn theo kho chi nhánh, cách ghi và cách nhận ra món đã báo.</summary>
internal static class PosLowStock
{
    /// <summary>Tồn cấp sản phẩm ở kho một chi nhánh (null = trụ sở). Hàng chỉ có dòng tồn theo phân loại thì cộng các phân loại.</summary>
    public static async Task<Dictionary<Guid, decimal>> BranchQtyAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId, IReadOnlyCollection<Guid>? productIds, CancellationToken ct = default)
    {
        var branches = await BranchStockService.GetStoreBranchesAsync(db, storeId, ct);
        var hq = BranchStockService.ResolveHeadquarter(branches);
        var target = branches.Any(b => b.Id == branchId) ? branchId : hq;
        if (target is not Guid id) return [];
        var plain = new Dictionary<Guid, decimal>();
        var variants = new Dictionary<Guid, decimal>();
        foreach (var ((productId, variantId), qty) in await BranchStockService.GetBranchQtyAsync(db, storeId, id, hq, productIds, ct))
        {
            var into = variantId == null ? plain : variants;
            into[productId] = into.GetValueOrDefault(productId) + qty;
        }
        foreach (var (productId, qty) in variants) plain.TryAdd(productId, qty);
        return plain;
    }

    /// <summary>«Chi nhánh 2: Đường hết · …»; cửa hàng một chi nhánh giữ nguyên.</summary>
    public static string WithLabel(string? label, string text) => label == null ? text : $"{label}: {text}";

    /// <summary>
    /// Thông báo này đã nhắc đúng món đó ở đúng kho đó chưa. Khớp trọn tên: trước đây chỉ xét «có chứa tên» nên «Bia» bị coi là
    /// đã báo khi trong ngày đã báo «Bia Tiger lon».
    /// </summary>
    public static bool Mentions(string? message, string? label, string productName)
    {
        if (string.IsNullOrEmpty(message)) return false;
        if (label != null && !message.StartsWith(label + ":", StringComparison.OrdinalIgnoreCase)) return false;
        return Regex.IsMatch(message, $@"(^|: | · ){Regex.Escape(productName.Trim())} (hết|còn )", RegexOptions.IgnoreCase);
    }
}
