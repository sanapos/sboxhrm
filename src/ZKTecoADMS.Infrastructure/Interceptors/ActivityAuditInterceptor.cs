using System.Collections;
using System.Data.Common;
using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.ChangeTracking;
using Microsoft.EntityFrameworkCore.Diagnostics;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Infrastructure.Interceptors;

/// <summary>Một bản ghi bị thêm / sửa / xóa trong một lần lưu (phục vụ Lịch sử thao tác).</summary>
public sealed record ActivityEntityChange(
    string Type,
    string? Id,
    string Op,
    string? Label,
    List<ActivityFieldChange> Fields);

public sealed record ActivityFieldChange(string Field, string? Old, string? New);

/// <summary>Thu thập thay đổi dữ liệu trong một request (scoped) — bộ lọc API ghi thành AuditLog.</summary>
public sealed class ActivityAuditCollector
{
    public const int MaxEntities = 40;
    public List<ActivityEntityChange> Changes { get; } = [];
    /// <summary>Tắt khi chính việc ghi nhật ký đang lưu (tránh ghi vòng).</summary>
    public bool Suspended { get; set; }
}

/// <summary>
/// Ghi lại bản ghi nào được thêm / sửa (trường nào: cũ → mới) / xóa (kể cả xóa mềm) trước khi lưu.
/// Không đọc lại DB, chỉ dùng ChangeTracker. Bỏ qua bảng kỹ thuật và che giá trị nhạy cảm.
/// </summary>
public sealed class ActivityAuditInterceptor(ActivityAuditCollector collector) : SaveChangesInterceptor, IDbTransactionInterceptor
{
    static readonly HashSet<string> SkipTypes = new(StringComparer.Ordinal)
    {
        nameof(AuditLog), "RefreshToken", "UserToken", "DeviceCommand", "DeviceInfo", "Notification",
        "NotificationRecipient", "UserNotification", "PushSubscription", "FcmToken", "UserDeviceToken",
        "AttendanceSyncLog", "ErrorLog", "PosPrintJob", "LoginSession", "AccessDeviceSession",
        // Chạy nền (GPS, hành trình, thống kê, webhook, lượt xem) — không phải thao tác của người dùng.
        "EmployeeLocationPoint", "EmployeeLiveLocation", "JourneyTracking", "ServerMetricSample", "SyncLog",
        "PosPaymentWebhookEvent", "CommunicationRead", "AnnouncementDelivery", "PosBranchStock", "PosCancelReturnAudit",
        // Telemetry mạng app tự gửi định kỳ + log chống gửi trùng QR — không phải thao tác người dùng.
        "PosNetworkSample", "PosQrRequestLog",
    };

    static readonly HashSet<string> SkipFields = new(StringComparer.OrdinalIgnoreCase)
    {
        "UpdatedAt", "UpdatedBy", "LastModified", "LastModifiedBy", "CreatedAt", "CreatedBy",
        "ConcurrencyStamp", "SecurityStamp", "RowVersion", "Timestamp", "HtmlContent", "DocxMappingJson",
        // Cột khóa phiên bản / concurrency (bộ đếm nội bộ) — bump mỗi lần lưu, không phải nội dung người dùng sửa.
        "LockVersion", "VersionLock", "Version", "xmin", "ConcurrencyToken", "Revision",
        // Hệ thống tự giữ chỗ tồn khi bỏ hàng vào giỏ — không phải người dùng sửa hàng hóa.
        "ReservedQty",
        "ExtraJson", "Template", "PhotoBase64", "ImageBase64", "StampPngBase64", "LogoPngBase64",
        // Tự động / nền (khóa đơn đang sửa, tín hiệu online, đã xem / đã đọc) — không phải thao tác của người dùng.
        "LockExpiresAt", "LockedAt", "LockedByDeviceId", "LockedByDeviceName", "LockedByDisplayName", "LockedByUserId",
        "LastSeen", "LastSeenAt", "LastOnline", "LastActive", "LastActiveAt", "LastLogin", "LastLoginAt",
        "LastHeartbeat", "LastHeartbeatAt", "LastSyncAt", "LastSyncedAt", "IsRead", "ReadAt", "SeenAt",
        "DeviceStatus", "DisplayStateJson", "StateJson",
    };

