using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>Thiết bị đã từng đăng nhập vào cửa hàng (web / mobile / POS) — đếm theo gói MaxAccessDevices.</summary>
public class StoreAccessDevice : AuditableEntity<Guid>
{
    [Required]
    public Guid StoreId { get; set; }
    public virtual Store? Store { get; set; }

    public Guid? UserId { get; set; }

    [Required]
    [MaxLength(80)]
    public string DeviceKey { get; set; } = string.Empty;

    [Required]
    [MaxLength(20)]
    public string Platform { get; set; } = "web";

    [MaxLength(200)]
    public string? DeviceName { get; set; }

    public DateTime LastSeenAt { get; set; } = DateTime.UtcNow;

    /// <summary>
    /// Các app / nền tảng đã dùng khóa máy này («SBOX POS|pos;SBOX BOSS|android») — một máy cài nhiều app SBOX
    /// dùng chung một khóa nên chỉ tính một suất; màn «Thiết bị truy cập» hiện các app trên cùng dòng.
    /// </summary>
    [MaxLength(400)]
    public string? Apps { get; set; }

    /// <summary>
    /// Khóa cũ của một app trên CÙNG máy đã gộp vào khóa chung này (app gửi kèm khi đăng nhập / làm mới phiên).
    /// Dòng đã gộp không tính suất, không hiện trong danh sách; app bản cũ còn dùng khóa này vẫn được coi là máy đó.
    /// </summary>
    [MaxLength(80)]
    public string? MergedIntoKey { get; set; }
}
