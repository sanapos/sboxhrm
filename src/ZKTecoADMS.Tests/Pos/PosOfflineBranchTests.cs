using System.Security.Claims;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Interceptors;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Đơn / giỏ giữ lúc mất mạng gửi lên sau, khi máy đã đăng nhập người khác. Trước đây người chỉ có quyền ở chi nhánh B gửi
/// đơn bán ở trụ sở thì doanh thu, phiếu thu, trừ kho đều vào B mà không báo gì.
/// </summary>
[Collection("pos-pg")]
public class PosOfflineBranchTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    const string Device = "a:dev-chi-nhanh";

    record Shop(Guid Store, Guid Hq, Guid B, Guid TableB, Guid Product, Guid SellerHq, Guid SellerB);

    /// <summary>Máy bán có hai dải số: 1–50 do thu ngân trụ sở xin, 51–100 do thu ngân B xin.</summary>
    async Task<Shop> ShopAsync()
    {
        var store = await Fx.NewStoreAsync();
        Guid hq = Guid.NewGuid(), b = Guid.NewGuid(), area = Guid.NewGuid(), table = Guid.NewGuid();
        var product = (await Fx.AddProductAsync(store, "Nước suối", PosProductType.Goods, 20, 3000, 10000)).Id;
        await using var db = Fx.NewDb();
        db.Branches.AddRange(
            new Branch { Id = hq, StoreId = store, Code = "HQ", Name = "Trụ sở", IsHeadquarter = true, IsActive = true },
            new Branch { Id = b, StoreId = store, Code = "B", Name = "Chi nhánh B", IsActive = true });
        db.PosBranchStocks.Add(new PosBranchStock { Id = Guid.NewGuid(), StoreId = store, BranchId = b, ProductId = product, Qty = 10 });
        db.PosServiceAreas.Add(new PosServiceArea { Id = area, StoreId = store, Name = "Tầng 1", IsActive = true });
        db.PosServiceResources.Add(new PosServiceResource
        {
            Id = table, StoreId = store, AreaId = area, Code = "B1", Name = "Bàn B1", BranchId = b, IsActive = true,
        });
        Guid Cashier(string code, Guid branch, int fromSeq)
        {
            var id = Guid.NewGuid();
            var email = $"{id:N}@sbox.vn";
            db.Users.Add(new ApplicationUser
            {
                Id = id, StoreId = store, UserName = email, NormalizedUserName = email.ToUpperInvariant(), Email = email,
                NormalizedEmail = email.ToUpperInvariant(), SecurityStamp = Guid.NewGuid().ToString(), FirstName = code, LastName = "",
                IsActive = true, Role = nameof(Roles.Employee),
            });
            db.Employees.Add(new Employee
            {
                Id = Guid.NewGuid(), StoreId = store, ApplicationUserId = id, BranchId = branch, EmployeeCode = code, FirstName = code,
                LastName = "", ManagerId = id, CompanyEmail = email, WorkStatus = EmployeeWorkStatus.Active, IsActive = true,
            });
            db.PosOfflineSerialBlocks.Add(new PosOfflineSerialBlock
            {
                Id = Guid.NewGuid(), StoreId = store, DeviceKey = Device, InstallId = "cai-1", FromSeq = fromSeq, ToSeq = fromSeq + 49,
                ReservedBy = email,
            });
            return id;
        }
        var sellerHq = Cashier("TN1", hq, 1);
        var sellerB = Cashier("TN2", b, 51);
        await db.SaveChangesAsync();
        return new Shop(store, hq, b, table, product, sellerHq, sellerB);
    }

    /// <summary>Chủ đang chọn trụ sở, hoặc nhân viên chỉ có quyền ở B (máy chủ bỏ qua chi nhánh ngoài quyền → về B).</summary>
    async Task<ActionResult<AppResponse<PosSalesController.SaleOrderDto>>> As(
        Shop s, bool owner, Func<PosSalesController, Task<ActionResult<AppResponse<PosSalesController.SaleOrderDto>>>> run)
    {
        Guid user;
        await using (var read = Fx.NewDb()) user = await read.Users.Where(u => u.StoreId == s.Store).Select(u => u.Id).FirstAsync();
        IBranchContext ctx = new BranchContext
        {
            StoreUsesBranches = true, HeadquarterBranchId = s.Hq, CurrentBranchId = owner ? s.Hq : s.B,
            AllowedBranchIds = owner ? null : new HashSet<Guid> { s.B }, RestrictWrites = !owner, UserId = user,
        };
        await using var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseNpgsql(Fx.ConnectionString!).UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
            .AddInterceptors(new BranchStockInterceptor(ctx)).Options);
        var c = Sales(db, s.Store);
        c.HttpContext.RequestServices = new ServiceCollection().AddSingleton(ctx).BuildServiceProvider();
        return await run(c);
    }

    static PosSalesController.CreateSaleDto Sold(Shop s, string no, string? soldAt, Guid? table = null, Guid? seller = null) => new(
        [new PosSalesController.SaleLineDto(s.Product, 1, null, 10000, null)], 0, 10000, "Tiền mặt", null, null, null,
        Complete: true, ServiceResourceId: table, ClientRequestId: "cr-" + no, OfflineNo: no, OfflineAt: DateTime.UtcNow.AddMinutes(-30),
        OfflineDeviceKey: Device, OfflineSellerUserId: seller, OfflineBranchId: soldAt);

    async Task<(int Orders, decimal StockB)> StateAsync(Shop s)
    {
        await using var db = Fx.NewDb();
        // Bỏ ô hóa đơn trống (TMP01) tự mở thay chỗ đơn vừa thu tiền.
        return (await db.PosSaleOrders.CountAsync(o => o.StoreId == s.Store && o.Total > 0),
            (await db.PosBranchStocks.FirstAsync(x => x.BranchId == s.B && x.ProductId == s.Product)).Qty);
    }

    /// <summary>Thu ngân trụ sở bán, máy đăng nhập thu ngân B rồi mới gửi được: đơn, tiền, kho vẫn vào trụ sở.</summary>
    [Fact]
    public async Task Nhan_vien_B_chuyen_ho_don_thu_ngan_tru_so_da_ban_thi_ghi_vao_tru_so()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var sale = Data(await As(s, owner: false, c => c.CreateSale(Sold(s, "OFF-000005", s.Hq.ToString(), seller: s.SellerHq))));
        Assert.Equal(s.Hq, (await OrderAsync(sale.Id)).BranchId);
        Assert.Equal((1, 10m), await StateAsync(s));
        await using (var db = Fx.NewDb())
        {
            var cash = Assert.Single(await db.CashTransactions.Where(c => c.StoreId == s.Store).ToListAsync());
            Assert.Equal((s.Hq, s.SellerHq), (cash.BranchId, cash.CreatedByUserId));
            Assert.All(await db.PosStockTransactions.Where(x => x.StoreId == s.Store).ToListAsync(), x => Assert.Equal(s.Hq, x.BranchId));
        }

        // Bàn của trụ sở đã có đơn tạm trên máy chủ, thu tiền lúc mất mạng.
        var draft = Data(await As(s, owner: true, c => c.CreateSale(Sold(s, "w", null) with { Complete = false, PaidAmount = 0, OfflineNo = null })));
        var paid = Data(await As(s, owner: false, c => c.UpdateSale(draft.Id, new PosSalesController.UpdateSaleDto(
            [new PosSalesController.SaleLineDto(s.Product, 1, null, 10000, null)], 0, 10000, "Tiền mặt", null, null, null, Complete: true,
            OfflineNo: "OFF-000006", OfflineAt: DateTime.UtcNow.AddMinutes(-20), OfflineDeviceKey: Device,
            OfflineSellerUserId: s.SellerHq, OfflineBranchId: s.Hq.ToString()))));
        Assert.Equal(("Completed", s.Hq), (paid.Status, (await OrderAsync(draft.Id)).BranchId));
    }

    /// <summary>Thu ngân trụ sở đăng nhập bằng tên (tài khoản không có email) vẫn được nhận ra là người của trụ sở.</summary>
    [Fact]
    public async Task Thu_ngan_khong_co_email_xin_so_va_ban_thi_don_van_ve_tru_so()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        const string device = "a:dev-khong-email";
        var login = "tn" + Guid.NewGuid().ToString("N")[..12];
        await using (var db = Fx.NewDb())
        {
            await db.Users.Where(u => u.Id == s.SellerHq).ExecuteUpdateAsync(x => x
                .SetProperty(u => u.Email, (string?)null).SetProperty(u => u.NormalizedEmail, (string?)null)
                .SetProperty(u => u.UserName, login).SetProperty(u => u.NormalizedUserName, login.ToUpperInvariant()));
            db.PosStoreSellSettings.Add(new PosStoreSellSettings
            {
                Id = Guid.NewGuid(), StoreId = s.Store, IsActive = true, ExtraJson = "{\"offlineSale\":{\"enabled\":true,\"maxHours\":8}}",
            });
            await db.SaveChangesAsync();
        }
        async Task CallAsync(Func<PosOfflineController, Task<ActionResult<AppResponse<object>>>> run)
        {
            await using var db = Fx.NewDb();
            var c = PosPgFixture.As(new PosOfflineController(db, NullLogger<PosOfflineController>.Instance), s.Store);
            c.HttpContext.User = new ClaimsPrincipal(new ClaimsIdentity(
                [new Claim(ClaimTypeNames.StoreId, s.Store.ToString()), new Claim("id", s.SellerHq.ToString()), new Claim(ClaimTypeNames.UserName, login)], "test"));
            Assert.IsType<OkObjectResult>((await run(c)).Result);
        }
        await CallAsync(c => c.Install(new() { DeviceKey = device, InstallId = "cai-2", Platform = "android" }, default));
        await CallAsync(c => c.Reserve(new() { DeviceKey = device, InstallId = "cai-2", Count = 10 }, default));

        int first;
        await using (var db = Fx.NewDb())
            first = (await db.PosOfflineSerialBlocks.SingleAsync(b => b.StoreId == s.Store && b.DeviceKey == device)).FromSeq;
        var sale = Data(await As(s, owner: false, c => c.CreateSale(
            Sold(s, $"OFF-{first:D6}", s.Hq.ToString(), seller: s.SellerHq) with { OfflineDeviceKey = device })));
        Assert.Equal(s.Hq, (await OrderAsync(sale.Id)).BranchId);
    }

    /// <summary>Không tin lời máy gửi: dải số do người của B xin, hoặc người bán không có quyền ở trụ sở → không ghi sang trụ sở.</summary>
    [Fact]
    public async Task Nhan_vien_B_khong_tu_ghi_don_sang_tru_so_duoc()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        foreach (var (no, seller) in new (string, Guid?)[] { ("OFF-000060", s.SellerHq), ("OFF-000007", s.SellerB), ("OFF-000008", null), ("OFF-000009", Guid.NewGuid()) })
            Assert.Contains("chi nhánh Trụ sở", Error(await As(s, owner: false, c => c.CreateSale(Sold(s, no, s.Hq.ToString(), seller: seller)))));
        Assert.Equal((0, 10m), await StateAsync(s));
    }

    [Fact]
    public async Task Nhan_vien_B_gui_don_ban_o_tru_so_thi_bi_tu_choi_chu_gui_thi_ghi_dung_tru_so()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var sold = Sold(s, "OFF-000001", s.Hq.ToString());

        var r = await As(s, owner: false, c => c.CreateSale(sold));
        Assert.Equal(403, (r.Result as ObjectResult)?.StatusCode);
        Assert.Contains("chi nhánh Trụ sở", Error(r));
        Assert.Equal((0, 10m), await StateAsync(s));

        var sale = Data(await As(s, owner: true, c => c.CreateSale(sold)));
        Assert.Equal(s.Hq, (await OrderAsync(sale.Id)).BranchId);
        await using (var db = Fx.NewDb())
            Assert.All(await db.CashTransactions.Where(c => c.StoreId == s.Store).ToListAsync(), c => Assert.Equal(s.Hq, c.BranchId));
        Assert.Equal((1, 10m), await StateAsync(s));

        // Đơn đã lên máy chủ rồi: ai gửi lại cũng nhận kết quả, không kẹt ở máy bán.
        Assert.Equal(sale.Id, Data(await As(s, owner: false, c => c.CreateSale(sold))).Id);
        Assert.Equal((1, 10m), await StateAsync(s));
    }

    [Fact]
    public async Task Gio_giu_luc_mat_mang_o_tru_so_khong_thanh_don_tam_cua_B()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var cart = Sold(s, "x", s.Hq.ToString()) with { Complete = false, PaidAmount = 0, OfflineNo = null, OfflineDeviceKey = null };
        Assert.Contains("chi nhánh Trụ sở", Error(await As(s, owner: false, c => c.CreateSale(cart))));
        Assert.Equal(0, (await StateAsync(s)).Orders);

        // Chi nhánh đặt tên sẵn «Chi nhánh …»: câu báo không lặp chữ.
        await using (var db = Fx.NewDb())
            await db.Branches.Where(b => b.Id == s.Hq).ExecuteUpdateAsync(x => x.SetProperty(b => b.Name, "Chi nhánh 1"));
        Assert.StartsWith("Đơn bán ở Chi nhánh 1 — ", Error(await As(s, owner: false, c => c.CreateSale(cart))));
    }

    /// <summary>Chủ đang chọn trụ sở bán bàn của B lúc mất mạng: đơn thuộc B, nhân viên B gửi được.</summary>
    [Fact]
    public async Task Ban_cua_B_ban_luc_may_dang_chon_tru_so_thi_nhan_vien_B_gui_duoc_va_ghi_vao_B()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var sale = Data(await As(s, owner: false, c => c.CreateSale(Sold(s, "OFF-000002", s.Hq.ToString(), s.TableB))));
        Assert.Equal(s.B, (await OrderAsync(sale.Id)).BranchId);

        // Đơn tạm của B đã có trên máy chủ, thu tiền lúc mất mạng.
        var draft = Data(await As(s, owner: false, c => c.CreateSale(Sold(s, "y", null) with { Complete = false, PaidAmount = 0, OfflineNo = null })));
        var paid = Data(await As(s, owner: false, c => c.UpdateSale(draft.Id, new PosSalesController.UpdateSaleDto(
            [new PosSalesController.SaleLineDto(s.Product, 1, null, 10000, null)], 0, 10000, "Tiền mặt", null, null, null, Complete: true,
            OfflineNo: "OFF-000003", OfflineAt: DateTime.UtcNow.AddMinutes(-20), OfflineDeviceKey: Device, OfflineBranchId: s.Hq.ToString()))));
        Assert.Equal("Completed", paid.Status);
        Assert.Equal((2, 8m), await StateAsync(s));
    }

    [Fact]
    public async Task Don_tam_cua_tru_so_thu_luc_mat_mang_nhan_vien_B_gui_thi_bao_ro_can_tai_khoan_nao()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var draft = Data(await As(s, owner: true, c => c.CreateSale(Sold(s, "z", null) with { Complete = false, PaidAmount = 0, OfflineNo = null })));
        var pay = new PosSalesController.UpdateSaleDto(
            [new PosSalesController.SaleLineDto(s.Product, 1, null, 10000, null)], 0, 10000, "Tiền mặt", null, null, null, Complete: true,
            OfflineNo: "OFF-000004", OfflineAt: DateTime.UtcNow.AddMinutes(-20), OfflineDeviceKey: Device, OfflineBranchId: s.Hq.ToString());
        Assert.Contains("chi nhánh Trụ sở", Error(await As(s, owner: false, c => c.UpdateSale(draft.Id, pay))));
        Assert.Equal(PosSaleOrderStatus.Draft, (await OrderAsync(draft.Id)).Status);
        Assert.Equal("Completed", Data(await As(s, owner: true, c => c.UpdateSale(draft.Id, pay))).Status);
        Assert.Equal(s.Hq, (await OrderAsync(draft.Id)).BranchId);
    }

    /// <summary>Đơn đã thu tiền không được mất vì chi nhánh lúc bán đã xóa hay máy bán gửi giá trị lạ.</summary>
    [Fact]
    public async Task Chi_nhanh_luc_ban_da_xoa_hoac_gia_tri_la_thi_van_nhan_don()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var i = 10;
        foreach (var soldAt in new[] { Guid.NewGuid().ToString(), "all", "", null })
        {
            var sale = Data(await As(s, owner: false, c => c.CreateSale(Sold(s, $"OFF-{i++:D6}", soldAt))));
            Assert.Equal(s.B, (await OrderAsync(sale.Id)).BranchId);
        }
    }
}