    static readonly string[] SensitiveMarks = ["password", "secret", "token", "apikey", "api_key", "hash"];

    static readonly string[] LabelProps =
    [
        "OrderNo", "QuoteNo", "DocNo", "ReceiptNo", "ReturnNo", "PaymentNo", "TransactionNo", "Code",
        "EmployeeCode", "FullName", "Name", "Title", "PackageName", "ProductName", "Key", "Email", "Phone",
    ];

    /// <summary>
    /// Thay đổi của lần lưu đang chạy. Trạng thái bản ghi chỉ đọc được trước khi lưu, nhưng chỉ đưa vào nhật ký
    /// sau khi lưu thành công: lần lưu lỗi (vd trùng khóa) từng hiện «Thêm …» dù không có gì được thêm.
    /// </summary>
    readonly List<ActivityEntityChange> _pending = [];

    public override InterceptionResult<int> SavingChanges(DbContextEventData eventData, InterceptionResult<int> result)
    {
        Capture(eventData.Context);
        return base.SavingChanges(eventData, result);
    }

    public override ValueTask<InterceptionResult<int>> SavingChangesAsync(
        DbContextEventData eventData, InterceptionResult<int> result, CancellationToken cancellationToken = default)
    {
        Capture(eventData.Context);
        return base.SavingChangesAsync(eventData, result, cancellationToken);
    }

    public override int SavedChanges(SaveChangesCompletedEventData eventData, int result)
    {
        CommitPending();
        return base.SavedChanges(eventData, result);
    }

    public override ValueTask<int> SavedChangesAsync(
        SaveChangesCompletedEventData eventData, int result, CancellationToken cancellationToken = default)
    {
        CommitPending();
        return base.SavedChangesAsync(eventData, result, cancellationToken);
    }

    public override void SaveChangesFailed(DbContextErrorEventData eventData)
    {
        _pending.Clear();
        base.SaveChangesFailed(eventData);
    }

    public override Task SaveChangesFailedAsync(DbContextErrorEventData eventData, CancellationToken cancellationToken = default)
    {
        _pending.Clear();
        return base.SaveChangesFailedAsync(eventData, cancellationToken);
    }

    // ── Lưu xong mà cả giao dịch bị hoàn tác thì việc đó chưa từng xảy ra: trước đây vẫn hiện «Thêm phiếu chi…» trong lịch sử.

    /// <summary>Số thay đổi đã gom trước khi mở giao dịch đang chạy (null = không có giao dịch nào).</summary>
    int? _beforeTransaction;

    DbTransaction IDbTransactionInterceptor.TransactionStarted(
        DbConnection connection, TransactionEndEventData eventData, DbTransaction result)
    {
        _beforeTransaction = collector.Changes.Count;
        return result;
    }

    ValueTask<DbTransaction> IDbTransactionInterceptor.TransactionStartedAsync(
        DbConnection connection, TransactionEndEventData eventData, DbTransaction result, CancellationToken cancellationToken)
    {
        _beforeTransaction = collector.Changes.Count;
        return new(result);
    }

    void IDbTransactionInterceptor.TransactionCommitted(DbTransaction transaction, TransactionEndEventData eventData) =>
        _beforeTransaction = null;

    Task IDbTransactionInterceptor.TransactionCommittedAsync(
        DbTransaction transaction, TransactionEndEventData eventData, CancellationToken cancellationToken)
    {
        _beforeTransaction = null;
        return Task.CompletedTask;
    }

    void IDbTransactionInterceptor.TransactionRolledBack(DbTransaction transaction, TransactionEndEventData eventData) =>
        DropRolledBack();

    Task IDbTransactionInterceptor.TransactionRolledBackAsync(
        DbTransaction transaction, TransactionEndEventData eventData, CancellationToken cancellationToken)
    {
        DropRolledBack();
        return Task.CompletedTask;
    }

