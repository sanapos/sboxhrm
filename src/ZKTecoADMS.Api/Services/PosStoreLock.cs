using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Khóa theo cửa hàng cho việc «đọc rồi ghi» không được chạy chồng nhau.
/// <para>Cấp mã «lớn nhất + 1» (KH…, NCC…, BG…): hai máy tạo cùng lúc đọc ra cùng một số, máy sau đụng chỉ mục duy nhất →
/// «lỗi hệ thống» 500 và phải nhập lại. Giữ khóa từ lúc cấp mã tới khi ghi xong thì máy sau đọc được mã máy trước vừa ghi.</para>
/// <para>Số lượt thông báo chuyển khoản: hai khoản tiền về cùng lúc đọc cùng một số dư → mất lượt vừa cộng / vừa trừ.</para>
/// </summary>
public static class PosStoreLock
{
    public const string Customer = "customer-code";
    public const string Supplier = "supplier-code";
    /// <summary>Số báo giá và số chứng từ báo giá (phiếu báo giá mang chính số báo giá) dùng chung một khóa.</summary>
    public const string Quote = "quote-no";
    /// <summary>Mã dự án (DA-0001) của một cửa hàng. Luôn lấy TRƯỚC <see cref="TaskCode"/>.</summary>
    public const string Project = "task-project-code";
    /// <summary>Mã công việc — duy nhất TOÀN HỆ THỐNG nên khóa với storeId = Guid.Empty; giữ càng ngắn càng tốt.</summary>
    public const string TaskCode = "task-code";
    /// <summary>Số lượt thông báo của một cửa hàng.</summary>
    public const string NotifyCredit = "notify-credit";
    /// <summary>Kho lượt chung của SBOX (storeId = Guid.Empty). Luôn lấy TRƯỚC <see cref="NotifyCredit"/>.</summary>
    public const string NotifyPool = "notify-credit-pool";

    /// <summary>
    /// Mở giao dịch và giữ khóa; gọi TRƯỚC khi đọc số đang có (kiểm trùng / cấp mã / số dư), lưu xong thì Commit (quên Commit = hoàn tác).
    /// Nơi gọi đã có giao dịch → chỉ lấy khóa, trả null (khóa nhả khi giao dịch đó xong). CSDL không phải Postgres → null.
    /// </summary>
    public static async Task<IDbContextTransaction?> BeginAsync(
        ZKTecoDbContext db, Guid storeId, string kind, CancellationToken ct = default)
    {
        if (!PosFloorOpGuard.IsPostgres(db)) return null;
        var tx = db.Database.CurrentTransaction == null
            ? await db.Database.BeginTransactionAsync(ct)
            : null;
        try
        {
            var key = $"{kind}:{storeId}";
            await db.Database.ExecuteSqlInterpolatedAsync(
                $"SELECT pg_advisory_xact_lock(hashtextextended({key}, 0))", ct);
            return tx;
        }
        catch
        {
            if (tx != null) await tx.DisposeAsync();
            throw;
        }
    }
}
