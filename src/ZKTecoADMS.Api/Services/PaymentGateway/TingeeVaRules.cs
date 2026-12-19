using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

/// <summary>
/// Nhận diện tài khoản ảo (VA) Tingee. Trước đây coi «số có chữ cái» là VA — sai cả hai chiều:
/// tài khoản thật có thể có chữ (tài khoản định danh «MS00P…», tài khoản gắn loa) còn VA Tingee
/// có thể toàn số (BIDV «9935…»). Giờ dựa vào bản ghi tài khoản ghi chú <see cref="VaNote"/>
/// (đặt khi Tingee trả số VA khác STK thật), thêm tiền tố «TGE» của VA Tingee.
/// </summary>
public static class TingeeVaRules
{
    public const string VaNote = "Tingee VA";
    public const string LinkedNote = "Tingee";

    /// <summary>Số VA Tingee dạng «TGE…» — nhận ra được không cần tra bản ghi.</summary>
    public static bool LooksLikeVa(string? number) =>
        (number ?? "").Trim().StartsWith("TGE", StringComparison.OrdinalIgnoreCase);

    /// <summary>Bản ghi tài khoản ngân hàng là VA Tingee (theo ghi chú hoặc tiền tố TGE).</summary>
    public static bool IsVaRecord(string? number, string? note) =>
        string.Equals((note ?? "").Trim(), VaNote, StringComparison.OrdinalIgnoreCase) || LooksLikeVa(number);

    /// <summary>Số đang lưu ở cổng Tingee có phải VA của cửa hàng không (tra bản ghi tài khoản).</summary>
    public static async Task<bool> IsStoreVaAsync(ZKTecoDbContext db, Guid storeId, string? number, CancellationToken ct = default)
    {
        var n = (number ?? "").Trim();
        if (n.Length == 0) return false;
        if (LooksLikeVa(n)) return true;
        var upper = n.ToUpperInvariant();
        return await db.BankAccounts.AsNoTracking().AnyAsync(
            x => x.StoreId == storeId && x.Deleted == null
                 && x.AccountNumber.ToUpper() == upper && x.Note == VaNote, ct);
    }

    /// <summary>
    /// Đổi STK nhận tiền của cửa hàng (STK thật) không được ghi đè số VA Tingee đang nhận webhook.
    /// Chỉ giữ khi số hiện tại là VA, số mới không phải VA và hai số khác nhau.
    /// </summary>
    public static bool ShouldKeepVa(string? current, bool currentIsVa, string? incoming, bool incomingIsVa)
    {
        var c = (current ?? "").Trim();
        var i = (incoming ?? "").Trim();
        return c.Length > 0 && currentIsVa && !incomingIsVa
               && !string.Equals(c, i, StringComparison.OrdinalIgnoreCase);
    }
}
