using System.Reflection;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Cảnh báo cho chủ (hủy đơn đã thu, hủy món đã báo bếp, giảm giá lớn, đóng ca lệch), «món đã xong» tới phục vụ
/// khu bàn / thu ngân đang mở ca, khách QR gọi nhân viên (chống spam 30 giây).
/// </summary>
public class PosOwnerAlertNotifyTests
{
    public class CaptureProxy : DispatchProxy
    {
        public readonly List<(List<Guid> To, NotificationType Type, string Title, string Message, string? Entity)> Sent = [];

        protected override object? Invoke(MethodInfo? m, object?[]? args)
        {
            // Gửi theo chi nhánh có thêm tham số chi nhánh ở đầu.
            var at = m?.Name switch
            {
                nameof(ISystemNotificationService.CreateAndSendToUsersAsync) => 0,
                nameof(ISystemNotificationService.CreateAndSendToBranchAsync) => 1,
                _ => -1,
            };
            if (at >= 0 && args != null)
                lock (Sent)
                    Sent.Add((((IEnumerable<Guid>)args[at]!).ToList(), (NotificationType)args[at + 1]!, (string)args[at + 2]!,
                        (string)args[at + 3]!, (string?)args[at + 6]));
            return Task.CompletedTask;
        }
    }

    readonly Guid _store = Guid.NewGuid();
    readonly Guid _manager = Guid.NewGuid();
    readonly Guid _cashier = Guid.NewGuid();
    readonly Guid _waiterA = Guid.NewGuid();
    readonly Guid _waiterB = Guid.NewGuid();
    readonly ZKTecoDbContext _db;
    readonly ISystemNotificationService _n;
    readonly CaptureProxy _cap;

