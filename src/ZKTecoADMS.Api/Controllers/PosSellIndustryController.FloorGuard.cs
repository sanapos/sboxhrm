using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Models;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Transaction + khóa cho thao tác bàn — xem <see cref="PosFloorOpGuard"/>.</summary>
public partial class PosSellIndustryController
{
    /// <summary>Đang trong thao tác bàn: thông báo realtime gửi sau khi commit (máy khác tải lại thấy dữ liệu mới).</summary>
    List<Action>? _deferredFloorNotify;

    /// <summary>
    /// Quyền thiết lập sơ đồ (khu / bàn / vị trí / đèn bi-a) — cùng mã quyền với mục «Sơ đồ bàn» và «Đèn bàn bi-a»
    /// trong Thiết lập SBOX. Thu ngân / phục vụ chỉ có Sửa bán hàng → không sửa được sơ đồ.
    /// </summary>
    internal const string FloorSetupModule = "SettingsHub";

    /// <summary>
    /// Sơ đồ theo chi nhánh: bàn chưa gắn chi nhánh (BranchId null — dữ liệu cũ) ai cũng thấy; bàn đã gắn chỉ hiện
    /// ở chi nhánh đang chọn (?branchId / header) hoặc các chi nhánh người dùng được phép. Chủ cửa hàng không chọn
    /// chi nhánh → thấy hết như trước.
    /// </summary>
    internal static IQueryable<ZKTecoADMS.Domain.Entities.PosServiceResource> ApplyResourceBranchScope(
        IQueryable<ZKTecoADMS.Domain.Entities.PosServiceResource> q,
        ZKTecoADMS.Application.Interfaces.IBranchContext? ctx)
    {
        if (ctx is not { StoreUsesBranches: true }) return q;
        if (ctx.FilterBranchId is Guid f)
            return q.Where(r => r.BranchId == null || r.BranchId == f);
        if (ctx.AllowedBranchIds is { } allowed)
        {
            var list = allowed.ToList();
            return q.Where(r => r.BranchId == null || list.Contains(r.BranchId.Value));
        }
        return q;
    }

    IQueryable<ZKTecoADMS.Domain.Entities.PosServiceResource> ApplyResourceBranchScope(
        IQueryable<ZKTecoADMS.Domain.Entities.PosServiceResource> q) =>
        ApplyResourceBranchScope(q, ZKTecoADMS.Api.Controllers.Base.BranchScopeExtensions.BranchContext(HttpContext));

    /// <summary>
    /// Chi nhánh cho bàn mới: chi nhánh đang chọn rõ (header / ?branchId), hoặc chi nhánh đang thao tác của người bị
    /// giới hạn chi nhánh. Chủ cửa hàng đang xem «tất cả» → null (bàn dùng chung, như trước).
    /// </summary>
    internal static Guid? NewResourceBranchId(ZKTecoADMS.Application.Interfaces.IBranchContext? ctx)
    {
        if (ctx is not { StoreUsesBranches: true }) return null;
        if (ctx.FilterBranchId is Guid f) return f;
        return ctx.AllowedBranchIds != null ? ctx.CurrentBranchId : null;
    }

    /// <summary>Bàn đang dùng: phiên mở / tạm dừng, đơn tạm còn món gắn bàn, lịch đặt đang giữ.</summary>
    internal sealed record FloorUsage(int Sessions, int Drafts, int Bookings);

