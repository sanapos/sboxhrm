using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Application.Interfaces;

/// <summary>Khớp phiếu phạt tự động (trễ, sớm, quên chấm, nghỉ không phép) với đơn nghỉ vừa đổi.</summary>
public interface ILeavePenaltySync
{
    /// <param name="leave">Đơn sau khi đổi.</param>
    /// <param name="wasApprovedRange">Khoảng ngày đơn đã duyệt TRƯỚC khi đổi (null = trước đó chưa duyệt).</param>
    /// <param name="removed">Đơn đã bị xóa.</param>
    Task RunAsync(Leave leave, Guid storeId, (DateTime Start, DateTime End)? wasApprovedRange = null, bool removed = false,
        CancellationToken cancellationToken = default);
}