    // Đứt kết nối giữa giao dịch: lệnh hoàn tác báo lỗi nhưng CSDL đã tự hoàn tác.
    void IDbTransactionInterceptor.TransactionFailed(DbTransaction transaction, TransactionErrorEventData eventData)
    {
        if (eventData.Action == "Rollback") DropRolledBack();
    }

    Task IDbTransactionInterceptor.TransactionFailedAsync(
        DbTransaction transaction, TransactionErrorEventData eventData, CancellationToken cancellationToken)
    {
        if (eventData.Action == "Rollback") DropRolledBack();
        return Task.CompletedTask;
    }

    void DropRolledBack()
    {
        if (_beforeTransaction is int kept && collector.Changes.Count > kept)
            collector.Changes.RemoveRange(kept, collector.Changes.Count - kept);
        _beforeTransaction = null;
    }

    void CommitPending()
    {
        foreach (var change in _pending)
        {
            if (collector.Changes.Count >= ActivityAuditCollector.MaxEntities) break;
            collector.Changes.Add(change);
        }
        _pending.Clear();
    }

    static readonly string[] OrderFkNames = ["SaleOrderId", "OrderId", "PosSaleOrderId"];

    static string? PkOf(EntityEntry e) => e.Metadata.FindPrimaryKey()?.Properties
        .Select(p => e.Property(p.Name).CurrentValue?.ToString()).FirstOrDefault();

    void Capture(DbContext? context)
    {
        _pending.Clear();
        if (context == null || collector.Suspended) return;
        try
        {
            // Đơn nháp / tạm (giữ đơn) trong batch — chỉ ghi khi đơn đã hoàn tất, bỏ qua các lần lưu nháp
            // (và cả dòng con của đơn nháp) để Lịch sử thao tác không đầy các lần giữ đơn.
            var draftOrderIds = new HashSet<string>(StringComparer.Ordinal);
            foreach (var e in context.ChangeTracker.Entries())
            {
                if (e.Entity.GetType().Name != "PosSaleOrder") continue;
                if (e.Metadata.FindProperty("Status") == null) continue;
                var sp = e.Property("Status");
                var status = (sp.CurrentValue ?? sp.OriginalValue)?.ToString();
                if (status == "Draft" && PkOf(e) is { } oid) draftOrderIds.Add(oid);
            }

            foreach (var e in context.ChangeTracker.Entries())
            {
                if (collector.Changes.Count + _pending.Count >= ActivityAuditCollector.MaxEntities) break;
                if (e.State is not (EntityState.Added or EntityState.Modified or EntityState.Deleted)) continue;
                var type = e.Entity.GetType().Name;
                if (SkipTypes.Contains(type) || e.Metadata.IsOwned() || type.Contains("CustomerDisplay")) continue;
                if (IsDraftOrderOrChild(e, type, draftOrderIds)) continue;
                var change = Describe(e, type);
                if (change != null) _pending.Add(change);
            }
        }
        catch
        {
            // Nhật ký không bao giờ được làm hỏng thao tác chính.
        }
    }

    /// <summary>Đơn nháp hoặc dòng con thuộc đơn nháp đang trong batch — không ghi nhật ký.</summary>
    static bool IsDraftOrderOrChild(EntityEntry e, string type, HashSet<string> draftOrderIds)
    {
        if (draftOrderIds.Count == 0) return false;
        if (type == "PosSaleOrder") return PkOf(e) is { } id && draftOrderIds.Contains(id);
        foreach (var fk in OrderFkNames)
        {
            if (e.Metadata.FindProperty(fk) == null) continue;
            var p = e.Property(fk);
            var oid = (p.CurrentValue ?? p.OriginalValue)?.ToString();
            if (oid != null && draftOrderIds.Contains(oid)) return true;
        }
        return false;
    }

