using System.Reflection;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Phân quyền nhân viên trên màn bán: tài khoản chỉ order (không có Bán hàng · Duyệt) không thanh toán được qua mọi
/// API; quyền con «In tạm tính» (PosSellPrintBill); đơn online «Giao thành công» / hủy đơn đã thu; đổi tài khoản
/// nhận tiền Tingee cần quyền Tài khoản NH.
/// </summary>
[Collection("pos-pg")]
public class PosStaffPermissionTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    /// <summary>Quyền giả: chỉ những (chức năng, thao tác) được liệt kê.</summary>
    sealed class Perms(params (string Module, ModulePermissionAction Action)[] grants) : IModulePermissionService
    {
        readonly HashSet<(string, ModulePermissionAction)> _g = [.. grants];

        public Task<IReadOnlyDictionary<string, ModulePermissionDto>> GetEffectivePermissionsAsync(
            Guid userId, string role, Guid? storeId, CancellationToken cancellationToken = default) =>
            Task.FromResult<IReadOnlyDictionary<string, ModulePermissionDto>>(new Dictionary<string, ModulePermissionDto>());

        public Task<bool> HasPermissionAsync(Guid userId, string role, Guid? storeId, string module,
            ModulePermissionAction action, CancellationToken cancellationToken = default) =>
            Task.FromResult(_g.Contains((module, action)));
    }

    /// <summary>Tài khoản Order theo mẫu: Bán hàng Xem / Thêm / Sửa, không Duyệt (thanh toán).</summary>
    static readonly (string, ModulePermissionAction)[] Waiter =
    [
        ("PosSell", ModulePermissionAction.View), ("PosSell", ModulePermissionAction.Create),
        ("PosSell", ModulePermissionAction.Edit),
    ];

    static T WithPerms<T>(T c, Guid store, string role, IModulePermissionService perms) where T : ControllerBase
    {
        PosPgFixture.As(c, store, role);
        var sc = new ServiceCollection();
        sc.AddSingleton(perms);
        c.HttpContext.RequestServices = sc.BuildServiceProvider();
        return c;
    }

    static int? Status<T>(ActionResult<T> r) => (r.Result as ObjectResult)?.StatusCode;

    // ── Mẫu quyền ─────────────────────────────────────────────────────────

    [Fact]
    public void Print_bill_is_a_sell_sub_permission()
    {
        var m = FeatureModuleCatalog.All.Single(x => x.Code == "PosSellPrintBill");
        Assert.False(m.SelectableForPackage); // đi theo Bán hàng, không chọn theo gói
        Assert.Equal(FeatureModuleCatalog.CatSell, m.Category);
    }

    [Fact]
    public void Presets_keep_print_bill_for_waiter_and_cashier_but_not_payment_for_waiter()
    {
        var waiter = PermissionPresetCatalog.Build("pos.waiter");
        Assert.True(waiter["PosSellPrintBill"].A);
        Assert.False(waiter["PosSell"].A); // Order: không thanh toán
        Assert.True(waiter["PosSell"].C);
        Assert.True(PermissionPresetCatalog.Build("pos.cashier")["PosSellPrintBill"].A);
        Assert.True(PermissionPresetCatalog.Build("pos.manager")["PosSellPrintBill"].A);
        Assert.True(PermissionPresetCatalog.Build("pos.director")["PosSellPrintBill"].A);

        var pos = new HashSet<string>(["PosSell", "PosProducts"], StringComparer.OrdinalIgnoreCase);
        Assert.True(PermissionPresetCatalog.DefaultFlags("Waiter", "PosSellPrintBill", pos).A); // quyền con theo Bán hàng
        var hrmOnly = new HashSet<string>(["Attendance", "Employee"], StringComparer.OrdinalIgnoreCase);
        Assert.False(PermissionPresetCatalog.DefaultFlags("Waiter", "PosSellPrintBill", hrmOnly).Any);
    }

    [Fact]
    public void Tingee_bank_linking_needs_bank_account_edit()
    {
        foreach (var name in new[]
                 {
                     nameof(PosPaymentGatewayController.StoreTingeeLinkBank),
                     nameof(PosPaymentGatewayController.StoreTingeeConfirmVa),
                     nameof(PosPaymentGatewayController.StoreTingeeBankLinkSession),
                     nameof(PosPaymentGatewayController.StoreTingeeApplyVa),
                 })
        {
            var attr = typeof(PosPaymentGatewayController).GetMethod(name)!
                .GetCustomAttribute<RequireModulePermissionAttribute>()!;
            Assert.Equal("BankAccount", attr.Arguments![0]);
            Assert.Equal(ModulePermissionAction.Edit, attr.Arguments[1]);
        }
    }

    [Fact]
    public void Cashier_can_read_momo_config_but_not_change_receiving_accounts()
    {
        var c = typeof(PosPaymentGatewayController);
        var get = c.GetMethod(nameof(PosPaymentGatewayController.GetMomoConfig))!
            .GetCustomAttribute<RequireAnyModulePermissionAttribute>()!;
        Assert.Contains("PosSell", (string[])get.Arguments![0]);
        Assert.Equal(ModulePermissionAction.View, get.Arguments[1]);
        foreach (var name in new[]
                 {
                     nameof(PosPaymentGatewayController.SetMomoConfig),
                     nameof(PosPaymentGatewayController.SetTransferOrder),
                     nameof(PosPaymentGatewayController.UpsertSettings),
                 })
        {
            var put = c.GetMethod(name)!.GetCustomAttribute<RequireModulePermissionAttribute>()!;
            Assert.Equal("BankAccount", put.Arguments![0]);
            Assert.Equal(ModulePermissionAction.Edit, put.Arguments[1]);
        }
    }

    // ── Thanh toán ────────────────────────────────────────────────────────

    [Fact]
    public async Task Order_account_cannot_complete_sale_through_any_sales_api()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var p = await Fx.AddProductAsync(store, "Cà phê", PosProductType.Goods, 50, 10_000, 25_000);
        var perms = new Perms(Waiter);
        PosSalesController Ctl(ZKTecoDbContext db) =>
            WithPerms(new PosSalesController(db, null!, perms, null!, null!), store, "Waiter", perms);

        var lines = new List<PosSalesController.SaleLineDto> { new(p.Id, 1, null, 25_000, null) };
        await using (var db = Fx.NewDb())
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await Ctl(db).CreateSale(
                new PosSalesController.CreateSaleDto(lines, 0, 25_000, "Tiền mặt", null, null, null, Complete: true))));

        var draftId = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = draftId, StoreId = store, OrderNo = "TMP1", Status = PosSaleOrderStatus.Draft,
                SubTotal = 25_000, Total = 25_000,
            });
            await db.SaveChangesAsync();
        }
        await using (var db = Fx.NewDb())
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await Ctl(db).CompleteSale(draftId)));
        await using (var db = Fx.NewDb())
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await Ctl(db).UpdateSale(draftId,
                new PosSalesController.UpdateSaleDto(lines, 0, 25_000, "Tiền mặt", null, null, null, Complete: true))));

        await using (var db = Fx.NewDb())
        {
            Assert.Equal(PosSaleOrderStatus.Draft, (await db.PosSaleOrders.SingleAsync(o => o.Id == draftId)).Status);
            Assert.False(await db.PosSaleOrders.AnyAsync(o => o.StoreId == store && o.Status == PosSaleOrderStatus.Completed));
        }
    }

    // ── In tạm tính ───────────────────────────────────────────────────────

    async Task<(Guid Store, Guid Table, Guid Session)> TableAsync()
    {
        var store = await Fx.NewStoreAsync();
        var area = Guid.NewGuid();
        var table = Guid.NewGuid();
        var session = Guid.NewGuid();
        await using var db = Fx.NewDb();
        var s = await db.PosStoreSellSettings.AsTracking().FirstOrDefaultAsync(x => x.StoreId == store);
        if (s == null)
        {
            s = new PosStoreSellSettings { Id = Guid.NewGuid(), StoreId = store, IsActive = true };
            db.PosStoreSellSettings.Add(s);
        }
        s.AllowProvisionalBill = true;
        db.PosServiceAreas.Add(new PosServiceArea { Id = area, StoreId = store, Name = "Tầng 1" });
        db.PosServiceResources.Add(new PosServiceResource { Id = table, StoreId = store, AreaId = area, Code = "B1", Name = "Bàn 1" });
        db.PosResourceSessions.Add(new PosResourceSession
        {
            Id = session, StoreId = store, ResourceId = table, StartedAt = DateTime.UtcNow.AddMinutes(-20),
            Status = PosResourceSessionStatus.Open,
        });
        await db.SaveChangesAsync();
        return (store, table, session);
    }

    [Fact]
    public async Task Request_bill_needs_print_bill_permission()
    {
        if (NoDb) return;
        var (store, table, session) = await TableAsync();
        var noPrint = new Perms(Waiter);
        await using (var db = Fx.NewDb())
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await WithPerms(
                new PosSellIndustryController(db, null!, null!, noPrint), store, "Waiter", noPrint).RequestBill(session)));
        await using (var db = Fx.NewDb())
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await WithPerms(
                new PosSellIndustryController(db, null!, null!, noPrint), store, "Waiter", noPrint).RequestBillByResource(table)));
        await using (var db = Fx.NewDb())
            Assert.False((await db.PosResourceSessions.SingleAsync(s => s.Id == session)).BillRequested);

        // Bỏ đánh dấu tạm tính (requested=false) không cần quyền in.
        await using (var db = Fx.NewDb())
            Assert.NotNull(Data(await WithPerms(
                new PosSellIndustryController(db, null!, null!, noPrint), store, "Waiter", noPrint)
                .RequestBill(session, requested: false)));

        var canPrint = new Perms([.. Waiter, ("PosSellPrintBill", ModulePermissionAction.Approve)]);
        await using (var db = Fx.NewDb())
            Assert.NotNull(Data(await WithPerms(
                new PosSellIndustryController(db, null!, null!, canPrint), store, "Waiter", canPrint).RequestBill(session)));
        await using (var db = Fx.NewDb())
            Assert.True((await db.PosResourceSessions.SingleAsync(s => s.Id == session)).BillRequested);
    }

    // ── Cọc đặt bàn ───────────────────────────────────────────────────────

    [Fact]
    public async Task Order_account_cannot_take_or_refund_reservation_deposit()
    {
        if (NoDb) return;
        var (store, table, _) = await TableAsync();
        var booked = Guid.NewGuid();
        var held = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosResourceReservations.Add(new PosResourceReservation
            {
                Id = booked, StoreId = store, ResourceId = table, CustomerName = "Khách A",
                ReservedAt = DateTime.UtcNow.AddHours(3), Status = PosResourceReservationStatus.Booked,
            });
            db.PosResourceReservations.Add(new PosResourceReservation
            {
                Id = held, StoreId = store, ResourceId = table, CustomerName = "Khách B",
                ReservedAt = DateTime.UtcNow.AddHours(5), Status = PosResourceReservationStatus.Booked,
                DepositAmount = 200_000, DepositPaid = 200_000, DepositStatus = PosReservationDepositStatus.Held,
            });
            await db.SaveChangesAsync();
        }
        // Order theo mẫu: Bán hàng + Đặt bàn Xem / Thêm / Sửa, không Duyệt.
        var waiter = new Perms([.. Waiter, ("PosBooking", ModulePermissionAction.View),
            ("PosBooking", ModulePermissionAction.Create), ("PosBooking", ModulePermissionAction.Edit)]);
        PosSellIndustryController W(ZKTecoDbContext db) =>
            WithPerms(new PosSellIndustryController(db, null!, null!, waiter), store, "Waiter", waiter);

        await using (var db = Fx.NewDb())
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await W(db).CollectDeposit(booked,
                new PosSellIndustryController.CollectDepositDto(100_000))));
        await using (var db = Fx.NewDb())
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await W(db).CreateReservation(
                new PosSellIndustryController.CreateReservationDto(table, "Khách C",
                    ReservedUntil: DateTime.UtcNow.AddHours(8), DepositPaid: 50_000))));
        await using (var db = Fx.NewDb())
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await W(db).CancelReservation(held,
                new PosSellIndustryController.CancelReservationDto(RefundDeposit: true))));
        await using (var db = Fx.NewDb())
        {
            Assert.Equal(0, (await db.PosResourceReservations.SingleAsync(r => r.Id == booked)).DepositPaid);
            var h = await db.PosResourceReservations.SingleAsync(r => r.Id == held);
            Assert.Equal(PosReservationDepositStatus.Held, h.DepositStatus);
            Assert.Equal(PosResourceReservationStatus.Booked, h.Status);
            Assert.Equal(2, await db.PosResourceReservations.CountAsync(r => r.StoreId == store));
        }

        // Đặt bàn · Duyệt (lễ tân được chủ cấp) → thu cọc được.
        var desk = new Perms([.. Waiter, ("PosBooking", ModulePermissionAction.Create),
            ("PosBooking", ModulePermissionAction.Approve)]);
        await using (var db = Fx.NewDb())
            Assert.NotNull(Data(await WithPerms(new PosSellIndustryController(db, null!, null!, desk), store, "Waiter", desk)
                .CollectDeposit(booked, new PosSellIndustryController.CollectDepositDto(100_000))));
        await using (var db = Fx.NewDb())
            Assert.Equal(100_000, (await db.PosResourceReservations.SingleAsync(r => r.Id == booked)).DepositPaid);
    }

    // ── Đơn online ────────────────────────────────────────────────────────

    async Task<(Guid Store, Guid Order)> OnlineOrderAsync(PosSaleOrderStatus status)
    {
        var store = await Fx.NewStoreAsync();
        var id = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.PosSaleOrders.Add(new PosSaleOrder
        {
            Id = id, StoreId = store, OrderNo = "OL-" + id.ToString("N")[..6], Status = status,
            SubTotal = 120_000, Total = 120_000, PaidAmount = status == PosSaleOrderStatus.Completed ? 120_000 : 0,
            SalesChannel = QrOnlineOrderStatuses.Channel, DeliveryStatus = QrOnlineOrderStatuses.Shipping,
        });
        await db.SaveChangesAsync();
        return (store, id);
    }

    static PosQrTableOrderController Online(ZKTecoDbContext db, Guid store, IModulePermissionService perms) =>
        WithPerms(new PosQrTableOrderController(db, null!, null!, null!, null!, null!, null!, null!, null!, null!, null!),
            store, "Cashier", perms);

    [Fact]
    public async Task Online_delivered_needs_qr_order_approve()
    {
        if (NoDb) return;
        var (store, id) = await OnlineOrderAsync(PosSaleOrderStatus.Draft);
        var editOnly = new Perms(("PosQrOrder", ModulePermissionAction.View), ("PosQrOrder", ModulePermissionAction.Edit));
        await using (var db = Fx.NewDb())
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await Online(db, store, editOnly).SetOnlineOrderStatus(
                id, new PosQrTableOrderController.QrOnlineStatusDto { Status = QrOnlineOrderStatuses.Delivered })));
        await using (var db = Fx.NewDb())
        {
            var o = await db.PosSaleOrders.SingleAsync(x => x.Id == id);
            Assert.Equal(PosSaleOrderStatus.Draft, o.Status);
            Assert.Equal(QrOnlineOrderStatuses.Shipping, o.DeliveryStatus);
        }
    }

    [Fact]
    public async Task Online_cancel_of_paid_order_needs_cancel_paid()
    {
        if (NoDb) return;
        var (store, id) = await OnlineOrderAsync(PosSaleOrderStatus.Completed);
        var qrManage = new Perms(("PosQrOrder", ModulePermissionAction.View), ("PosQrOrder", ModulePermissionAction.Edit),
            ("PosQrOrder", ModulePermissionAction.Approve));
        await using (var db = Fx.NewDb())
            Assert.Equal(StatusCodes.Status403Forbidden, Status(await Online(db, store, qrManage).SetOnlineOrderStatus(
                id, new PosQrTableOrderController.QrOnlineStatusDto { Status = QrOnlineOrderStatuses.Cancelled })));
        await using (var db = Fx.NewDb())
            Assert.Equal(PosSaleOrderStatus.Completed, (await db.PosSaleOrders.SingleAsync(x => x.Id == id)).Status);
    }
}
