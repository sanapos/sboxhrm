using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Notifications;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;
using ZKTecoADMS.Infrastructure.Services.Push;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// «Duyệt từ xa» (xem <see cref="PosRemoteApprovals"/>): máy POS gửi yêu cầu + hỏi kết quả; chủ / quản lý xem danh sách
/// và duyệt / từ chối trên SBOX BOSS. Duyệt xong máy chủ cấp mã <see cref="PosAfterBillApproval"/> như khi quản lý nhập
/// mật khẩu tại máy — người duyệt được ghi vào lịch sử hủy / trả như cũ.
/// Realtime: tạo yêu cầu ghi một dòng thông báo cho từng người duyệt (SignalR «NewNotification» + đẩy FCM);
/// mọi thay đổi trạng thái phát «PosRemoteApprovalChanged» {id, status} tới người xin và người duyệt — máy POS
/// nhận kết quả ngay, BOSS tải lại «Cần duyệt» ngay (hai bên vẫn hỏi định kỳ làm dự phòng).
/// </summary>
[ApiController]
[Route("api/pos/remote-approvals")]
[Authorize]
public sealed class PosRemoteApprovalsController(
    ZKTecoDbContext db,
    IHubContext<AttendanceHub> hub,
    ILogger<PosRemoteApprovalsController> logger,
    IServiceScopeFactory scopeFactory) : AuthenticatedControllerBase
{
    /// <summary>Sự kiện SignalR khi yêu cầu duyệt từ xa đổi trạng thái (pending / approved / rejected / cancelled).</summary>
    public const string ChangedEvent = "PosRemoteApprovalChanged";
    public const string EntityType = "PosRemoteApproval";

    /// <param name="SessionId">Phiên bàn đang xin duyệt → mã cấp ra chỉ dùng cho bàn đó (app cũ không gửi → dùng chung).</param>
    public record CreateRequest(string? Reason, string? Detail, decimal? Amount, Guid? SessionId = null);
    public record RejectRequest(string? Reason);

    static readonly string[] ApproverRoles = ["StoreOwner", "Admin", "Director", "Manager"];

    static object View(PosRemoteApprovals.Request r, bool withToken) => new
    {
        id = r.Id,
        status = r.Status,
        reason = r.Reason,
        detail = r.Detail,
        amount = r.Amount,
        requestedBy = r.RequestedBy,
        createdAt = r.CreatedAt,
        expiresAt = r.ExpiresAt,
        expiresInSeconds = Math.Max(0, (int)(r.ExpiresAt - DateTime.UtcNow).TotalSeconds),
        decidedBy = r.DecidedBy,
        rejectReason = r.RejectReason,
        approvalToken = withToken && r.Status == "approved" ? r.ApprovalToken : null,
        tokenExpiresInSeconds = (int)PosAfterBillApproval.Lifetime.TotalSeconds,
    };

    async Task<string> DisplayNameAsync(CancellationToken ct)
    {
        var uid = CurrentUserId;
        var u = await db.Users.AsNoTracking().Where(x => x.Id == uid)
            .Select(x => new { x.LastName, x.FirstName, x.Email }).FirstOrDefaultAsync(ct);
        var n = $"{u?.LastName} {u?.FirstName}".Trim();
        return n.Length > 0 ? n : (u?.Email ?? CurrentUserEmail ?? "Nhân viên");
    }

    /// <summary>Thu ngân gửi yêu cầu (sau câu lỗi «Cần quản lý duyệt…»). Đẩy thông báo tới chủ / quản lý.</summary>
    [HttpPost]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Create([FromBody] CreateRequest req, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var reason = (req.Reason ?? "").Trim();
        reason = reason.StartsWith(PosAfterBillApproval.DeniedPrefix, StringComparison.OrdinalIgnoreCase)
            ? reason[PosAfterBillApproval.DeniedPrefix.Length..].TrimStart(':', ' ')
            : reason;
        if (reason.Length == 0) reason = "Thao tác sau tạm tính";
        var name = await DisplayNameAsync(ct);
        var r = PosRemoteApprovals.Create(storeId, HttpContext.BranchContext()?.CurrentBranchId, CurrentUserId, name,
            reason, req.Detail?.Trim(), req.Amount, req.SessionId);
        if (r == null)
            return Ok(AppResponse<object>.Fail("Đang có quá nhiều yêu cầu chờ duyệt — nhờ chủ / quản lý xử lý trước"));

        var approverIds = new List<Guid>();
        try
        {
            approverIds = await ApproverIdsAsync(storeId, r.BranchId, ct);
            r.ApproverIds = approverIds.ToHashSet();
            // Không gửi cho chính người xin (chủ / quản lý thao tác trên máy POS).
            approverIds.Remove(CurrentUserId);
            if (approverIds.Count > 0)
            {
                // Tự ghi tên người xin; thêm chi tiết / số tiền khi máy POS gửi kèm.
                var title = reason.Length > 30 ? $"Cần duyệt: {reason[..30].TrimEnd()}…" : $"Cần duyệt: {reason}";
                var parts = new List<string> { name };
                var detail = req.Detail?.Trim();
                if (!string.IsNullOrEmpty(detail))
                    parts.Add(detail.Length > 40 ? detail[..40].TrimEnd() + "…" : detail);
                if (req.Amount is decimal amount && amount != 0)
                    parts.Add(amount.ToString("N0", System.Globalization.CultureInfo.GetCultureInfo("vi-VN")) + "đ");
                parts.Add("mở SBOX BOSS để duyệt");
                await NotifyApproversAsync(storeId, approverIds, r, title, string.Join(" · ", parts), name, ct);
            }
        }
        catch (Exception ex)
        {
            // Không có push vẫn duyệt được: SBOX BOSS tự hỏi danh sách «Cần duyệt».
            logger.LogWarning(ex, "Không gửi được thông báo duyệt từ xa {Id}", r.Id);
        }
        return Ok(AppResponse<object>.Success(View(r, withToken: false)));
    }

    /// <summary>Máy POS hỏi kết quả; chỉ người gửi nhận mã duyệt.</summary>
    [HttpGet("{id:guid}")]
    public ActionResult<AppResponse<object>> Get(Guid id)
    {
        var r = PosRemoteApprovals.Get(RequiredStoreId, id);
        if (r == null) return Ok(AppResponse<object>.Fail("Yêu cầu không còn (đã hết hạn)"));
        return Ok(AppResponse<object>.Success(View(r, withToken: r.RequestedByUserId == CurrentUserId)));
    }

    [HttpPost("{id:guid}/cancel")]
    public async Task<ActionResult<AppResponse<object>>> Cancel(Guid id)
    {
        var r = PosRemoteApprovals.Get(RequiredStoreId, id);
        if (r == null || r.RequestedByUserId != CurrentUserId)
            return Ok(AppResponse<object>.Fail("Không tìm thấy yêu cầu"));
        if (PosRemoteApprovals.Decide(r, "cancelled", r.RequestedBy, null, null))
            await DecidedAsync(r);
        return Ok(AppResponse<object>.Success(View(r, withToken: false)));
    }

    /// <summary>Yêu cầu đang chờ của cửa hàng (SBOX BOSS).</summary>
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    public ActionResult<AppResponse<object>> Pending() =>
        Ok(AppResponse<object>.Success(PosRemoteApprovals.Pending(RequiredStoreId)
            .Where(r => r.ConcernsUser(CurrentUserId)).Select(r => View(r, false)).ToList()));

    [HttpPost("{id:guid}/approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    public async Task<ActionResult<AppResponse<object>>> Approve(Guid id, CancellationToken ct)
    {
        if (!PosAfterBillApproval.IsManagerRole(CurrentUserRole))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail("Chỉ chủ / quản lý được duyệt"));
        var storeId = RequiredStoreId;
        var r = PosRemoteApprovals.Get(storeId, id);
        if (r == null || !r.ConcernsUser(CurrentUserId)) return Ok(AppResponse<object>.Fail("Yêu cầu không còn (đã hết hạn)"));
        var approver = CurrentUserEmail ?? CurrentUserId.ToString();
        var token = PosAfterBillApproval.Issue(HttpContext.RequestServices, storeId, approver, r.SessionId);
        if (!PosRemoteApprovals.Decide(r, "approved", await DisplayNameAsync(ct), token, null))
            return Ok(AppResponse<object>.Fail(r.Status == "approved" ? "Yêu cầu đã được duyệt" : "Yêu cầu đã hết hạn hoặc đã xử lý"));
        await DecidedAsync(r);
        return Ok(AppResponse<object>.Success(View(r, withToken: false)));
    }

    [HttpPost("{id:guid}/reject")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    public async Task<ActionResult<AppResponse<object>>> Reject(Guid id, [FromBody] RejectRequest? req, CancellationToken ct)
    {
        if (!PosAfterBillApproval.IsManagerRole(CurrentUserRole))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail("Chỉ chủ / quản lý được duyệt"));
        var r = PosRemoteApprovals.Get(RequiredStoreId, id);
        if (r == null || !r.ConcernsUser(CurrentUserId)) return Ok(AppResponse<object>.Fail("Yêu cầu không còn (đã hết hạn)"));
        if (!PosRemoteApprovals.Decide(r, "rejected", await DisplayNameAsync(ct), null, req?.Reason?.Trim()))
            return Ok(AppResponse<object>.Fail("Yêu cầu đã hết hạn hoặc đã xử lý"));
        await DecidedAsync(r);
        return Ok(AppResponse<object>.Success(View(r, withToken: false)));
    }

    /// <summary>
    /// Chủ, giám đốc, quản lý trông chi nhánh đang bán. Chi nhánh không có ai (kể cả chủ) thì nhờ mọi quản lý của cửa hàng —
    /// thu ngân đang chờ, không được để yêu cầu không tới tay ai.
    /// </summary>
    async Task<List<Guid>> ApproverIdsAsync(Guid storeId, Guid? branchId, CancellationToken ct)
    {
        var people = await NotifyRecipients.PeopleAsync(db, storeId, ApproverRoles, ct);
        var near = await NotifyRecipients.InBranchAsync(db, storeId, branchId, people, ct);
        var pick = near.Any(p => p.Id != CurrentUserId) ? near : people;
        return pick.Select(p => p.Id).ToList();
    }

    /// <summary>
    /// Mỗi người duyệt một dòng thông báo (hiện trong chuông / «Cần duyệt», bấm mở tab Cần duyệt) + SignalR
    /// «NewNotification» (BOSS đang mở tải lại ngay) + đẩy FCM như trước (không qua lọc nhóm thông báo của người
    /// dùng / gói: yêu cầu sống 3 phút, tắt nhóm «Bán hàng» vì ồn không được làm mất việc cần duyệt).
    /// </summary>
    async Task NotifyApproversAsync(Guid storeId, List<Guid> approverIds, PosRemoteApprovals.Request r,
        string title, string body, string requesterName, CancellationToken ct)
    {
        var now = DateTime.UtcNow;
        var rows = approverIds.Select(uid => new Notification
        {
            Id = Guid.NewGuid(),
            TargetUserId = uid,
            Type = NotificationType.ApprovalRequired,
            Title = title,
            Message = body,
            Timestamp = now,
            IsRead = false,
            FromUserId = r.RequestedByUserId,
            RelatedEntityId = r.Id,
            RelatedEntityType = EntityType,
            CategoryCode = "pos",
            StoreId = storeId,
            CreatedAt = now,
        }).ToList();
        try
        {
            db.Notifications.AddRange(rows);
            await db.SaveChangesAsync(ct);
        }
        catch (Exception ex)
        {
            // Không lưu được dòng thông báo vẫn đẩy FCM như trước.
            logger.LogWarning(ex, "Không lưu được dòng thông báo duyệt từ xa {Id}", r.Id);
            db.ChangeTracker.Clear();
        }

        var pushes = new List<(Guid UserId, IDictionary<string, string> Data)>();
        foreach (var n in rows)
        {
            var display = new NotificationPushDisplay(title, body, requesterName, "POS");
            try
            {
                await hub.Clients.Group($"user_{n.TargetUserId}")
                    .SendAsync("NewNotification", NotificationDtoMapper.ToSignalRPayload(n, display), ct);
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "SignalR duyệt từ xa {Id} → {UserId} lỗi", r.Id, n.TargetUserId);
            }
            var data = NotificationDtoMapper.ToFcmData(n, new Dictionary<string, string>
            {
                ["type"] = "pos_remote_approval",
                ["id"] = r.Id.ToString(),
            }, display);
            pushes.Add((n.TargetUserId!.Value, data));
        }
        await BroadcastChangedAsync(r, approverIds);

        // FCM chạy nền: máy POS đang chờ phản hồi «Xin duyệt» — trước đây chờ Firebase lần lượt từng người duyệt.
        if (pushes.Count > 0)
        {
            var reqId = r.Id;
            _ = Task.Run(async () =>
            {
                try
                {
                    using var scope = scopeFactory.CreateScope();
                    var bgPush = scope.ServiceProvider.GetRequiredService<IPushNotificationService>();
                    foreach (var (userId, data) in pushes)
                    {
                        try
                        {
                            await bgPush.PushToUserAsync(userId, title, body, data: data,
                                androidTag: $"pos-approval-{reqId:N}");
                        }
                        catch (Exception ex)
                        {
                            logger.LogWarning(ex, "FCM duyệt từ xa {Id} → {UserId} lỗi", reqId, userId);
                        }
                    }
                }
                catch (Exception ex)
                {
                    logger.LogWarning(ex, "FCM duyệt từ xa {Id} lỗi", reqId);
                }
            });
        }
    }

    /// <summary>Đã duyệt / từ chối / hủy: báo người xin + mọi người duyệt; dòng thông báo «Cần duyệt» coi như đã đọc.</summary>
    async Task DecidedAsync(PosRemoteApprovals.Request r)
    {
        try
        {
            var now = DateTime.UtcNow;
            await db.Notifications
                .Where(n => n.RelatedEntityId == r.Id && n.RelatedEntityType == EntityType && !n.IsRead)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(n => n.IsRead, true)
                    .SetProperty(n => n.ReadAt, (DateTime?)now));
        }
        catch (Exception ex)
        {
            logger.LogDebug(ex, "Không đánh dấu đã đọc thông báo duyệt {Id}", r.Id);
        }
        List<Guid> approvers;
        try
        {
            // Đúng những người đã được nhờ duyệt lúc tạo yêu cầu.
            approvers = r.ApproverIds?.ToList() ?? await ApproverIdsAsync(r.StoreId, r.BranchId, CancellationToken.None);
        }
        catch
        {
            approvers = [];
        }
        await BroadcastChangedAsync(r, approvers);
    }

    async Task BroadcastChangedAsync(PosRemoteApprovals.Request r, IEnumerable<Guid> approverIds)
    {
        try
        {
            var groups = approverIds.Append(r.RequestedByUserId).Distinct().Select(id => $"user_{id}").ToList();
            await hub.Clients.Groups(groups).SendAsync(ChangedEvent, new { id = r.Id, status = r.Status });
        }
        catch (Exception ex)
        {
            logger.LogDebug(ex, "SignalR {Event} {Id} lỗi", ChangedEvent, r.Id);
        }
    }
}
