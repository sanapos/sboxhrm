using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;
using ZKTecoADMS.Application.Services;

namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Một lượt duyệt / chi / hoàn duyệt / hủy / xóa phiếu ứng lương: ghi trọn mọi bước hoặc không ghi gì, và mỗi phiếu ứng mỗi lúc
/// chỉ một lượt. Trước đây mỗi bước lưu riêng: hỏng giữa chừng thì sổ quỹ đã có phiếu chi mà phiếu ứng vẫn «chờ chi», bấm lại là
/// báo hỏng mãi hoặc ghi thêm lần nữa; hai người cùng bấm thì cả hai cùng ghi.
/// <para>Đọc phiếu ứng SAU khi vào, ghi xong thì <see cref="CommitAsync"/>, rồi mới gửi thông báo (thông báo hỏng trong giao dịch
/// kéo mất cả lần chi). Ra mà chưa Commit = hoàn tác.</para>
/// </summary>
public sealed class AdvanceRequestGate : IAsyncDisposable
{
    readonly DbContext _db;
    readonly IDbContextTransaction _tx;
    readonly Guid _storeId;
    readonly Guid _advanceId;
    bool _committed;

    AdvanceRequestGate(DbContext db, IDbContextTransaction tx, Guid storeId, Guid advanceId) =>
        (_db, _tx, _storeId, _advanceId) = (db, tx, storeId, advanceId);

    /// <summary>
    /// Khóa chính dòng phiếu ứng, nên chờ được cả nơi không đi qua đây (màn Thu chi đánh dấu «đã chi», dời kỳ trừ lương).
    /// </summary>
    public static async Task<AdvanceRequestGate> EnterAsync(
        DbContext db, Guid storeId, Guid advanceId, CancellationToken cancellationToken = default)
    {
        var gate = new AdvanceRequestGate(db, await db.Database.BeginTransactionAsync(cancellationToken), storeId, advanceId);
        try
        {
            await db.Database.ExecuteSqlInterpolatedAsync(
                $"SELECT 1 FROM \"AdvanceRequests\" WHERE \"Id\" = {advanceId} AND \"StoreId\" = {storeId} FOR UPDATE", cancellationToken);
            return gate;
        }
        catch
        {
            await gate.DisposeAsync();
            throw;
        }
    }

    /// <summary>
    /// Các phiếu thu chi chưa xóa của phiếu ứng: phiếu gắn nguồn đứng đầu, phiếu kế toán đã hủy đứng cuối. Khóa luôn để màn
    /// Thu chi không xóa / đổi giữa chừng. Dữ liệu cũ có phiếu ghi trùng không gắn nguồn, chỉ còn mã phiếu ứng trong ghi chú.
    /// </summary>
    public async Task<List<CashTransaction>> VouchersAsync(CancellationToken cancellationToken = default)
    {
        var rows = await _db.Set<CashTransaction>().FromSqlInterpolated($"""
                SELECT * FROM "CashTransactions"
                WHERE "StoreId" = {_storeId} AND "IsActive" AND "Deleted" IS NULL
                  AND (("SourceType" = {CashSources.Advance} AND "SourceId" = {_advanceId})
                       OR strpos("InternalNote", {_advanceId.ToString()}) > 0)
                FOR UPDATE
                """)
            .IgnoreQueryFilters().AsTracking().ToListAsync(cancellationToken);
        return [.. rows.OrderBy(v => v.Status == CashTransactionStatus.Cancelled)
            .ThenByDescending(v => v.SourceId == _advanceId).ThenByDescending(v => v.CreatedAt)];
    }

    /// <summary>Không nhận CancellationToken: đã tới đây thì phải biết chắc ghi được hay không, dù người dùng vừa đóng app.</summary>
    public async Task CommitAsync()
    {
        await _tx.CommitAsync();
        _committed = true;
    }

    public async ValueTask DisposeAsync()
    {
        if (!_committed)
        {
            // Đứt kết nối thì CSDL đã tự hoàn tác, lệnh hoàn tác sẽ lỗi: bỏ qua để lỗi gốc còn tới được nhật ký.
            try { await _tx.RollbackAsync(); }
            catch { }
        }
        await _tx.DisposeAsync();
        // Chi / duyệt hàng loạt dùng chung một DbContext: để lại dòng dở thì phiếu sau lưu kèm phần dở của phiếu trước.
        _db.ChangeTracker.Clear();
    }
}