    static ActivityEntityChange? Describe(EntityEntry e, string type)
    {
        var id = e.Metadata.FindPrimaryKey()?.Properties
            .Select(p => e.Property(p.Name).CurrentValue?.ToString())
            .FirstOrDefault();
        var label = LabelProps
            .Select(n => e.Metadata.FindProperty(n) is null ? null : e.Property(n).CurrentValue?.ToString())
            .FirstOrDefault(v => !string.IsNullOrWhiteSpace(v));
        var sensitiveKey = type == "AppSettings" && IsSensitive(label);

        if (e.State == EntityState.Added)
        {
            var fields = e.Properties
                .Where(p => !p.Metadata.IsPrimaryKey() && !SkipFields.Contains(p.Metadata.Name))
                // Bỏ giá trị trống, mảng byte / danh sách (ảnh, dữ liệu nhị phân).
                .Where(p => p.CurrentValue is string || p.CurrentValue is not (null or IEnumerable))
                .Where(p => Fmt(p.CurrentValue) is { Length: > 0 and <= 120 })
                .Where(p => p.Metadata.Name is not ("StoreId" or "IsActive" or "Deleted" or "DeletedBy"))
                .Take(12)
                .Select(p => new ActivityFieldChange(p.Metadata.Name, null,
                    Mask(p.Metadata.Name, sensitiveKey, Fmt(p.CurrentValue))))
                .ToList();
            return new ActivityEntityChange(type, id, "Create", label, fields);
        }
        if (e.State == EntityState.Deleted)
            return new ActivityEntityChange(type, id, "Delete", label, []);

        // Sửa: xóa mềm (Deleted: null → thời điểm) coi như Xóa.
        var deletedProp = e.Metadata.FindProperty("Deleted");
        if (deletedProp != null)
        {
            var dp = e.Property("Deleted");
            if (dp.IsModified && dp.OriginalValue == null && dp.CurrentValue != null)
                return new ActivityEntityChange(type, id, "Delete", label, []);
        }
        var changed = e.Properties
            .Where(p => p.IsModified && !SkipFields.Contains(p.Metadata.Name)
                && !Equals(p.OriginalValue, p.CurrentValue)
                // Giá trị hiển thị như nhau (vd giờ chỉ lệch vài giây) → không coi là đổi.
                && Fmt(p.OriginalValue) != Fmt(p.CurrentValue))
            .Take(20)
            .Select(p => new ActivityFieldChange(p.Metadata.Name,
                Mask(p.Metadata.Name, sensitiveKey, Fmt(p.OriginalValue)),
                Mask(p.Metadata.Name, sensitiveKey, Fmt(p.CurrentValue))))
            .ToList();
        return changed.Count == 0 ? null : new ActivityEntityChange(type, id, "Update", label, changed);
    }

    public static bool IsSensitive(string? name) =>
        name != null && (SensitiveMarks.Any(m => name.Contains(m, StringComparison.OrdinalIgnoreCase)) || IsPinName(name));

    /// <summary>
    /// «PIN» chỉ khi là một từ riêng (Pin, PinCode, ManagerPin, pos.manager_pin). Trước đây so chuỗi con «pin»
    /// nên che nhầm ShippingFee / ShippingAddress / IsPinned / PriceMapping… thành «••••» trong Lịch sử thao tác.
    /// </summary>
    public static bool IsPinName(string name)
    {
        // Tách từ theo camelCase / dấu phân cách rồi so nguyên từ.
        var words = Regex.Split(Regex.Replace(name, "([a-z0-9])([A-Z])", "$1 $2"), @"[\s._\-]+")
            .Where(w => w.Length > 0)
            .Select(w => w.ToLowerInvariant());
        return words.Any(w => w is "pin" or "pincode" or "otp");
    }

    static string? Mask(string field, bool sensitiveRow, string? value) =>
        value == null ? null : (sensitiveRow && field == "Value") || IsSensitive(field) ? "••••" : value;

    static string? Fmt(object? v)
    {
        if (v == null) return null;
        var s = v switch
        {
            DateTime d => d.ToString("yyyy-MM-dd HH:mm"),
            decimal m => m.ToString("0.##"),
            double d => d.ToString("0.##"),
            bool b => b ? "Có" : "Không",
            _ => v.ToString() ?? "",
        };
        return s.Length > 160 ? s[..160] + "…" : s;
    }
}
