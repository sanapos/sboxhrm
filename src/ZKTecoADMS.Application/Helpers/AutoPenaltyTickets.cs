using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Helpers;

/// <summary>Phiếu phạt do máy lập từ chấm công (khác phiếu quản lý lập tay — không được tự hủy / lập lại).</summary>
public static class AutoPenaltyTickets
{
    /// <summary>Lý do hủy do hệ thống ghi luôn bắt đầu bằng cụm này (phân biệt với quản lý tự tay hủy).</summary>
    public const string SystemCancelPrefix = "Tự động hủy";

    public static bool IsAuto(PenaltyTicket t) => t.Type switch
    {
        PenaltyTicketType.Late or PenaltyTicketType.EarlyLeave => t.AttendanceId != null || t.ActualPunchTime != null,
        PenaltyTicketType.ForgotCheck => (t.Description ?? "").StartsWith("Quên chấm", StringComparison.Ordinal),
        PenaltyTicketType.UnauthorizedLeave => (t.Description ?? "").StartsWith("Nghỉ không phép ngày", StringComparison.Ordinal),
        _ => false,
    };

    /// <summary>Quản lý đã tự tay hủy phiếu này (tha phạt / chấp nhận khiếu nại).</summary>
    public static bool ForgivenByManager(PenaltyTicket t) =>
        t.Status == PenaltyTicketStatus.Cancelled
        && t.ProcessedById != null
        && !(t.CancellationReason ?? "").StartsWith(SystemCancelPrefix, StringComparison.Ordinal);
}