    public PosOwnerAlertNotifyTests()
    {
        var services = new ServiceCollection();
        services.AddDbContext<ZKTecoDbContext>(o => o.UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
        _db = services.BuildServiceProvider().CreateScope().ServiceProvider.GetRequiredService<ZKTecoDbContext>();
        void User(Guid id, string email, Roles role) => _db.Users.Add(new ApplicationUser
        {
            Id = id, Email = email, UserName = email, StoreId = _store, IsActive = true, Role = role.ToString(), FirstName = "A", LastName = email,
        });
        User(_manager, "ql@test", Roles.Manager);
        User(_cashier, "tn@test", Roles.Cashier);
        User(_waiterA, "pva@test", Roles.Waiter);
        User(_waiterB, "pvb@test", Roles.Waiter);
        // Trưởng phòng mặc định chỉ có «PosSaleOrders», còn API mở đơn đòi «PosSell»: không báo thứ họ bấm vào là bị từ chối.
        User(Guid.NewGuid(), "tp@test", Roles.DepartmentHead);
        foreach (var (module, role) in new[]
                 {
                     ("PosSell", Roles.Manager), ("PosCashierShift", Roles.Manager), ("PosSaleOrders", Roles.DepartmentHead),
                 })
        {
            var permission = new Permission { Id = Guid.NewGuid(), Module = module, ModuleDisplayName = module };
            _db.Permissions.Add(permission);
            _db.RolePermissions.Add(new RolePermission
            {
                Id = Guid.NewGuid(), StoreId = _store, RoleName = role.ToString(), PermissionId = permission.Id,
                CanView = true, IsActive = true,
            });
        }
        _db.SaveChanges();
        PosOwnerAlertSettings.Forget(_store);
        _n = DispatchProxy.Create<ISystemNotificationService, CaptureProxy>();
        _cap = (CaptureProxy)(object)_n;
    }

    // ---- Ngưỡng ----

    [Theory]
    [InlineData(300_000, 1_000_000, true)]   // 30 %
    [InlineData(290_000, 1_000_000, false)]  // 29 %, dưới 500k
    [InlineData(500_000, 5_000_000, true)]   // 10 % nhưng ≥ 500k
    [InlineData(0, 1_000_000, false)]
    public void Big_discount_threshold_default(decimal discount, decimal goods, bool expected) =>
        Assert.Equal(expected, new PosOwnerAlertConfig().IsBigDiscount(discount, goods));

    [Fact]
    public void Thresholds_can_be_turned_off_and_clamped()
    {
        Assert.False(new PosOwnerAlertConfig { BigDiscount = false }.IsBigDiscount(900_000, 1_000_000));
        var onlyAmount = new PosOwnerAlertConfig { DiscountPercent = 0, DiscountAmount = 100_000 };
        Assert.False(onlyAmount.IsBigDiscount(90_000, 100_000));
        Assert.True(onlyAmount.IsBigDiscount(100_000, 10_000_000));
        var parsed = PosOwnerAlertSettings.Parse("{\"discountPercent\":250,\"shiftDiffAmount\":-5,\"kitchenVoid\":false}");
        Assert.Equal(100, parsed.DiscountPercent);
        Assert.Equal(0, parsed.ShiftDiffAmount);
        Assert.False(parsed.KitchenVoid);
        Assert.True(parsed.CancelPaid); // khóa thiếu giữ mặc định
        Assert.True(PosOwnerAlertSettings.Parse("không phải json").ShiftDiff);
    }

    [Theory]
    [InlineData(-50_000, true)]
    [InlineData(60_000, true)]
    [InlineData(-49_000, false)]
    [InlineData(0, false)]
    public void Shift_difference_threshold_default(decimal diff, bool expected) =>
        Assert.Equal(expected, new PosOwnerAlertConfig().IsShiftDiffAlert(diff));

    // ---- Cảnh báo chủ ----

    Guid AddCompletedOrder(decimal subTotal, decimal orderDiscount, decimal lineDiscount, decimal promo = 0)
    {
        var order = new PosSaleOrder
        {
            Id = Guid.NewGuid(), StoreId = _store, OrderNo = "HD000123", Status = PosSaleOrderStatus.Completed,
            SubTotal = subTotal, Discount = orderDiscount, PromotionDiscount = promo,
            Total = subTotal - orderDiscount - lineDiscount, IsActive = true,
        };
        _db.PosSaleOrders.Add(order);
        _db.PosSaleOrderLines.Add(new PosSaleOrderLine
        {
            Id = Guid.NewGuid(), StoreId = _store, SaleOrderId = order.Id, ProductId = Guid.NewGuid(),
            ProductName = "Lẩu", Qty = 1, UnitPrice = subTotal, DiscountAmount = lineDiscount,
            LineTotal = subTotal - lineDiscount, IsActive = true,
        });
        _db.SaveChanges();
        return order.Id;
    }

    [Fact]
    public async Task Big_manual_discount_alerts_managers_but_not_the_cashier_who_sold()
    {
        var id = AddCompletedOrder(1_000_000, 200_000, 150_000);

        await PosNotificationHelper.NotifyBigDiscountAsync(_n, _db, _store, id, "HD000123", _cashier);

        var sent = Assert.Single(_cap.Sent);
        Assert.Equal([_manager], sent.To);
        Assert.Equal(NotificationType.Warning, sent.Type);
        Assert.Equal("Giảm giá lớn · Đơn HD000123", sent.Title);
        Assert.Contains("Giảm 350.000đ (35%)", sent.Message);
        Assert.Equal("PosSaleOrder", sent.Entity);
    }

    [Fact]
    public async Task Promotion_discount_is_not_counted_as_manual()
    {
        // 400k giảm nhưng 300k là khuyến mãi tự áp → giảm tay 100k (10 %) → không báo.
        var id = AddCompletedOrder(1_000_000, 400_000, 0, promo: 300_000);
        await PosNotificationHelper.NotifyBigDiscountAsync(_n, _db, _store, id, "HD000123", _cashier);
        Assert.Empty(_cap.Sent);
    }

    [Fact]
    public async Task Paid_order_cancel_alert_respects_switch()
    {
        var id = AddCompletedOrder(250_000, 0, 0);
        await PosNotificationHelper.NotifyPaidOrderCancelledAsync(_n, _db, _store, id, "HD000123", 250_000,
            "Khách đổi ý", _cashier);
        var sent = Assert.Single(_cap.Sent);
        Assert.Equal("Hủy đơn đã thu tiền · HD000123 · 250.000đ", sent.Title);
        Assert.Contains("Lý do: Khách đổi ý", sent.Message);

        await PosOwnerAlertSettings.SaveAsync(_db, _store, new PosOwnerAlertConfig { CancelPaid = false }, "ql@test");
        await PosNotificationHelper.NotifyPaidOrderCancelledAsync(_n, _db, _store, id, "HD000123", 250_000,
            null, _cashier);
        Assert.Single(_cap.Sent);
        // Lưu lại lần hai sửa đúng dòng cũ (không thêm dòng).
        await PosOwnerAlertSettings.SaveAsync(_db, _store, new PosOwnerAlertConfig { CancelPaid = true }, "ql@test");
        Assert.Equal(1, await _db.AppSettings.CountAsync(s => s.StoreId == _store && s.Key == PosOwnerAlertSettings.Key));
        PosOwnerAlertSettings.Forget(_store);
        Assert.True((await PosOwnerAlertSettings.GetAsync(_db, _store)).CancelPaid);
    }

    [Fact]
    public async Task Kitchen_void_alert_summarises_items_and_amount()
    {
        await PosNotificationHelper.NotifyKitchenVoidAsync(_n, _db, _store, Guid.NewGuid(), "D7", "Bàn 3",
            [("Bò lúc lắc", 1, 120_000), ("Trà đá", 2, 10_000)], "Khách hủy", afterBill: true, _waiterA);
        var sent = Assert.Single(_cap.Sent);
        Assert.Equal([_manager], sent.To);
        Assert.Equal("Hủy món đã báo bếp · Bàn 3", sent.Title);
        Assert.Equal("Bò lúc lắc ×1, Trà đá ×2 · 130.000đ · sau tạm tính · Lý do: Khách hủy", sent.Message);
    }

    [Fact]
    public async Task Shift_close_short_alerts_with_amounts()
    {
        await PosNotificationHelper.NotifyCashierShiftDifferenceAsync(_n, _db, _store, Guid.NewGuid(), "Lan",
            expected: 2_000_000, counted: 1_900_000, fromUserId: _cashier);
        var sent = Assert.Single(_cap.Sent);
        Assert.Equal("Đóng ca thiếu 100.000đ", sent.Title);
        Assert.Equal("Ca của Lan · phải có 2.000.000đ · đếm được 1.900.000đ", sent.Message);
        Assert.Equal("PosCashierShift", sent.Entity);

        await PosNotificationHelper.NotifyCashierShiftDifferenceAsync(_n, _db, _store, Guid.NewGuid(), "Lan",
            expected: 2_000_000, counted: 2_010_000, fromUserId: _cashier);
        Assert.Single(_cap.Sent); // lệch 10k < ngưỡng 50k
    }

    // ---- Bếp → phục vụ ----

    (Guid OrderId, Guid AreaId) AddTableOrder(Guid? branchId = null)
    {
        var area = new PosServiceArea { Id = Guid.NewGuid(), StoreId = _store, Name = "Tầng 2", IsActive = true };
        var table = new PosServiceResource
        {
            Id = Guid.NewGuid(), StoreId = _store, AreaId = area.Id, Name = "Bàn 9", IsActive = true, BranchId = branchId,
        };
        var order = new PosSaleOrder
        {
            Id = Guid.NewGuid(), StoreId = _store, OrderNo = "D9", Status = PosSaleOrderStatus.Draft,
            ServiceResourceId = table.Id, BranchId = branchId, IsActive = true,
        };
        _db.PosServiceAreas.Add(area);
        _db.PosServiceResources.Add(table);
        _db.PosSaleOrders.Add(order);
        _db.SaveChanges();
        return (order.Id, area.Id);
    }

    void Assign(Guid userId, Guid areaId) =>
        _db.PosServiceAreaAssignments.Add(new PosServiceAreaAssignment
        {
            Id = Guid.NewGuid(), StoreId = _store, UserId = userId, AreaId = areaId, IsActive = true,
        });

    void OpenShift(Guid userId, Guid? branchId = null) =>
        _db.PosCashierShifts.Add(new PosCashierShift
        {
            Id = Guid.NewGuid(), StoreId = _store, OpenedByUserId = userId, OpenedAt = DateTime.UtcNow,
            Status = "Open", BranchId = branchId, IsActive = true,
        });

    [Fact]
    public async Task Kitchen_ready_goes_to_orderer_and_area_waiter_once_each()
    {
        var (orderId, areaId) = AddTableOrder();
        Assign(_waiterB, areaId);
        Assign(_waiterA, areaId);
        OpenShift(_cashier); // có người phụ trách khu → không cần báo thu ngân
        _db.SaveChanges();

        await PosNotificationHelper.NotifyKitchenReadyAsync(_n, _db, _store,
            [(orderId, "Phở", 2m, "pva@test")], fromUserId: null);

        var sent = Assert.Single(_cap.Sent);
        Assert.Equal(new[] { _waiterA, _waiterB }.OrderBy(x => x), sent.To.OrderBy(x => x));
        Assert.Equal("Bàn 9: món đã xong", sent.Title);
        Assert.Equal("PosKitchenReady", sent.Entity);
    }

    [Fact]
    public async Task Kitchen_ready_without_area_staff_goes_to_open_shift_cashier()
    {
        var branch = Guid.NewGuid();
        var (orderId, _) = AddTableOrder(branch);
        OpenShift(_cashier, branch);
        OpenShift(_manager, Guid.NewGuid()); // ca chi nhánh khác
        _db.SaveChanges();

        await PosNotificationHelper.NotifyKitchenReadyAsync(_n, _db, _store,
            [(orderId, "Phở", 1m, null)], fromUserId: null);

        var sent = Assert.Single(_cap.Sent);
        Assert.Equal([_cashier], sent.To);
    }

    [Fact]
    public async Task Table_call_notifies_area_staff_and_cashier_once_per_30s()
    {
        var (_, areaId) = AddTableOrder();
        var tableId = await _db.PosServiceResources.Where(r => r.AreaId == areaId).Select(r => r.Id).SingleAsync();
        Assign(_waiterB, areaId);
        OpenShift(_cashier);
        _db.SaveChanges();

        await PosNotificationHelper.NotifyTableCallAsync(_n, _db, _store, tableId, "Bàn 9", payment: true);
        await PosNotificationHelper.NotifyTableCallAsync(_n, _db, _store, tableId, "Bàn 9", payment: true);

        var sent = Assert.Single(_cap.Sent);
        Assert.Equal(new[] { _waiterB, _cashier }.OrderBy(x => x), sent.To.OrderBy(x => x));
        Assert.Equal("Bàn 9 gọi thanh toán", sent.Title);
        Assert.Equal("PosTableCall", sent.Entity);

        // Gọi nhân viên là loại khác — không bị chặn bởi lần gọi thanh toán.
        await PosNotificationHelper.NotifyTableCallAsync(_n, _db, _store, tableId, "Bàn 9", payment: false);
        Assert.Equal(2, _cap.Sent.Count);
    }

    [Fact]
    public void Table_call_cooldown_expires_after_30_seconds()
    {
        var store = Guid.NewGuid();
        var table = Guid.NewGuid();
        var t0 = DateTime.UtcNow;
        Assert.True(PosNotificationHelper.TableCallAllowed(store, table, false, t0));
        Assert.False(PosNotificationHelper.TableCallAllowed(store, table, false, t0.AddSeconds(29)));
        Assert.True(PosNotificationHelper.TableCallAllowed(store, table, false, t0.AddSeconds(31)));
    }
}
