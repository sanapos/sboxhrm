using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Application.Helpers;

public static class StoreLicenseHelper
{
    public const string ExpiredErrorCode = "LICENSE_EXPIRED";

    public const string ExpiredMessage =
        "Cửa hàng đã hết hạn sử dụng. Vui lòng liên hệ quản trị viên để gia hạn.";

    public const string LockedErrorCode = "STORE_LOCKED";

    /// <summary>Thông báo khi SuperAdmin / đại lý đã khoá cửa hàng.</summary>
    public static string LockedMessage(string? reason) =>
        string.IsNullOrWhiteSpace(reason)
            ? "Cửa hàng đã bị khóa. Vui lòng liên hệ quản trị viên."
            : $"Cửa hàng đã bị khóa: {reason.Trim()}. Vui lòng liên hệ quản trị viên.";

    public const string BySuperAdmin = "SuperAdmin";
    public const string ByAgent = "Agent";

    public const string LockedByAdminMessage =
        "Cửa hàng do quản trị hệ thống khóa — đại lý không tự mở được. Vui lòng liên hệ quản trị.";
    public const string DeactivatedByAdminMessage =
        "Cửa hàng do quản trị hệ thống ngừng — đại lý không tự bật lại được. Vui lòng liên hệ quản trị.";

    /// <summary>Khóa cửa hàng, ghi rõ ai khóa. Mở / bật lại thì xóa dấu.</summary>
    public static void Lock(Store store, string? reason, string by)
    {
        store.IsLocked = true;
        store.LockReason = reason;
        store.LockedAt = DateTime.UtcNow;
        store.LockedByRole = by;
    }

    public static void Unlock(Store store)
    {
        store.IsLocked = false;
        store.LockReason = null;
        store.LockedAt = null;
        store.LockedByRole = null;
    }

    public static void SetActive(Store store, bool active, string by)
    {
        store.IsActive = active;
        store.DeactivatedByRole = active ? null : by;
    }

    /// <summary>Đại lý chỉ mở / bật lại cửa hàng do chính đại lý khóa / ngừng (dữ liệu cũ không rõ ai → quản trị mở).</summary>
    public static bool AgentCanUnlock(Store store) => !store.IsLocked || store.LockedByRole == ByAgent;
    public static bool AgentCanActivate(Store store) => store.IsActive || store.DeactivatedByRole == ByAgent;

    /// <summary>
    /// Gia hạn / kích khóa bản quyền KHÔNG mở khóa cửa hàng — trả câu nhắc để người thao tác biết cửa hàng vẫn đang khóa.
    /// </summary>
    public static string? StillBlockedNote(Store store) =>
        store.IsLocked ? "Đã cộng ngày nhưng cửa hàng vẫn đang bị khóa — mở khóa riêng nếu cho hoạt động lại."
        : !store.IsActive ? "Đã cộng ngày nhưng cửa hàng đang ngừng hoạt động — bật lại riêng nếu cho hoạt động."
        : null;

    /// <summary>Số ngày còn lại theo ngày lịch: hết hạn hôm nay = 0, hôm qua = -1 (mọi màn dùng chung một cách đếm).</summary>
    public static int? DaysLeft(Store store, DateTime? utcNow = null) =>
        GetEffectiveExpiryDate(store) is { } e ? (int)(e - (utcNow ?? DateTime.UtcNow).Date).TotalDays : null;

    /// <summary>Đang dùng thử thật: chưa có hạn mua và còn kỳ thử. Cửa hàng đã có ExpiryDate không còn là «dùng thử».</summary>
    public static bool IsOnTrial(Store store) =>
        !store.ExpiryDate.HasValue && store.TrialStartDate.HasValue && store.TrialDays > 0;

    /// <summary>
    /// Hạn sử dụng khi gán gói cho cửa hàng (gói 0 ngày = không giới hạn). Không bao giờ làm NGẮN hạn đang có:
    /// chưa hết hạn → giữ nguyên; không hạn → vẫn không hạn; hết hạn → tính lại từ hôm nay theo gói.
    /// <paramref name="extendTrial"/>: đang dùng thử thì lấy mốc xa hơn giữa hạn thử và thời hạn gói.
    /// Trả true khi hạn thay đổi.
    /// </summary>
    public static bool ApplyPackageTerm(Store store, int packageDays, bool extendTrial = false, DateTime? utcNow = null)
    {
        var now = utcNow ?? DateTime.UtcNow;
        var current = GetEffectiveExpiryDate(store);
        if (current == null) return false;
        var expired = IsExpired(store, now);
        if (!expired && !(extendTrial && IsOnTrial(store))) return false;
        if (packageDays <= 0)
        {
            store.ExpiryDate = null;
            store.TrialStartDate = null;
            store.TrialDays = 0;
            return true;
        }
        var target = now.Date.AddDays(packageDays);
        if (target <= current) return false;
        store.ExpiryDate = target;
        return true;
    }

    /// <summary>Số ngày thử khi đăng ký: số ngày dùng thử của gói, gói không đặt thì theo thời hạn gói (0 = không giới hạn).</summary>
    public static int RegistrationTrialDays(ServicePackage? package) =>
        package == null ? 14 : package.TrialDays > 0 ? package.TrialDays : package.DefaultDurationDays;

    /// <summary>Cache trạng thái chặn của StoreLicenseMiddleware — xoá khi khoá/mở/gia hạn để có hiệu lực ngay.</summary>
    public static string AccessCacheKey(Guid storeId) => $"__store_license_expired__{storeId}";

    /// <summary>
    /// Cùng logic với LoginCommandHandler: ExpiryDate hoặc hết trial.
    /// </summary>
    public static bool IsExpired(Store store, DateTime? utcNow = null)
    {
        var now = (utcNow ?? DateTime.UtcNow).Date;

        if (store.ExpiryDate.HasValue)
            return store.ExpiryDate.Value.Date < now;

        if (store.TrialStartDate.HasValue && store.TrialDays > 0)
        {
            var trialEnd = store.TrialStartDate.Value.Date.AddDays(store.TrialDays);
            return trialEnd < now;
        }

        return false;
    }

    /// <summary>
    /// Ngày hết hạn hiệu lực (ExpiryDate hoặc cuối trial).
    /// </summary>
    public static DateTime? GetEffectiveExpiryDate(Store store)
    {
        if (store.ExpiryDate.HasValue)
            return store.ExpiryDate.Value.Date;

        if (store.TrialStartDate.HasValue && store.TrialDays > 0)
            return store.TrialStartDate.Value.Date.AddDays(store.TrialDays);

        return null;
    }

    /// <summary>
    /// Ngày gốc để cộng thêm khi gia hạn — giữ số ngày còn lại (kể cả trial).
    /// </summary>
    public static DateTime GetRenewalBaseDate(Store store, DateTime? utcNow = null)
    {
        var today = (utcNow ?? DateTime.UtcNow).Date;
        var effective = GetEffectiveExpiryDate(store);
        if (!effective.HasValue || effective.Value < today)
            return today;

        return effective.Value;
    }

    public static DateTime ComputeExtendedExpiryDate(Store store, int daysToAdd, DateTime? utcNow = null)
    {
        if (daysToAdd <= 0)
            throw new ArgumentOutOfRangeException(nameof(daysToAdd));

        return GetRenewalBaseDate(store, utcNow).AddDays(daysToAdd);
    }
}