    /// <summary><paramref name="resourceIds"/> null = mọi bàn của cửa hàng.</summary>
    internal static async Task<FloorUsage> CountFloorUsageAsync(
        ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid storeId, IReadOnlyCollection<Guid>? resourceIds,
        bool includeBookings = true)
    {
        var ids = resourceIds?.ToList();
        var sessions = await db.PosResourceSessions.AsNoTracking().CountAsync(s =>
            s.StoreId == storeId && s.Deleted == null
            && (ids == null || ids.Contains(s.ResourceId))
            && (s.Status == ZKTecoADMS.Domain.Enums.PosResourceSessionStatus.Open
                || s.Status == ZKTecoADMS.Domain.Enums.PosResourceSessionStatus.Paused));
        // Đơn tạm còn món trên bàn nhưng không còn phiên (sơ đồ vẫn hiện «đang dùng»).
        var drafts = await db.PosSaleOrders.AsNoTracking().CountAsync(o =>
            o.StoreId == storeId && o.Deleted == null
            && o.Status == ZKTecoADMS.Domain.Enums.PosSaleOrderStatus.Draft
            && o.ServiceResourceId != null
            && (ids == null || ids.Contains(o.ServiceResourceId.Value))
            && o.Lines.Any(l => l.Deleted == null)
            && !db.PosResourceSessions.Any(s => s.SaleOrderId == o.Id && s.Deleted == null
                && (s.Status == ZKTecoADMS.Domain.Enums.PosResourceSessionStatus.Open
                    || s.Status == ZKTecoADMS.Domain.Enums.PosResourceSessionStatus.Paused)));
        var bookings = !includeBookings ? 0 : await db.PosResourceReservations.AsNoTracking().CountAsync(r =>
            r.StoreId == storeId && r.Deleted == null
            && r.Status == ZKTecoADMS.Domain.Enums.PosResourceReservationStatus.Booked
            && (ids == null || ids.Contains(r.ResourceId)));
        return new FloorUsage(sessions, drafts, bookings);
    }

    /// <summary>
    /// Lý do chưa xóa được bàn / nhóm: còn phiên mở, đơn tạm còn món (sơ đồ hiện «đang dùng») hoặc lịch đặt đang giữ
    /// (tiền cọc nằm trên lịch — xóa bàn thì danh sách đặt bàn không còn thấy lịch đó). null = xóa được.
    /// </summary>
    internal static async Task<string?> ResourcesBusyReasonAsync(
        ZKTecoADMS.Infrastructure.ZKTecoDbContext db, Guid storeId, IReadOnlyCollection<Guid> resourceIds, bool many)
    {
        if (resourceIds.Count == 0) return null;
        var what = many ? "Nhóm còn bàn" : "Bàn";
        var u = await CountFloorUsageAsync(db, storeId, resourceIds);
        if (u.Sessions > 0)
            return $"{what} đang dùng — thanh toán / đóng bàn trước khi xóa";
        if (u.Drafts > 0)
            return $"{what} còn {u.Drafts} đơn chưa thanh toán — thanh toán hoặc hủy đơn trước khi xóa";
        if (u.Bookings > 0)
            return $"{what} còn {u.Bookings} lịch đặt — hủy hoặc chuyển lịch đặt sang bàn khác trước khi xóa";
        return null;
    }

    /// <summary>Có báo chế biến (nhà hàng, hoặc ngành khác chọn nút «Báo chế biến»).</summary>
    static bool KitchenEnabled(ZKTecoADMS.Domain.Entities.PosStoreSellSettings s) =>
        s.SellProfile == ZKTecoADMS.Domain.Enums.PosSellProfile.Restaurant || KitchenButtonChosen(s.ExtraJson);

    /// <summary>Lưu thiết lập này đổi cách dùng bàn / tính giờ / báo chế biến.</summary>
    static bool FloorFlagsChanged(
        ZKTecoADMS.Domain.Entities.PosStoreSellSettings before, ZKTecoADMS.Domain.Entities.PosStoreSellSettings after) =>
        (before.EnableResources && !after.EnableResources)
        || before.EnableHourlyBilling != after.EnableHourlyBilling
        || (KitchenEnabled(before) && !KitchenEnabled(after));

