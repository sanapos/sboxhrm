namespace ZKTecoADMS.Application.Interfaces;

public interface IStoreLicenseLimitService
{
    Task<(bool Ok, string? Error)> CanAddUserAsync(Guid storeId, CancellationToken cancellationToken = default);
    Task<(bool Ok, string? Error)> CanAddDeviceAsync(Guid storeId, CancellationToken cancellationToken = default);
    Task<(bool Ok, string? Error)> CanAddBranchAsync(Guid storeId, CancellationToken cancellationToken = default);
    Task<(bool Ok, string? Error)> EnsureAccessAllowedAsync(
        Guid storeId,
        Guid userId,
        string? platform,
        string? deviceKey,
        string? deviceName,
        CancellationToken cancellationToken = default);
    /// <summary>
    /// Như <see cref="EnsureAccessAllowedAsync(Guid, Guid, string?, string?, string?, CancellationToken)"/>, kèm khóa cũ
    /// của các app SBOX khác trên CÙNG máy: dòng của các khóa đó gộp vào khóa chung (một máy = một suất).
    /// </summary>
    Task<(bool Ok, string? Error)> EnsureAccessAllowedAsync(
        Guid storeId,
        Guid userId,
        string? platform,
        string? deviceKey,
        string? deviceName,
        IReadOnlyList<string>? aliasKeys,
        CancellationToken cancellationToken = default) =>
        EnsureAccessAllowedAsync(storeId, userId, platform, deviceKey, deviceName, cancellationToken);

    /// <summary>
    /// Làm mới phiên: gộp khóa cũ trên cùng máy vào khóa chung — chỉ khi máy còn dòng hiệu lực (không mở lại máy đã
    /// bị gỡ). Mặc định không làm gì.
    /// </summary>
    Task MergeAccessDeviceAliasesAsync(
        Guid storeId,
        Guid userId,
        string? platform,
        string? deviceKey,
        string? deviceName,
        IReadOnlyList<string> aliasKeys,
        CancellationToken cancellationToken = default) => Task.CompletedTask;

    /// <summary>Thiết bị này đã bị gỡ khỏi danh sách thiết bị truy cập của cửa hàng.</summary>
    Task<bool> IsAccessDeviceReleasedAsync(Guid storeId, string? deviceKey, CancellationToken cancellationToken = default);
    Task<bool> CanSendFcmAsync(Guid storeId, string? categoryCode, CancellationToken cancellationToken = default);
}
