using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Quán ăn có bàn, có món 100.000 đ — dùng chung cho bài thử giảm giá cả đơn và giảm giá từng món.</summary>
public abstract class PosDiscountTestBase(PosPgFixture fx) : PosFlowTestBase(fx)
{
    protected const string Dev = "may-thu-ngan";
    protected const string Denied = "không có quyền «Giảm giá khi bán»";
    protected const decimal Price = 100000;

    /// <summary>Đủ quyền bán hàng, trừ một quyền.</summary>
    sealed class AllBut(string denied) : IModulePermissionService
    {
        public Task<IReadOnlyDictionary<string, ModulePermissionDto>> GetEffectivePermissionsAsync(
            Guid userId, string role, Guid? storeId, CancellationToken cancellationToken = default) =>
            Task.FromResult<IReadOnlyDictionary<string, ModulePermissionDto>>(new Dictionary<string, ModulePermissionDto>());

        public Task<bool> HasPermissionAsync(Guid userId, string role, Guid? storeId, string module,
            ModulePermissionAction action, CancellationToken cancellationToken = default) =>
            Task.FromResult(module != denied);
    }

    /// <summary>Người bán bình thường, không có quyền «Giảm giá khi bán» (hoặc quyền <paramref name="denied"/>).</summary>
    protected static PosSalesController Cashier(ZKTecoDbContext db, Guid store, string denied = "PosSellDiscount") =>
        PosPgFixture.As(new PosSalesController(db, null!, new AllBut(denied), null!, null!), store, "Cashier");

    protected static PosSellIndustryController Floor(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosSellIndustryController(db, null!, null!, null!), store);

    protected record Shop(Guid Store, Guid Product, Guid Area);

    protected async Task<Shop> ShopAsync(string? extra = null)
    {
        var store = await Fx.NewStoreAsync();
        var product = (await Fx.AddProductAsync(store, "Lẩu", PosProductType.Goods, 100, 20000, Price)).Id;
        var area = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.PosStoreSellSettings.Add(new PosStoreSellSettings
        {
            Id = Guid.NewGuid(), StoreId = store, IsActive = true, SellProfile = PosSellProfile.Restaurant,
            EnableResources = true, EnableHourlyBilling = true, EnableQrTableOrder = true, ExtraJson = extra,
        });
        db.PosServiceAreas.Add(new PosServiceArea { Id = area, StoreId = store, Name = "Tầng 1" });
        await db.SaveChangesAsync();
        return new Shop(store, product, area);
    }

    protected async Task<Guid> TableAsync(Shop shop, string name, string? token = null)
    {
        var id = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.PosServiceResources.Add(new PosServiceResource
        {
            Id = id, StoreId = shop.Store, AreaId = shop.Area, Code = name, Name = name, IsActive = true, QrOrderToken = token,
        });
        await db.SaveChangesAsync();
        return id;
    }

    protected async Task<(Guid Order, Guid Session)> OpenAsync(Shop shop, string name, string? token = null)
    {
        var table = await TableAsync(shop, name, token);
        await using var db = Fx.NewDb();
        Data(await Floor(db, shop.Store).OpenSession(new PosSellIndustryController.OpenSessionDto(table, DeviceId: Dev, DeviceName: Dev)));
        return await AtAsync(table);
    }

    /// <summary>Đơn và phiên đang mở của một bàn.</summary>
    protected async Task<(Guid Order, Guid Session)> AtAsync(Guid table)
    {
        await using var db = Fx.NewDb();
        var s = await db.PosResourceSessions.FirstAsync(x => x.ResourceId == table && x.Status == PosResourceSessionStatus.Open);
        return (s.SaleOrderId!.Value, s.Id);
    }

    /// <summary>Dịch vụ tính giờ 120.000 đ/giờ.</summary>
    protected async Task<Guid> RoomTimeAsync(Shop shop) =>
        (await Fx.AddProductAsync(shop.Store, "Giờ hát", PosProductType.Service, 0, 0, 120000,
            p => p.ServiceBillingMode = PosServiceBillingMode.PerHour)).Id;

    /// <summary>Coi như bàn đã mở từ <paramref name="hours"/> giờ trước.</summary>
    protected async Task OpenedAgoAsync(Guid order, double hours)
    {
        var opened = DateTime.UtcNow.AddHours(-hours);
        await using var db = Fx.NewDb();
        await db.PosSaleOrders.Where(o => o.Id == order).ExecuteUpdateAsync(s => s.SetProperty(o => o.ServiceStartedAt, opened));
        await db.PosSaleOrderLines.Where(l => l.SaleOrderId == order).ExecuteUpdateAsync(s => s.SetProperty(l => l.ServiceStartedAt, opened));
    }

    /// <summary>Khách quét QR ở bàn, gọi thêm một phần.</summary>
    protected async Task GuestOrdersAsync(Shop shop, string token)
    {
        await using var db = Fx.NewDb();
        var qr = PosPgFixture.As(new PosQrTableOrderController(db, null!, null!, new MemoryCache(new MemoryCacheOptions()),
            null!, null!, null!, null!, new PosQrMenuService(db), null!, null!), shop.Store);
        Assert.Null(Error(await qr.Submit(token, new PosQrTableOrderController.QrOrderSubmitDto
        {
            ClientRequestId = Guid.NewGuid().ToString("N"),
            Items = [new PosQrTableOrderController.QrOrderItemDto { ProductId = shop.Product, Qty = 1 }],
        })));
    }

    /// <summary>Tách bill: chuyển <paramref name="qty"/> phần của dòng <paramref name="line"/> sang đơn mới.</summary>
    protected async Task<Guid> SplitBillAsync(Shop shop, (Guid Order, Guid Session) table, Guid line, decimal qty)
    {
        await using var db = Fx.NewDb();
        Assert.Null(Error(await Floor(db, shop.Store).SplitBill(table.Session, new PosSellIndustryController.SplitBillDto
        {
            Items = [new() { LineId = line, Qty = qty }], DeviceId = Dev, DeviceName = Dev,
        })));
        return (await db.PosSaleOrders.FirstAsync(o => o.SplitFromOrderId == table.Order)).Id;
    }

    /// <summary>Chuyển hẳn vài dòng sang bàn trống <paramref name="name"/>.</summary>
    protected async Task<(Guid Order, Guid Session)> SplitTableAsync(Shop shop, Guid session, string name, params Guid[] lines)
    {
        var table = await TableAsync(shop, name);
        await using var db = Fx.NewDb();
        Assert.Null(Error(await Floor(db, shop.Store).SplitSession(session,
            new PosSellIndustryController.SplitSessionDto(table, [.. lines], Dev, Dev))));
        return await AtAsync(table);
    }

    protected async Task MergeTablesAsync(Shop shop, Guid target, Guid source)
    {
        await using var db = Fx.NewDb();
        Assert.Null(Error(await Floor(db, shop.Store).MergeSession(target,
            new PosSellIndustryController.MergeSessionDto(source, Dev, Dev))));
    }
}