    /// <summary>
    /// Chặn đổi ngành / cờ khi còn bàn đang mở: tắt bàn (kể cả đơn tạm còn món, lịch đặt), đổi tính giờ (tiền giờ
    /// đang chạy tính sai), tắt báo chế biến (món chưa gửi bếp không gửi được nữa — Nhà hàng → Karaoke).
    /// </summary>
    async Task<string?> LiveFloorBlockMessageAsync(
        Guid storeId, ZKTecoADMS.Domain.Entities.PosStoreSellSettings before,
        ZKTecoADMS.Domain.Entities.PosStoreSellSettings after)
    {
        if (!FloorFlagsChanged(before, after)) return null;
        if (before.EnableResources && !after.EnableResources)
        {
            var u = await CountFloorUsageAsync(db, storeId, null);
            if (u.Sessions > 0)
                return $"Còn {u.Sessions} bàn/phiên đang mở. Thanh toán hoặc đóng bàn trước khi đổi sang chế độ không dùng bàn.";
            if (u.Drafts > 0)
                return $"Còn {u.Drafts} đơn chưa thanh toán trên bàn. Thanh toán hoặc hủy đơn trước khi đổi sang chế độ không dùng bàn.";
            if (u.Bookings > 0)
                return $"Còn {u.Bookings} lịch đặt bàn. Hủy hoặc hoàn tất lịch đặt trước khi đổi sang chế độ không dùng bàn.";
            return null;
        }
        var live = await CountFloorUsageAsync(db, storeId, null, includeBookings: false);
        var open = live.Sessions + live.Drafts;
        if (open == 0) return null;
        if (before.EnableHourlyBilling != after.EnableHourlyBilling)
            return $"Còn {open} bàn/phiên đang mở. Thanh toán hoặc đóng bàn trước khi đổi cách tính tiền giờ.";
        return $"Còn {open} bàn/phiên đang mở. Thanh toán hoặc đóng bàn trước khi tắt báo chế biến (món chưa báo bếp sẽ không gửi được).";
    }

    PosDraftLockHelper.LockActor FloorActor(string? deviceId, string? deviceName)
    {
        var display = string.IsNullOrWhiteSpace(CurrentUserEmail)
            ? CurrentUserId.ToString("N")[..8]
            : CurrentUserEmail!;
        return new PosDraftLockHelper.LockActor(CurrentUserId, EmployeeId, display, deviceId, deviceName);
    }

    /// <summary>
    /// Chạy thao tác bàn trong 1 transaction, các thao tác bàn cùng cửa hàng chạy lần lượt. Trả lỗi → rollback
    /// hết (trước đây lưu 2–3 lần rời rạc: lỗi giữa chừng để lại bàn ma / đơn tách rỗng / đặt bàn đã hủy).
    /// </summary>
    async Task<ActionResult<AppResponse<object>>> RunFloorOpAsync(
        Guid storeId, Func<Task<ActionResult<AppResponse<object>>>> body)
    {
        if (!PosFloorOpGuard.IsPostgres(db)) return await body();
        var notifies = new List<Action>();
        _deferredFloorNotify = notifies;
        ActionResult<AppResponse<object>> result;
        try
        {
            await using var tx = await db.Database.BeginTransactionAsync();
            try
            {
                await PosFloorOpGuard.LockStoreFloorAsync(db, storeId);
                result = await body();
                if (IsSuccessResult(result)) await tx.CommitAsync();
                else await tx.RollbackAsync();
            }
            catch (Exception ex) when (PosFloorOpGuard.IsRace(ex))
            {
                await tx.RollbackAsync();
                return Conflict(AppResponse<object>.Fail(PosFloorOpGuard.ChangedMessage));
            }
        }
        finally
        {
            _deferredFloorNotify = null;
        }
        if (IsSuccessResult(result))
            foreach (var notify in notifies) notify();
        return result;
    }

    static bool IsSuccessResult(ActionResult<AppResponse<object>> result) =>
        result.Result is ObjectResult { StatusCode: >= 200 and < 300 }
        || (result.Result == null && result.Value != null);
}
