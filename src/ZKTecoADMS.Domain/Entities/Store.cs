using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Domain.Entities;

public class Store : Entity<Guid>
{
    public string Name { get; set; } = string.Empty;
    public string Code { get; set; } = string.Empty; // Mã cửa hàng duy nhất (ví dụ: sanapos)
    /// <summary>
    /// Mã cũ trước khi Super Admin đổi mã (chữ thường, cách nhau dấu phẩy). Vẫn đăng nhập được bằng mã cũ,
    /// cửa hàng khác không lấy lại được, và tệp đã tải lên ở stores/{mã cũ}/ vẫn thuộc cửa hàng này.
    /// </summary>
    public string? PreviousCodes { get; set; }
    public string? Description { get; set; }
    public string? Address { get; set; }
    /// <summary>Tỉnh / thành phố (điền khi đăng ký cửa hàng).</summary>
    public string? Province { get; set; }
    public string? Phone { get; set; }
    public bool IsActive { get; set; } = true;

    // Lock status
    public bool IsLocked { get; set; } = false;
    public string? LockReason { get; set; }
    public DateTime? LockedAt { get; set; }

    /// <summary>
    /// Ai khóa / ngừng cửa hàng: <c>SuperAdmin</c> hoặc <c>Agent</c> (null = dữ liệu cũ, coi như SuperAdmin).
    /// Đại lý chỉ mở lại được cửa hàng do chính đại lý khóa / ngừng.
    /// </summary>
    public string? LockedByRole { get; set; }
    public string? DeactivatedByRole { get; set; }

    /// <summary>Mốc UTC: mọi access token của cửa hàng phát hành trước mốc này bị từ chối.</summary>
    public DateTime? SessionsRevokedAt { get; set; }

    // License
    public LicenseType LicenseType { get; set; } = LicenseType.Basic;
    public string? LicenseKey { get; set; }
    public DateTime? ExpiryDate { get; set; }
    public int MaxUsers { get; set; } = 10;
    public int MaxDevices { get; set; } = 2;
    public int MaxAccessDevices { get; set; } = 0;
    public bool AllowWeb { get; set; } = true;
    public bool AllowMobile { get; set; } = true;
    public int MaxBranches { get; set; } = 0;
    public bool AllowFcm { get; set; } = true;

    /// <summary>
    /// Giới hạn RIÊNG của cửa hàng (JSON, trường nào null = theo gói): maxUsers, maxDevices, maxAccessDevices,
    /// maxBranches, allowFcm, fcmCategories. Do Super Admin đặt, không bị ghi đè khi đổi gói.
    /// </summary>
    public string? LimitOverridesJson { get; set; }
    public string AllowedFcmCategories { get; set; } = "[]";

    /// <summary>
    /// Số lần gia hạn (tối đa 3)
    /// </summary>
    public int RenewalCount { get; set; } = 0;

    // Service Package
    public Guid? ServicePackageId { get; set; }
    public virtual ServicePackage? ServicePackage { get; set; }

    /// <summary>
    /// Ngày bắt đầu dùng thử (mặc định khi tạo store)
    /// </summary>
    public DateTime? TrialStartDate { get; set; }

    /// <summary>
    /// Số ngày dùng thử (mặc định 14)
    /// </summary>
    public int TrialDays { get; set; } = 14;

    // Owner của cửa hàng (nullable để có thể tạo store trước khi gán owner)
    public Guid? OwnerId { get; set; }
    public virtual ApplicationUser? Owner { get; set; }

    // Danh sách nhân viên thuộc cửa hàng
    public virtual ICollection<ApplicationUser> Users { get; set; } = [];

    // Danh sách thiết bị thuộc cửa hàng
    public virtual ICollection<Device> Devices { get; set; } = [];

    // Agent quản lý cửa hàng
    public Guid? AgentId { get; set; }
    public virtual Agent? Agent { get; set; }

    // License keys
    public virtual ICollection<LicenseKey> LicenseKeys { get; set; } = [];

    /// <summary>JSON mảng mã chức năng cấp thêm riêng cho cửa hàng (ngoài gói)</summary>
    public string? ExtraModules { get; set; }

    /// <summary>JSON mảng mã chức năng chặn riêng cho cửa hàng (dù gói có)</summary>
    public string? BlockedModules { get; set; }

    /// <summary>JSON mảng mã chức năng đã cấp quyền vai trò lần gần nhất (StorePermissionSyncHelper)</summary>
    public string? PermissionSyncedModules { get; set; }

    /// <summary>Ghi chú nội bộ của Super Admin về cửa hàng</summary>
    public string? AdminNote { get; set; }
}
