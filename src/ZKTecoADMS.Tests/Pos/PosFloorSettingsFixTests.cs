using System.Reflection;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Thiết lập bán hàng / sơ đồ bàn: quyền dựng sơ đồ thuộc «Thiết lập SBOX»; SP tính giờ mặc định đã xóa không chặn
/// lưu; sửa bàn không mất SP tính giờ; xóa bàn / đổi ngành bị chặn khi còn đơn tạm / lịch đặt; bàn theo chi nhánh;
/// bắt buộc lý do hủy / trả ở máy chủ; mã duyệt gắn phiên bàn; mã xem màn phụ đúng cửa hàng.
/// </summary>
[Collection("pos-pg")]
public class PosFloorSettingsFixTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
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

    static readonly Perms Owner = new(
        ("PosSell", ModulePermissionAction.View), ("PosSell", ModulePermissionAction.Edit),
        ("SettingsHub", ModulePermissionAction.View), ("SettingsHub", ModulePermissionAction.Edit));

    static readonly IDataProtectionProvider Protection = new EphemeralDataProtectionProvider();

    static PosSellIndustryController Ctl(ZKTecoDbContext db, Guid store, IBranchContext? branch = null,
        IMemoryCache? cache = null, string role = "Admin")
    {
        var c = PosPgFixture.As(new PosSellIndustryController(db, null!, null!, Owner), store, role);
        var sc = new ServiceCollection();
        sc.AddSingleton<IModulePermissionService>(Owner);
        sc.AddSingleton(Protection);
        if (branch != null) sc.AddSingleton(branch);
        if (cache != null) sc.AddSingleton(cache);
        c.HttpContext.RequestServices = sc.BuildServiceProvider();
        return c;
    }

    static int? Status<T>(ActionResult<T> r) => (r.Result as ObjectResult)?.StatusCode;

    async Task<Guid> StoreAsync(Action<PosStoreSellSettings>? configure = null)
    {
        var store = await Fx.NewStoreAsync();
        await using var db = Fx.NewDb();
        var s = PosServiceBillingHelper.CreateDefault(store, "test@sbox.vn");
        s.SellProfile = PosSellProfile.Restaurant;
        s.EnableResources = true;
        s.ShowFloorPlan = true;
        configure?.Invoke(s);
        db.PosStoreSellSettings.Add(s);
        await db.SaveChangesAsync();
        return store;
    }

    async Task<(Guid Area, Guid Table)> TableAsync(Guid store, Guid? branchId = null, string code = "B1",
        Guid? serviceProductId = null)
    {
        await using var db = Fx.NewDb();
        var area = await db.PosServiceAreas.AsNoTracking().Where(a => a.StoreId == store).Select(a => (Guid?)a.Id)
            .FirstOrDefaultAsync();
        if (area == null)
        {
            area = Guid.NewGuid();
            db.PosServiceAreas.Add(new PosServiceArea { Id = area.Value, StoreId = store, Name = "Tầng 1", IsActive = true });
        }
        var table = Guid.NewGuid();
        db.PosServiceResources.Add(new PosServiceResource
        {
            Id = table, StoreId = store, AreaId = area.Value, Code = code, Name = "Bàn " + code, IsActive = true,
            BranchId = branchId, DefaultServiceProductId = serviceProductId,
        });
        await db.SaveChangesAsync();
        return (area.Value, table);
    }

    async Task AddDraftOnTableAsync(Guid store, Guid table)
    {
        var product = await Fx.AddProductAsync(store, "Lẩu", PosProductType.Goods, 10, 50_000, 100_000);
        await using var db = Fx.NewDb();
        var order = Guid.NewGuid();
        db.PosSaleOrders.Add(new PosSaleOrder
        {
            Id = order, StoreId = store, OrderNo = "D-" + order.ToString("N")[..6], Status = PosSaleOrderStatus.Draft,
            SubTotal = 100_000, Total = 100_000, ServiceResourceId = table,
            Lines = [new PosSaleOrderLine
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = product.Id, ProductName = "Lẩu", Qty = 1,
                UnitPrice = 100_000, LineTotal = 100_000,
            }],
        });
        await db.SaveChangesAsync();
    }

    async Task AddBookingAsync(Guid store, Guid table)
    {
        await using var db = Fx.NewDb();
        db.PosResourceReservations.Add(new PosResourceReservation
        {
            Id = Guid.NewGuid(), StoreId = store, ResourceId = table, CustomerName = "Khách đặt",
            ReservedAt = DateTime.UtcNow.AddHours(3), Status = PosResourceReservationStatus.Booked, IsActive = true,
        });
        await db.SaveChangesAsync();
    }

    // ── 1, 13. Quyền ───────────────────────────────────────────────────────

    static RequireModulePermissionAttribute[] Required(Type t, string method) =>
        [.. t.GetMethod(method)!.GetCustomAttributes<RequireModulePermissionAttribute>()];

    static bool Needs(Type t, string method, string module, ModulePermissionAction action) =>
        Required(t, method).Any(a => (string)a.Arguments![0] == module && (ModulePermissionAction)a.Arguments[1] == action);

    [Theory]
    [InlineData(nameof(PosSellIndustryController.CreateArea))]
    [InlineData(nameof(PosSellIndustryController.SortAreas))]
    [InlineData(nameof(PosSellIndustryController.UpdateArea))]
    [InlineData(nameof(PosSellIndustryController.DeleteArea))]
    [InlineData(nameof(PosSellIndustryController.CreateResource))]
    [InlineData(nameof(PosSellIndustryController.UpdateResource))]
    [InlineData(nameof(PosSellIndustryController.DeleteResource))]
    [InlineData(nameof(PosSellIndustryController.SaveLayout))]
    [InlineData(nameof(PosSellIndustryController.GetBidaLight))]
    [InlineData(nameof(PosSellIndustryController.SaveBidaLight))]
    public void Floor_setup_needs_settings_hub_edit_not_cashier_pos_sell(string method)
    {
        var t = typeof(PosSellIndustryController);
        Assert.True(Needs(t, method, "SettingsHub", ModulePermissionAction.Edit), method);
        // Thu ngân / phục vụ có PosSell Sửa → không còn đủ để dựng sơ đồ / lấy khóa đèn bi-a.
        Assert.False(Needs(t, method, "PosSell", ModulePermissionAction.Edit), method);
    }

    [Theory]
    [InlineData(nameof(PosSellIndustryController.DeleteArea))]
    [InlineData(nameof(PosSellIndustryController.DeleteResource))]
    public void Deleting_floor_items_needs_delete_permission(string method)
    {
        var any = typeof(PosSellIndustryController).GetMethod(method)!
            .GetCustomAttributes<RequireAnyModulePermissionAttribute>().Single();
        Assert.Equal(ModulePermissionAction.Delete, (ModulePermissionAction)any.Arguments![1]);
        Assert.Contains("SettingsHub", (string[])any.Arguments[0]);
    }

    [Fact]
    public void Saving_customer_tiers_needs_settings_hub_edit()
    {
        var t = typeof(PosCustomersController);
        Assert.True(Needs(t, nameof(PosCustomersController.SaveTiers), "SettingsHub", ModulePermissionAction.Edit));
        Assert.Empty(t.GetMethod(nameof(PosCustomersController.SaveTiers))!
            .GetCustomAttributes<RequireAnyModulePermissionAttribute>());
    }

    // ── 3. SP tính giờ mặc định đã xóa ───────────────────────────────────────

    [Fact]
    public async Task Deleted_default_hourly_product_does_not_block_saving_other_settings()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var hourly = await Fx.AddProductAsync(store, "Giờ bàn", PosProductType.Service, 0, 0, 60_000,
            p => p.ServiceBillingMode = PosServiceBillingMode.PerHour);
        await using (var db = Fx.NewDb())
        {
            var s = PosServiceBillingHelper.CreateDefault(store, "test@sbox.vn");
            s.SellProfile = PosSellProfile.RoomHourly;
            s.EnableResources = true;
            s.EnableHourlyBilling = true;
            s.DefaultHourlyProductId = hourly.Id;
            db.PosStoreSellSettings.Add(s);
            await db.SaveChangesAsync();
            await db.PosProducts.Where(p => p.Id == hourly.Id)
                .ExecuteUpdateAsync(x => x.SetProperty(p => p.Deleted, DateTime.UtcNow));
        }

        // Máy gửi lại id cũ kèm cờ (như trước) — không còn 400, id cũ được bỏ.
        await using (var db = Fx.NewDb())
        {
            var r = await Ctl(db, store).SaveSellSettings(new PosSellIndustryController.SellSettingsSaveDto(
                SellProfile: "RoomHourly", ApplyProfileDefaults: false, DefaultHourlyProductId: hourly.Id,
                SetDefaultHourlyProductId: true, ExtraJson: """{"customerDisplay":{"viewerCode":"abcd1234"}}"""));
            Assert.Null(Error(r));
        }
        await using (var db = Fx.NewDb())
            Assert.Null((await db.PosStoreSellSettings.SingleAsync(x => x.StoreId == store)).DefaultHourlyProductId);

        // Chọn SP mới không hợp lệ vẫn bị chặn.
        var goods = await Fx.AddProductAsync(store, "Nước", PosProductType.Goods, 1, 1, 1);
        await using (var db = Fx.NewDb())
            Assert.Equal(400, Status(await Ctl(db, store).SaveSellSettings(new PosSellIndustryController.SellSettingsSaveDto(
                SellProfile: "RoomHourly", ApplyProfileDefaults: false, DefaultHourlyProductId: goods.Id,
                SetDefaultHourlyProductId: true))));
    }

    [Fact]
    public async Task Deleting_or_retyping_product_clears_store_default()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var hourly = await Fx.AddProductAsync(store, "Giờ bàn", PosProductType.Service, 0, 0, 60_000,
            p => p.ServiceBillingMode = PosServiceBillingMode.PerHour);
        await using (var db = Fx.NewDb())
        {
            var s = PosServiceBillingHelper.CreateDefault(store, "test@sbox.vn");
            s.DefaultHourlyProductId = hourly.Id;
            db.PosStoreSellSettings.Add(s);
            await db.SaveChangesAsync();
            // Còn hợp lệ → giữ.
            Assert.Equal(0, await PosDefaultHourlyProductCleanup.ClearIfInvalidAsync(db, store, hourly.Id));
            await db.PosProducts.Where(p => p.Id == hourly.Id)
                .ExecuteUpdateAsync(x => x.SetProperty(p => p.ServiceBillingMode, PosServiceBillingMode.Flat));
            Assert.Equal(1, await PosDefaultHourlyProductCleanup.ClearIfInvalidAsync(db, store, hourly.Id));
        }
        await using (var db = Fx.NewDb())
            Assert.Null((await db.PosStoreSellSettings.SingleAsync(x => x.StoreId == store)).DefaultHourlyProductId);
    }

    // ── 4. Sửa bàn giữ SP tính giờ ───────────────────────────────────────────

    [Fact]
    public async Task Editing_table_without_product_field_keeps_its_hourly_product()
    {
        if (NoDb) return;
        var store = await StoreAsync();
        var hourly = await Fx.AddProductAsync(store, "Giờ VIP", PosProductType.Service, 0, 0, 90_000,
            p => p.ServiceBillingMode = PosServiceBillingMode.PerHour);
        var (area, table) = await TableAsync(store, serviceProductId: hourly.Id);

        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Ctl(db, store).UpdateResource(table,
                new PosSellIndustryController.ResourceSaveDto { AreaId = area, Code = "B1", Name = "Bàn VIP" })));
        await using (var db = Fx.NewDb())
            Assert.Equal(hourly.Id, (await db.PosServiceResources.SingleAsync(r => r.Id == table)).DefaultServiceProductId);

        // SP của bàn đã ngừng tính giờ: gửi lại đúng id đó vẫn sửa được tên.
        await using (var db = Fx.NewDb())
            await db.PosProducts.Where(p => p.Id == hourly.Id)
                .ExecuteUpdateAsync(x => x.SetProperty(p => p.ServiceBillingMode, PosServiceBillingMode.Flat));
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Ctl(db, store).UpdateResource(table, new PosSellIndustryController.ResourceSaveDto
            {
                AreaId = area, Code = "B1", Name = "Bàn VIP 2", DefaultServiceProductId = hourly.Id,
            })));

        // Gửi null rõ ràng → bỏ SP.
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Ctl(db, store).UpdateResource(table, new PosSellIndustryController.ResourceSaveDto
            {
                AreaId = area, Code = "B1", Name = "Bàn VIP 2", DefaultServiceProductId = null,
            })));
        await using (var db = Fx.NewDb())
            Assert.Null((await db.PosServiceResources.SingleAsync(r => r.Id == table)).DefaultServiceProductId);
    }

    // ── 10. Xóa bàn / nhóm khi còn đơn tạm / lịch đặt ───────────────────────

    [Fact]
    public async Task Table_with_unpaid_draft_or_booking_cannot_be_deleted()
    {
        if (NoDb) return;
        var store = await StoreAsync();
        var (area, withDraft) = await TableAsync(store, code: "B1");
        var (_, withBooking) = await TableAsync(store, code: "B2");
        var (_, free) = await TableAsync(store, code: "B3");
        await AddDraftOnTableAsync(store, withDraft);
        await AddBookingAsync(store, withBooking);

        await using (var db = Fx.NewDb())
            Assert.Contains("đơn chưa thanh toán", Error(await Ctl(db, store).DeleteResource(withDraft)));
        await using (var db = Fx.NewDb())
            Assert.Contains("lịch đặt", Error(await Ctl(db, store).DeleteResource(withBooking)));
        await using (var db = Fx.NewDb())
            Assert.Contains("Nhóm còn bàn", Error(await Ctl(db, store).DeleteArea(area)));
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Ctl(db, store).DeleteResource(free)));
        await using (var db = Fx.NewDb())
        {
            Assert.Null((await db.PosServiceResources.SingleAsync(r => r.Id == withDraft)).Deleted);
            Assert.NotNull((await db.PosServiceResources.IgnoreQueryFilters().SingleAsync(r => r.Id == free && r.StoreId == store)).Deleted);
        }
    }

    // ── 16. Đổi ngành khi còn đơn tạm / lịch đặt ─────────────────────────────

    [Fact]
    public async Task Switching_to_retail_is_blocked_by_unpaid_table_draft_and_bookings()
    {
        if (NoDb) return;
        var store = await StoreAsync();
        var (_, table) = await TableAsync(store);
        await AddDraftOnTableAsync(store, table);

        await using (var db = Fx.NewDb())
        {
            var r = await Ctl(db, store).SaveSellSettings(new PosSellIndustryController.SellSettingsSaveDto(
                SellProfile: "Retail", EnableResources: false, ShowFloorPlan: false));
            Assert.Contains("đơn chưa thanh toán trên bàn", Error(r));
        }
        await using (var db = Fx.NewDb())
        {
            var s = await db.PosStoreSellSettings.SingleAsync(x => x.StoreId == store);
            Assert.Equal(PosSellProfile.Restaurant, s.SellProfile);
            Assert.True(s.EnableResources);
        }

        var booked = await StoreAsync();
        var (_, t2) = await TableAsync(booked);
        await AddBookingAsync(booked, t2);
        await using (var db = Fx.NewDb())
            Assert.Contains("lịch đặt bàn", Error(await Ctl(db, booked).SaveSellSettings(
                new PosSellIndustryController.SellSettingsSaveDto(SellProfile: "Retail", EnableResources: false))));

        // Không còn gì trên bàn → đổi được.
        var empty = await StoreAsync();
        await TableAsync(empty);
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Ctl(db, empty).SaveSellSettings(
                new PosSellIndustryController.SellSettingsSaveDto(SellProfile: "Retail", EnableResources: false))));
    }

    [Fact]
    public async Task Turning_off_kitchen_or_changing_hourly_with_open_draft_is_blocked()
    {
        if (NoDb) return;
        var store = await StoreAsync();
        var (_, table) = await TableAsync(store);
        await AddDraftOnTableAsync(store, table);
        // Nhà hàng → thuê phòng theo giờ (vẫn dùng bàn, đổi tính giờ + tắt báo chế biến).
        await using var db = Fx.NewDb();
        var r = await Ctl(db, store).SaveSellSettings(new PosSellIndustryController.SellSettingsSaveDto(
            SellProfile: "RoomHourly", EnableResources: true, EnableHourlyBilling: true));
        Assert.Contains("bàn/phiên đang mở", Error(r));
    }

    // ── 11. Bàn theo chi nhánh ───────────────────────────────────────────────

    [Fact]
    public async Task Branch_user_sees_own_and_shared_tables_and_creates_in_own_branch()
    {
        if (NoDb) return;
        var store = await StoreAsync();
        var a = Guid.NewGuid();
        var b = Guid.NewGuid();
        var (area, inA) = await TableAsync(store, a, "A1");
        var (_, inB) = await TableAsync(store, b, "B1");
        var (_, shared) = await TableAsync(store, null, "C1");
        var branchA = new BranchContext { StoreUsesBranches = true, CurrentBranchId = a, AllowedBranchIds = [a] };

        await using (var db = Fx.NewDb())
        {
            var ids = Data(await Ctl(db, store, branchA).GetResources(heal: false)).Select(r => r.Id).ToList();
            Assert.Contains(inA, ids);
            Assert.Contains(shared, ids);
            Assert.DoesNotContain(inB, ids);
        }
        // Chủ xem «tất cả» → thấy hết.
        await using (var db = Fx.NewDb())
        {
            var all = new BranchContext { StoreUsesBranches = true, AllowedBranchIds = null };
            Assert.Equal(3, Data(await Ctl(db, store, all).GetResources(heal: false)).Count);
        }
        // Chủ chọn rõ chi nhánh B → chỉ B + dùng chung.
        await using (var db = Fx.NewDb())
        {
            var pickB = new BranchContext { StoreUsesBranches = true, AllowedBranchIds = null, FilterBranchId = b };
            var ids = Data(await Ctl(db, store, pickB).GetResources(heal: false)).Select(r => r.Id).ToList();
            Assert.Contains(inB, ids);
            Assert.DoesNotContain(inA, ids);
        }

        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Ctl(db, store, branchA).CreateResource(
                new PosSellIndustryController.ResourceSaveDto { AreaId = area, Code = "A2", Name = "Bàn A2" })));
        await using (var db = Fx.NewDb())
            Assert.Equal(a, (await db.PosServiceResources.SingleAsync(r => r.StoreId == store && r.Code == "A2")).BranchId);
    }

    [Fact]
    public void New_table_branch_follows_selected_or_restricted_branch()
    {
        var a = Guid.NewGuid();
        Assert.Null(PosSellIndustryController.NewResourceBranchId(null));
        Assert.Null(PosSellIndustryController.NewResourceBranchId(new BranchContext { StoreUsesBranches = false, CurrentBranchId = a }));
        Assert.Null(PosSellIndustryController.NewResourceBranchId(new BranchContext { StoreUsesBranches = true, CurrentBranchId = a }));
        Assert.Equal(a, PosSellIndustryController.NewResourceBranchId(
            new BranchContext { StoreUsesBranches = true, CurrentBranchId = a, AllowedBranchIds = [a] }));
        Assert.Equal(a, PosSellIndustryController.NewResourceBranchId(
            new BranchContext { StoreUsesBranches = true, FilterBranchId = a }));
    }

    // ── 8. Bắt buộc lý do hủy / trả ở máy chủ ───────────────────────────────

    const string ReasonOn = """{"cancelReturnReason":{"enabled":true,"reasons":["Khách đổi ý"]}}""";

    [Fact]
    public void Reason_policy_reads_setting()
    {
        Assert.True(PosCancelReasonPolicy.IsEnabled(ReasonOn));
        Assert.True(PosCancelReasonPolicy.IsEnabled("""{"CancelReturnReason":{"Enabled":true}}"""));
        Assert.False(PosCancelReasonPolicy.IsEnabled("""{"cancelReturnReason":{"enabled":false}}"""));
        Assert.False(PosCancelReasonPolicy.IsEnabled(null));
        Assert.False(PosCancelReasonPolicy.IsEnabled("x{"));
    }

    [Fact]
    public async Task Cancel_and_return_without_reason_are_rejected_when_store_requires_it()
    {
        if (NoDb) return;
        var store = await StoreAsync(s => s.ExtraJson = ReasonOn);
        var p = await Fx.AddProductAsync(store, "Bia", PosProductType.Goods, 50, 10_000, 20_000);
        var sale = await SellAsync(store, (p.Id, 2, 20_000, null));

        var noReasonReturn = await ReturnAsync(store, sale.Id, (p.Id, 1));
        Assert.StartsWith(PosCancelReasonPolicy.RequiredPrefix, Error(noReasonReturn));
        await using (var db = Fx.NewDb())
            Assert.StartsWith(PosCancelReasonPolicy.RequiredPrefix,
                Error(await Sales(db, store).CancelSale(sale.Id, new PosSalesController.CancelSaleDto())));
        Assert.Equal(PosSaleOrderStatus.Completed, (await OrderAsync(sale.Id)).Status);

        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Sales(db, store).CancelSale(sale.Id, new PosSalesController.CancelSaleDto("Khách đổi ý"))));

        // Cửa hàng không bật → như cũ.
        var free = await StoreAsync();
        var p2 = await Fx.AddProductAsync(free, "Bia", PosProductType.Goods, 50, 10_000, 20_000);
        var sale2 = await SellAsync(free, (p2.Id, 2, 20_000, null));
        Assert.Null(Error(await ReturnAsync(free, sale2.Id, (p2.Id, 1))));
    }

    [Fact]
    public async Task Kitchen_void_without_reason_is_rejected_but_offline_replay_is_recorded()
    {
        if (NoDb) return;
        var store = await StoreAsync(s => s.ExtraJson = ReasonOn);
        var line = new PosSellIndustryController.KitchenVoidLineDto(null, "Lẩu", 1);
        await using (var db = Fx.NewDb())
            Assert.StartsWith(PosCancelReasonPolicy.RequiredPrefix, Error(await Ctl(db, store, role: "Cashier")
                .CreateKitchenVoids(new PosSellIndustryController.KitchenVoidBatchDto([line], ResourceName: "Bàn 1"))));
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Ctl(db, store, role: "Cashier").CreateKitchenVoids(
                new PosSellIndustryController.KitchenVoidBatchDto([line], ResourceName: "Bàn 1", Replay: true))));
        await using (var db = Fx.NewDb())
        {
            var audit = await db.PosCancelReturnAudits.SingleAsync(a => a.StoreId == store);
            Assert.Equal(PosCancelReasonPolicy.MissingReasonPlaceholder, audit.Reason);
        }
    }

    // ── 9. Mã duyệt gắn phiên bàn ───────────────────────────────────────────

    [Fact]
    public void Approval_token_bound_to_session_only_works_for_that_table()
    {
        var sp = new ServiceCollection().AddSingleton(Protection).BuildServiceProvider();
        var store = Guid.NewGuid();
        var s1 = Guid.NewGuid();
        var bound = PosAfterBillApproval.Issue(sp, store, "chu@q.vn", s1);
        Assert.Equal("chu@q.vn", PosAfterBillApproval.Validate(sp, store, bound, s1));
        // Dùng lại được nhiều lần cho cùng bàn (hủy vài món rồi thu).
        Assert.Equal("chu@q.vn", PosAfterBillApproval.Validate(sp, store, bound, s1));
        Assert.Null(PosAfterBillApproval.Validate(sp, store, bound, Guid.NewGuid()));
        Assert.Null(PosAfterBillApproval.Validate(sp, store, bound, null));
        Assert.Null(PosAfterBillApproval.Validate(sp, Guid.NewGuid(), bound, s1));

        // App cũ không gửi phiên → mã dùng chung như trước.
        var legacy = PosAfterBillApproval.Issue(sp, store, "chu@q.vn");
        Assert.Equal("chu@q.vn", PosAfterBillApproval.Validate(sp, store, legacy, Guid.NewGuid()));
        Assert.Equal("chu@q.vn", PosAfterBillApproval.Validate(sp, store, legacy));
    }

    // ── 12. Mã xem màn phụ ───────────────────────────────────────────────────

    [Fact]
    public async Task Customer_display_code_must_match_store_and_not_belong_to_another_store()
    {
        if (NoDb) return;
        var code = "cd" + Guid.NewGuid().ToString("N")[..10];
        var store = await StoreAsync(s => s.ExtraJson = "{\"customerDisplay\":{\"viewerCode\":\"" + code + "\"}}");
        var cache = new MemoryCache(new MemoryCacheOptions { SizeLimit = 100 });
        const string state = """{"lines":[]}""";

        await using (var db = Fx.NewDb())
            Assert.Equal(403, Status(await Ctl(db, store, cache: cache).PutCustomerDisplayState(
                new PosSellIndustryController.CustomerDisplayStateDto(state, "khac" + code), null)));
        await using (var db = Fx.NewDb())
            Assert.Null(Error(await Ctl(db, store, cache: cache).PutCustomerDisplayState(
                new PosSellIndustryController.CustomerDisplayStateDto(state, code.ToUpperInvariant()), null)));

        // Cửa hàng khác (chưa lưu mã) không chiếm được mã đang của cửa hàng này.
        var other = await StoreAsync();
        await using (var db = Fx.NewDb())
            Assert.Equal(403, Status(await Ctl(db, other, cache: cache).PutCustomerDisplayState(
                new PosSellIndustryController.CustomerDisplayStateDto(state, code), null)));
    }

    [Fact]
    public void Viewer_code_is_read_case_insensitively()
    {
        Assert.Equal("abcd12", PosSellIndustryController.ReadViewerCode("""{"CustomerDisplay":{"ViewerCode":" abcd12 "}}"""));
        Assert.Null(PosSellIndustryController.ReadViewerCode("""{"customerDisplay":{"viewerCode":"ab"}}"""));
        Assert.Null(PosSellIndustryController.ReadViewerCode("x{"));
        Assert.Null(PosSellIndustryController.ReadViewerCode(null));
    }
}
