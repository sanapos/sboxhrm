using System.Data.Common;
using System.Security.Claims;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Mở bàn đang dùng bằng một lượt gọi: lệnh giành quyền sửa trả kèm đơn vừa đọc lại.</summary>
[Collection("pos-pg")]
public class PosOpenTableOnceTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    record Shop(Guid Store, Guid Hq, Guid B, Guid Table, Guid Product, Guid Order);

    async Task<Shop> ShopAsync(bool multiDeviceLock = true)
    {
        var store = await Fx.NewStoreAsync();
        Guid hq = Guid.NewGuid(), b = Guid.NewGuid(), area = Guid.NewGuid(), table = Guid.NewGuid();
        var product = (await Fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 50, 5000, 20000)).Id;
        await using (var db = Fx.NewDb())
        {
            db.Branches.AddRange(
                new Branch { Id = hq, StoreId = store, Code = "HQ", Name = "Trụ sở", IsHeadquarter = true, IsActive = true },
                new Branch { Id = b, StoreId = store, Code = "B", Name = "Chi nhánh B", IsActive = true });
            db.PosServiceAreas.Add(new PosServiceArea { Id = area, StoreId = store, Name = "Tầng 1", IsActive = true });
            db.PosServiceResources.Add(new PosServiceResource
                { Id = table, StoreId = store, AreaId = area, Code = "B1", Name = "Bàn 1", IsActive = true });
            db.PosStoreSellSettings.Add(new PosStoreSellSettings
                { Id = Guid.NewGuid(), StoreId = store, IsActive = true, EnableMultiDeviceDraftLock = multiDeviceLock });
            await db.SaveChangesAsync();
        }
        await using var db2 = Fx.NewDb();
        var order = Data(await Sales(db2, store).CreateSale(new PosSalesController.CreateSaleDto(
            [new PosSalesController.SaleLineDto(product, 2, null, 20000, null, LineNote: "ít đá")], 0, 0, "Tiền mặt",
            null, null, null, Complete: false, ServiceResourceId: table))).Id;
        await ReleaseAsync(order); // máy tạo đơn đã về sơ đồ
        return new Shop(store, hq, b, table, product, order);
    }

    async Task ReleaseAsync(Guid order)
    {
        await using var db = Fx.NewDb();
        await db.PosSaleOrders.Where(o => o.Id == order).ExecuteUpdateAsync(x => x
            .SetProperty(o => o.LockedByUserId, (Guid?)null).SetProperty(o => o.LockedByDeviceId, (string?)null)
            .SetProperty(o => o.LockExpiresAt, (DateTime?)null));
    }

    async Task<ActionResult<AppResponse<PosSalesController.DraftLockStateDto>>> LockAsync(
        Shop s, string device, bool force = false, bool withOrder = true, IBranchContext? branch = null, IInterceptor? spy = null)
    {
        var opt = new DbContextOptionsBuilder<ZKTecoDbContext>().UseNpgsql(Fx.ConnectionString!)
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking);
        if (spy != null) opt.AddInterceptors(spy);
        await using var db = new ZKTecoDbContext(opt.Options);
        var c = Sales(db, s.Store);
        if (branch != null)
            c.HttpContext.RequestServices = new ServiceCollection().AddSingleton(branch).BuildServiceProvider();
        return await c.LockDraft(s.Order, new PosSalesController.DraftLockRequestDto(device, "Máy " + device, force, withOrder));
    }

    async Task<PosSalesController.SaleOrderDto> GetAsync(Shop s, string device)
    {
        await using var db = Fx.NewDb();
        return Data(await Sales(db, s.Store).GetSale(s.Order, device, "Máy " + device));
    }

    static string Json(object? o) => JsonSerializer.Serialize(o);

    [Fact]
    public async Task Gianh_quyen_tra_kem_don_giong_het_lenh_tai_don()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var state = Data(await LockAsync(s, "A", force: true));
        Assert.True(state.IsLockedByMe);
        Assert.NotNull(state.Order);
        Assert.Equal("ít đá", Assert.Single(state.Order!.Lines).LineNote);
        Assert.Equal("Bàn 1", state.Order.ServiceResourceName);
        Assert.Equal("Tầng 1", state.Order.ServiceAreaName);
        Assert.True(state.Order.IsLocked && state.Order.IsLockedByMe);
        Assert.Equal(Json(await GetAsync(s, "A")), Json(state.Order));
    }

    [Fact]
    public async Task May_ban_ban_cu_khong_hoi_thi_phan_hoi_khong_doi()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var state = Data(await LockAsync(s, "A", withOrder: false));
        Assert.Null(state.Order);
        Assert.DoesNotContain("\"Order\"", Json(state));
    }

    [Fact]
    public async Task May_khac_dang_giu_thi_tu_choi_nhung_van_kem_don_de_xem()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        Data(await LockAsync(s, "A"));
        foreach (var force in new[] { false, true })
        {
            var r = await LockAsync(s, "B", force);
            var conflict = Assert.IsType<ConflictObjectResult>(r.Result);
            var state = ((AppResponse<PosSalesController.DraftLockStateDto>)conflict.Value!).Data!;
            Assert.False(state.IsLockedByMe);
            Assert.Equal("A", state.LockedByDeviceId);
            Assert.Equal(2, Assert.Single(state.Order!.Lines).Qty);
        }
        Assert.Equal("A", (await OrderAsync(s.Order)).LockedByDeviceId);
    }

    /// <summary>Tài khoản order: tạo đơn được, không có quyền thu tiền (PosSell · Duyệt).</summary>
    sealed class WaiterOnly : IModulePermissionService
    {
        public Task<IReadOnlyDictionary<string, ModulePermissionDto>> GetEffectivePermissionsAsync(
            Guid userId, string role, Guid? storeId, CancellationToken cancellationToken = default) =>
            Task.FromResult<IReadOnlyDictionary<string, ModulePermissionDto>>(new Dictionary<string, ModulePermissionDto>());

        public Task<bool> HasPermissionAsync(Guid userId, string role, Guid? storeId, string module,
            ModulePermissionAction action, CancellationToken cancellationToken = default) =>
            Task.FromResult(action != ModulePermissionAction.Approve);
    }

    /// <summary>Máy của một bạn order khác (tài khoản riêng, không được thu tiền).</summary>
    static PosSalesController Waiter(ZKTecoDbContext db, Shop s, Guid user)
    {
        var c = PosPgFixture.As(new PosSalesController(db, null!, new WaiterOnly(), null!, null!), s.Store, "Employee");
        var id = (ClaimsIdentity)c.HttpContext.User.Identity!;
        id.RemoveClaim(id.FindFirst("id"));
        id.AddClaim(new Claim("id", user.ToString()));
        return c;
    }

    async Task<ActionResult<AppResponse<PosSalesController.DraftLockStateDto>>> WaiterLockAsync(
        Shop s, Guid user, string device, bool force = false, bool takeOver = false)
    {
        await using var db = Fx.NewDb();
        return await Waiter(db, s, user).LockDraft(s.Order,
            new PosSalesController.DraftLockRequestDto(device, "Máy " + device, force, WithOrder: true, TakeOver: takeOver));
    }

    async Task<ActionResult<AppResponse<PosSalesController.DraftLockStateDto>>> BeatAsync(Shop s, Guid user, string device, bool paying = false)
    {
        await using var db = Fx.NewDb();
        return await Waiter(db, s, user).HeartbeatDraftLock(s.Order,
            new PosSalesController.DraftLockRequestDto(device, "Máy " + device, Paying: paying));
    }

    /// <summary>Máy giữ bàn thôi gia hạn từ [seconds] giây trước (hết pin, văng app, mất mạng).</summary>
    async Task WentSilentAsync(Shop s, int seconds)
    {
        await using var db = Fx.NewDb();
        await db.PosSaleOrders.Where(o => o.Id == s.Order)
            .ExecuteUpdateAsync(x => x.SetProperty(o => o.LockedAt, DateTime.UtcNow.AddSeconds(-seconds)));
    }

    [Fact]
    public async Task May_giu_ban_tat_ngang_thi_ban_order_khac_vao_duoc()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        Guid an = Guid.NewGuid(), binh = Guid.NewGuid();
        Data(await WaiterLockAsync(s, an, "A"));
        await WentSilentAsync(s, 50);
        // Sơ đồ báo «tạm rời» sau 45 giây: bạn order khác (không có quyền thu tiền) chạm vào bàn là vào được, không phải đợi khóa
        // tự hết hạn sau 10 phút.
        var got = Data(await WaiterLockAsync(s, binh, "B", force: true));
        Assert.True(got.IsLockedByMe);
        Assert.Single(got.Order!.Lines);
        // Máy kia bật lại: bị báo ai đang giữ, không giành ngược.
        Assert.IsType<ConflictObjectResult>((await BeatAsync(s, an, "A")).Result);
        Assert.IsType<ConflictObjectResult>((await WaiterLockAsync(s, an, "A", force: true)).Result);
        Assert.Equal("B", (await OrderAsync(s.Order)).LockedByDeviceId);
    }

    [Fact]
    public async Task Bam_vao_ban_nay_thi_lay_duoc_ban_may_khac_dang_mo()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        Guid an = Guid.NewGuid(), binh = Guid.NewGuid();
        var before = Data(await WaiterLockAsync(s, an, "A"));
        Assert.IsType<ConflictObjectResult>((await WaiterLockAsync(s, binh, "B", force: true)).Result);
        var got = Data(await WaiterLockAsync(s, binh, "B", takeOver: true));
        Assert.True(got.IsLockedByMe);
        // Số phiên bản tăng: máy A đang lưu dở với số cũ bị từ chối, không ghi đè máy B.
        Assert.True(got.LockVersion > before.LockVersion);
        Assert.IsType<ConflictObjectResult>((await BeatAsync(s, an, "A")).Result);
        await using var db = Fx.NewDb();
        var late = await Waiter(db, s, an).UpdateSale(s.Order, new PosSalesController.UpdateSaleDto(
            [new PosSalesController.SaleLineDto(s.Product, 9, null, 20000, null)], 0, 0, "Tiền mặt", null, null, null,
            Complete: false, ServiceResourceId: s.Table, ExpectedLockVersion: before.LockVersion, DeviceId: "A", DeviceName: "Máy A"));
        Assert.Contains("đang được mở bởi", Error(late));
        // A muốn làm tiếp thì cũng bấm «Vào bàn này».
        Assert.True(Data(await WaiterLockAsync(s, an, "A", takeOver: true)).IsLockedByMe);
    }

    [Fact]
    public async Task May_kia_dang_thu_tien_thi_khong_lay_ban_duoc()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        Guid an = Guid.NewGuid(), binh = Guid.NewGuid();
        Data(await WaiterLockAsync(s, an, "A"));
        Assert.Null(Error(await BeatAsync(s, an, "A", paying: true)));
        var r = await WaiterLockAsync(s, binh, "B", takeOver: true);
        Assert.IsType<ConflictObjectResult>(r.Result);
        Assert.Contains("đang thu tiền bàn này", Error(r));
        // Máy A thoát màn thanh toán.
        Assert.Null(Error(await BeatAsync(s, an, "A")));
        Assert.True(Data(await WaiterLockAsync(s, binh, "B", takeOver: true)).IsLockedByMe);
        // Máy B thu tiền rồi tắt ngang: sau 45 giây không còn chặn.
        Assert.Null(Error(await BeatAsync(s, binh, "B", paying: true)));
        await WentSilentAsync(s, 50);
        Assert.True(Data(await WaiterLockAsync(s, an, "A", force: true)).IsLockedByMe);
    }

    [Fact]
    public async Task Hai_may_cung_mo_mot_ban_chi_mot_may_duoc_sua()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        for (var round = 0; round < 8; round++)
        {
            await ReleaseAsync(s.Order);
            var rs = await Task.WhenAll(new[] { "A", "B", "C" }.Select(d => Task.Run(() => LockAsync(s, d, force: true))));
            var won = rs.Where(r => r.Result is OkObjectResult).Select(Data).ToList();
            var holder = Assert.Single(won);
            Assert.Equal((await OrderAsync(s.Order)).LockedByDeviceId, holder.LockedByDeviceId);
            Assert.All(rs, r => Assert.NotNull(((AppResponse<PosSalesController.DraftLockStateDto>)((ObjectResult)r.Result!).Value!).Data!.Order));
        }
    }

    [Fact]
    public async Task Tat_khoa_nhieu_may_van_tra_kem_don()
    {
        if (NoDb) return;
        var s = await ShopAsync(multiDeviceLock: false);
        var state = Data(await LockAsync(s, "A", force: true));
        Assert.False(state.IsLocked);
        Assert.Single(state.Order!.Lines);
    }

    [Fact]
    public async Task Don_da_thu_tien_thi_tu_choi_nhu_truoc()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == s.Order)
                .ExecuteUpdateAsync(x => x.SetProperty(o => o.Status, PosSaleOrderStatus.Completed));
        Assert.IsType<BadRequestObjectResult>((await LockAsync(s, "A", force: true)).Result);
    }

    [Fact]
    public async Task Nguoi_bi_gioi_han_chi_nhanh_khong_nhan_duoc_noi_dung_don_chi_nhanh_khac()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        await using (var db = Fx.NewDb())
            await db.PosSaleOrders.Where(o => o.Id == s.Order).ExecuteUpdateAsync(x => x.SetProperty(o => o.BranchId, s.B));
        IBranchContext onlyHq = new BranchContext
            { StoreUsesBranches = true, HeadquarterBranchId = s.Hq, CurrentBranchId = s.Hq, AllowedBranchIds = [s.Hq] };
        Assert.Null(Data(await LockAsync(s, "A", branch: onlyHq)).Order);
        IBranchContext onlyB = new BranchContext
            { StoreUsesBranches = true, HeadquarterBranchId = s.Hq, CurrentBranchId = s.B, AllowedBranchIds = [s.B] };
        Assert.NotNull(Data(await LockAsync(s, "A", branch: onlyB)).Order);
    }

    [Fact]
    public async Task Don_tam_khong_hoi_hang_tra_serial_bao_hanh()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var spy = new SqlSpy();
        Data(await LockAsync(s, "A", force: true, spy: spy));
        Assert.DoesNotContain(spy.Sql, x => x.Contains("PosSaleReturnLines") || x.Contains("PosProductWarrantyRegistrations")
            || x.Contains("PosStockTransactions") || x.Contains("PosCustomerSessionTransactions"));
        Assert.InRange(spy.Sql.Count, 5, 12);
    }

    [Fact]
    public async Task Don_da_thu_van_du_thong_tin_tra_hang()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var order = await SellAsync(s.Store, (s.Product, 3, 20000, null));
        Assert.Null(Error(await ReturnAsync(s.Store, order.Id, (s.Product, 1))));
        await using var db = Fx.NewDb();
        var d = Data(await Sales(db, s.Store).GetSale(order.Id));
        Assert.Equal(20000, d.ReturnedAmount);
        Assert.Equal("Partial", d.ReturnStatus);
        Assert.Equal(1, Assert.Single(d.Lines).ReturnedQty);
    }

    sealed class SqlSpy : DbCommandInterceptor
    {
        public List<string> Sql { get; } = [];

        public override ValueTask<InterceptionResult<DbDataReader>> ReaderExecutingAsync(DbCommand command, CommandEventData eventData,
            InterceptionResult<DbDataReader> result, CancellationToken cancellationToken = default)
        {
            Sql.Add(command.CommandText);
            return base.ReaderExecutingAsync(command, eventData, result, cancellationToken);
        }

        public override ValueTask<InterceptionResult<int>> NonQueryExecutingAsync(DbCommand command, CommandEventData eventData,
            InterceptionResult<int> result, CancellationToken cancellationToken = default)
        {
            Sql.Add(command.CommandText);
            return base.NonQueryExecutingAsync(command, eventData, result, cancellationToken);
        }
    }

    [Fact]
    public async Task Lay_dung_cac_mon_can_mot_luot_kem_dvt_va_bien_the()
    {
        var s = await ShopAsync(); var other = await ShopAsync();
        var extra = (await Fx.AddProductAsync(s.Store, "Bia", PosProductType.Goods, 24, 9000, 15000)).Id;
        var stopped = (await Fx.AddProductAsync(s.Store, "Món ngừng bán", PosProductType.Goods, 1, 1, 1, p => p.IsActive = false)).Id;
        await using (var db = Fx.NewDb())
        {
            db.PosProductUnits.Add(new PosProductUnit
                { Id = Guid.NewGuid(), StoreId = s.Store, ProductId = extra, UnitName = "Thùng", ConversionRate = 24, BasePrice = 340000, IsDirectSale = true });
            await db.SaveChangesAsync();
        }
        await using var db2 = Fx.NewDb();
        var data = Data(await Sales(db2, s.Store).GetSellProducts(null, null, page: 7, pageSize: 1,
            ids: $"{s.Product}, {extra},{other.Product},{stopped},khong-phai-ma"));
        using var doc = JsonDocument.Parse(JsonSerializer.Serialize(data));
        var items = doc.RootElement.GetProperty("items").EnumerateArray().ToList();
        // Không lẫn hàng cửa hàng khác, không trả món ngừng bán; bỏ qua số trang.
        Assert.Equal(new[] { s.Product, extra }.Order(), items.Select(x => x.GetProperty("Id").GetGuid()).Order());
        var bia = items.Single(x => x.GetProperty("Id").GetGuid() == extra);
        var units = bia.EnumerateObject().Single(x => x.Name.Equals("units", StringComparison.OrdinalIgnoreCase)).Value;
        Assert.Contains(units.EnumerateArray(), u => u.GetProperty("UnitName").GetString() == "Thùng");
        Assert.All(items, x => Assert.Equal(JsonValueKind.Array,
            x.EnumerateObject().Single(y => y.Name.Equals("variants", StringComparison.OrdinalIgnoreCase)).Value.ValueKind));
    }
}
