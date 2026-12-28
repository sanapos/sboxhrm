using ZKTecoADMS.Domain.Entities.Base;

namespace ZKTecoADMS.Domain.Entities;

public class UserRefreshToken : Entity<Guid>
{
    public Guid ApplicationUserId { get; set; }

    public string RefreshToken { get; set; } = string.Empty;

    /// <summary>
    /// Mã ngay trước <see cref="RefreshToken"/>. Mạng rớt sau khi máy chủ đã đổi mã mà app chưa nhận được mã mới → app gửi
    /// lại mã này; còn hiệu lực cho tới khi mã hiện tại được dùng lần đầu.
    /// </summary>
    public string? PreviousRefreshToken { get; set; }

    public ApplicationUser ApplicationUser { get; set; } = null!;
}