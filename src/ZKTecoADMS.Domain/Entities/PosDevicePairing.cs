using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>
/// Mã ghép máy (vd máy bếp KDS) — quản lý tạo trên POS / web / BOSS, máy bếp nhập mã số hoặc quét QR để đăng nhập
/// bằng tài khoản vai Bếp mà không cần mật khẩu. Dùng một lần, hết hạn sau 10 phút.
/// </summary>
public class PosDevicePairing : Entity<Guid>
{
    public Guid StoreId { get; set; }

    /// <summary>Chi nhánh máy bếp làm việc (null = theo chi nhánh của phiên).</summary>
    public Guid? BranchId { get; set; }

    /// <summary>Mã số nhập tay (8 chữ số).</summary>
    [MaxLength(8)]
    public string Code { get; set; } = string.Empty;

    /// <summary>SHA-256 (hex) của mã trong QR — không lưu mã gốc.</summary>
    [MaxLength(64)]
    public string TokenHash { get; set; } = string.Empty;

    /// <summary>Vai trò máy: «kitchen».</summary>
    [MaxLength(20)]
    public string Role { get; set; } = "kitchen";

    /// <summary>Trạm bếp (máy in làm trạm) — null = mọi trạm.</summary>
    public Guid? StationPrinterId { get; set; }

    /// <summary>Tài khoản vai Bếp máy sẽ đăng nhập.</summary>
    public Guid KitchenUserId { get; set; }

    public DateTime ExpiresAt { get; set; }

    public DateTime? UsedAt { get; set; }

    [MaxLength(80)]
    public string? UsedDeviceKey { get; set; }

    [MaxLength(200)]
    public string? UsedDeviceName { get; set; }

    public Guid CreatedByUserId { get; set; }
}
