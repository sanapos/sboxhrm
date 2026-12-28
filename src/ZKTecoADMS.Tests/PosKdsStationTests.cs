using System.Security.Claims;
using System.Text.Json;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>
/// KDS tách trạm: món gán máy in nào hiện ở trạm đó; món chưa gán (hoặc gán máy không còn là trạm) về trạm nhận
/// phiếu bếp mặc định; máy «nhận mọi món» thấy hết. Loại đơn trên vé; bếp báo hết món.
/// </summary>
public class PosKdsStationTests
{
    static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    readonly Guid _store = Guid.NewGuid();
    readonly ServiceProvider _sp;
    readonly ZKTecoDbContext _db;
    readonly Guid _kitchen = Guid.NewGuid();
    readonly Guid _bar = Guid.NewGuid();
    readonly Guid _copyAll = Guid.NewGuid();
    readonly Guid _billPrinter = Guid.NewGuid();
    readonly PosProduct _pho;
    readonly PosProduct _beer;
    readonly PosProduct _rice;
    readonly PosProduct _cake;

    public PosKdsStationTests()
    {
        var services = new ServiceCollection();
        services.AddDbContext<ZKTecoDbContext>(o => o.UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
        _sp = services.BuildServiceProvider();
        _db = _sp.CreateScope().ServiceProvider.GetRequiredService<ZKTecoDbContext>();
        var t0 = DateTime.UtcNow.AddDays(-3);
        _db.PosStorePrinters.AddRange(
            new PosStorePrinter { Id = _kitchen, StoreId = _store, Name = "Bếp nóng", IsActive = true, IsDefault = true },
            new PosStorePrinter { Id = _bar, StoreId = _store, Name = "Quầy bar", IsActive = true },
            new PosStorePrinter { Id = _copyAll, StoreId = _store, Name = "Phiếu tổng", IsActive = true, KitchenCopyAll = true },
            new PosStorePrinter { Id = _billPrinter, StoreId = _store, Name = "Thu ngân", IsActive = true });
        _db.PosPrinterDocumentRoutes.AddRange(
            Route(_bar, PosPrintDocumentType.KitchenSlip, t0),
            Route(_kitchen, PosPrintDocumentType.KitchenSlip, t0.AddHours(1)),
            Route(_copyAll, PosPrintDocumentType.KitchenSlip, t0.AddHours(2)),
            Route(_billPrinter, PosPrintDocumentType.SaleInvoice, t0));
        _pho = new PosProduct { Id = Guid.NewGuid(), StoreId = _store, Name = "Phở", DefaultPrinterId = _kitchen, IsActive = true };
        _beer = new PosProduct { Id = Guid.NewGuid(), StoreId = _store, Name = "Bia", DefaultPrinterId = _bar, IsActive = true };
        _rice = new PosProduct { Id = Guid.NewGuid(), StoreId = _store, Name = "Cơm rang", IsActive = true };
        // Gán nhầm máy in hóa đơn (không phải trạm bếp) → coi như chưa gán.
        _cake = new PosProduct { Id = Guid.NewGuid(), StoreId = _store, Name = "Bánh flan", DefaultPrinterId = _billPrinter, IsActive = true };
        _db.PosProducts.AddRange(_pho, _beer, _rice, _cake);
        _db.SaveChanges();
    }

    PosPrinterDocumentRoute Route(Guid printer, PosPrintDocumentType type, DateTime at) => new()
    {
        Id = Guid.NewGuid(), StoreId = _store, PrinterId = printer, DocumentType = type, IsActive = true, CreatedAt = at,
    };

    PosKdsController Ctl() => new(_db, null!, null!)
    {
        ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                RequestServices = _sp,
                User = new ClaimsPrincipal(new ClaimsIdentity([
                    new Claim("id", Guid.NewGuid().ToString()),
                    new Claim(ClaimTypes.Role, "Admin"),
                    new Claim(ClaimTypes.Email, "bep@test"),
                    new Claim(ClaimTypeNames.StoreId, _store.ToString()),
                ], "test")),
            },
        },
    };

    static JsonElement Data(object? result)
    {
        var obj = result is ObjectResult o ? o.Value : result;
        return JsonDocument.Parse(JsonSerializer.Serialize(obj, Json)).RootElement.GetProperty("data");
    }

    Guid AddOrder(string no, params PosProduct[] products) => AddOrderWith(no, null, products);

    Guid AddOrderWith(string no, Action<PosSaleOrder>? configure, params PosProduct[] products)
    {
        var order = new PosSaleOrder { Id = Guid.NewGuid(), StoreId = _store, OrderNo = no, Status = PosSaleOrderStatus.Draft, IsActive = true };
        configure?.Invoke(order);
        _db.PosSaleOrders.Add(order);
        foreach (var p in products)
        {
            _db.PosSaleOrderLines.Add(new PosSaleOrderLine
            {
                Id = Guid.NewGuid(), StoreId = _store, SaleOrderId = order.Id, ProductId = p.Id, ProductName = p.Name,
                Qty = 1, KitchenSentQty = 1, KitchenPrepStatus = "queued",
                KitchenSentAt = DateTime.UtcNow.AddMinutes(-3), CreatedAt = DateTime.UtcNow.AddMinutes(-3), IsActive = true,
            });
        }
        _db.SaveChanges();
        return order.Id;
    }

    async Task<List<string>> DishesAsync(Guid? printerId)
    {
        var data = Data((await Ctl().Tickets(printerId: printerId)).Result);
        return data.GetProperty("tickets").EnumerateArray()
            .SelectMany(t => t.GetProperty("items").EnumerateArray().Select(i => i.GetProperty("productName").GetString()!))
            .OrderBy(x => x)
            .ToList();
    }

    [Fact]
    public async Task Station_shows_its_dishes_and_default_station_takes_unassigned_ones()
    {
        AddOrder("HD1", _pho, _beer, _rice, _cake);

        Assert.Equal(["Bánh flan", "Bia", "Cơm rang", "Phở"], await DishesAsync(null));
        // Bếp nóng là máy mặc định nhận phiếu bếp → nhận cả món chưa gán / gán máy không phải trạm.
        Assert.Equal(["Bánh flan", "Cơm rang", "Phở"], await DishesAsync(_kitchen));
        Assert.Equal(["Bia"], await DishesAsync(_bar));
        Assert.Equal(["Bánh flan", "Bia", "Cơm rang", "Phở"], await DishesAsync(_copyAll));
    }

    [Fact]
    public async Task Without_a_default_printer_the_earliest_kitchen_route_takes_unassigned_dishes()
    {
        var k = await _db.PosStorePrinters.AsTracking().FirstAsync(p => p.Id == _kitchen);
        k.IsDefault = false;
        await _db.SaveChangesAsync();
        AddOrder("HD2", _pho, _rice);

        Assert.Equal(["Phở"], await DishesAsync(_kitchen));
        Assert.Equal(["Cơm rang"], await DishesAsync(_bar));
    }

    [Fact]
    public async Task Dish_assigned_to_turned_off_printer_goes_to_default_station()
    {
        // «Tắt máy in cũ» chỉ tắt máy, không gỡ gán món — món vẫn phải hiện ở trạm nhận món chưa gán.
        var old = Guid.NewGuid();
        _db.PosStorePrinters.Add(new PosStorePrinter { Id = old, StoreId = _store, Name = "Bếp cũ", IsActive = false });
        _db.PosPrinterDocumentRoutes.Add(Route(old, PosPrintDocumentType.KitchenSlip, DateTime.UtcNow.AddDays(-5)));
        var soup = new PosProduct { Id = Guid.NewGuid(), StoreId = _store, Name = "Canh chua", DefaultPrinterId = old, IsActive = true };
        _db.PosProducts.Add(soup);
        _db.SaveChanges();
        AddOrder("HD5", soup, _beer);

        Assert.Equal(["Canh chua"], await DishesAsync(_kitchen));
        Assert.Equal(["Bia"], await DishesAsync(_bar));
    }

    [Fact]
    public async Task Dish_assigned_to_turned_off_twin_of_live_station_stays_on_that_station()
    {
        // Máy tắt cùng tên một trạm còn chạy (bản nội bộ cũ của quầy bar) → vẫn ở trạm đó, không nhảy sang bếp.
        var oldBar = Guid.NewGuid();
        _db.PosStorePrinters.Add(new PosStorePrinter { Id = oldBar, StoreId = _store, Name = "Quầy bar", IsActive = false });
        var juice = new PosProduct { Id = Guid.NewGuid(), StoreId = _store, Name = "Nước cam", DefaultPrinterId = oldBar, IsActive = true };
        _db.PosProducts.Add(juice);
        _db.SaveChanges();
        AddOrder("HD6", juice);

        Assert.Equal(["Nước cam"], await DishesAsync(_bar));
        Assert.Empty(await DishesAsync(_kitchen));
    }

    [Fact]
    public async Task Unassigned_dishes_go_to_same_kitchen_printer_as_server_slips_usb_before_default_flag()
    {
        // Máy USB (cổng ưu tiên khi in phiếu bếp) nhận món chưa gán, dù «Bếp nóng» đánh dấu Mặc định — trước đây
        // KDS chọn máy Mặc định còn phiếu in ra máy USB. Máy USB đang lỗi vẫn giữ trạm (KDS không né máy hỏng).
        var usb = Guid.NewGuid();
        _db.PosStorePrinters.Add(new PosStorePrinter
        {
            Id = usb, StoreId = _store, Name = "Bếp USB", IsActive = true,
            ConnectionType = PosPrinterConnectionType.Usb, HealthStatus = PosPrinterHealthStatus.Error,
        });
        _db.PosPrinterDocumentRoutes.Add(Route(usb, PosPrintDocumentType.KitchenSlip, DateTime.UtcNow));
        _db.SaveChanges();
        AddOrder("HD7", _pho, _rice);

        Assert.Equal(["Cơm rang"], await DishesAsync(usb));
        Assert.Equal(["Phở"], await DishesAsync(_kitchen));
    }

    static PosKitchenDefaultPrinter.Candidate C(PosPrinterConnectionType port, bool isDefault = false,
        PosPrinterHealthStatus health = PosPrinterHealthStatus.Online, int minutes = 0, bool local = false) =>
        new(Guid.NewGuid(), port, local, isDefault, health, new DateTime(2026, 1, 1).AddMinutes(minutes), 0);

    [Fact]
    public void Default_kitchen_printer_rule()
    {
        var sunmiDefault = C(PosPrinterConnectionType.Sunmi, isDefault: true);
        var lanBroken = C(PosPrinterConnectionType.Lan, health: PosPrinterHealthStatus.Offline);
        var bt = C(PosPrinterConnectionType.Bluetooth);
        var lanLate = C(PosPrinterConnectionType.Lan, minutes: 5);
        var lanLocal = C(PosPrinterConnectionType.Lan, local: true, minutes: -5);
        var all = new[] { sunmiDefault, lanBroken, bt, lanLate, lanLocal };

        // In: né máy hỏng → LAN cloud tạo sớm nhất còn tốt.
        Assert.Equal([lanLate, lanLocal, bt, sunmiDefault, lanBroken],
            PosKitchenDefaultPrinter.Order(all, x => x, considerHealth: true));
        // KDS: không xét tình trạng → LAN cloud vai trò sớm hơn (máy hỏng) vẫn là trạm.
        Assert.Equal([lanBroken, lanLate, lanLocal, bt, sunmiDefault],
            PosKitchenDefaultPrinter.Order(all, x => x, considerHealth: false));
    }

    [Fact]
    public async Task Stations_list_marks_default_and_copy_all()
    {
        var stations = Data((await Ctl().Stations()).Result).GetProperty("stations").EnumerateArray()
            .ToDictionary(s => s.GetProperty("name").GetString()!);
        Assert.Equal(3, stations.Count);
        Assert.True(stations["Bếp nóng"].GetProperty("takesUnassigned").GetBoolean());
        Assert.False(stations["Quầy bar"].GetProperty("takesUnassigned").GetBoolean());
        Assert.True(stations["Phiếu tổng"].GetProperty("copyAll").GetBoolean());
    }

    [Fact]
    public async Task Void_slips_follow_the_station_of_the_dish()
    {
        var order = AddOrder("HD3", _pho, _beer);
        _db.PosKitchenVoidSlips.Add(new PosKitchenVoidSlip
        {
            Id = Guid.NewGuid(), StoreId = _store, SaleOrderId = order, OrderNo = "HD3", ProductId = _beer.Id,
            ProductName = "Bia", Qty = 1, VoidedAt = DateTime.UtcNow,
        });
        _db.SaveChanges();

        static List<string> Voids(JsonElement d) => d.GetProperty("tickets").EnumerateArray()
            .SelectMany(t => t.GetProperty("items").EnumerateArray())
            .Where(i => i.GetProperty("status").GetString() == "voided")
            .Select(i => i.GetProperty("productName").GetString()!)
            .ToList();
        Assert.Equal(["Bia"], Voids(Data((await Ctl().Tickets(printerId: _bar)).Result)));
        Assert.Empty(Voids(Data((await Ctl().Tickets(printerId: _kitchen)).Result)));
    }

    [Fact]
    public async Task Tickets_carry_order_type_and_customer_name()
    {
        var table = new PosServiceResource { Id = Guid.NewGuid(), StoreId = _store, Name = "Bàn 5", IsActive = true };
        _db.PosServiceResources.Add(table);
        _db.SaveChanges();
        AddOrderWith("TAI_BAN", o => o.ServiceResourceId = table.Id, _pho);
        AddOrderWith("MANG_VE", o => o.CustomerName = "Chị Lan", _pho);
        AddOrderWith("GIAO", o => { o.IsDelivery = true; o.CustomerName = "Anh Minh"; }, _pho);
        AddOrderWith("QR", o => { o.SalesChannel = "QR bàn"; o.ServiceResourceId = table.Id; }, _pho);
        AddOrderWith("ONLINE", o => o.SalesChannel = "QR online", _pho);

        var tickets = Data((await Ctl().Tickets()).Result).GetProperty("tickets").EnumerateArray()
            .ToDictionary(t => t.GetProperty("orderNo").GetString()!);
        Assert.Equal("dine_in", tickets["TAI_BAN"].GetProperty("orderType").GetString());
        Assert.Equal("takeaway", tickets["MANG_VE"].GetProperty("orderType").GetString());
        Assert.Equal("Chị Lan", tickets["MANG_VE"].GetProperty("customerName").GetString());
        Assert.Equal("delivery", tickets["GIAO"].GetProperty("orderType").GetString());
        Assert.Equal("qr", tickets["QR"].GetProperty("orderType").GetString());
        Assert.Equal("online", tickets["ONLINE"].GetProperty("orderType").GetString());
    }

    [Theory]
    [InlineData(false, "Bán thường", true, "dine_in")]
    [InlineData(false, "Bán nhanh", false, "takeaway")]
    [InlineData(false, null, false, "takeaway")]
    [InlineData(true, "Bán thường", false, "delivery")]
    [InlineData(false, "Bán giao hàng", false, "delivery")]
    [InlineData(false, "QR bàn", true, "qr")]
    [InlineData(false, "QR online", false, "online")]
    public void Order_type_from_channel_and_table(bool delivery, string? channel, bool table, string expected) =>
        Assert.Equal(expected, PosKitchenKdsHelper.OrderType(delivery, channel, table));

    [Fact]
    public async Task Kitchen_marks_dish_sold_out_for_today()
    {
        var res = await Ctl().DailySoldOut(_pho.Id, new PosKdsController.SoldOutDto { SoldOut = true });
        Assert.IsType<OkObjectResult>(res.Result);
        var p = await _db.PosProducts.AsNoTracking().FirstAsync(x => x.Id == _pho.Id);
        Assert.NotNull(p.DailySoldOutOn);

        await Ctl().DailySoldOut(_pho.Id, new PosKdsController.SoldOutDto { SoldOut = false });
        Assert.Null((await _db.PosProducts.AsNoTracking().FirstAsync(x => x.Id == _pho.Id)).DailySoldOutOn);

        Assert.IsType<NotFoundObjectResult>((await Ctl().DailySoldOut(Guid.NewGuid(), null)).Result);
    }

    [Fact]
    public void Kitchen_done_stamp_kept_from_ready_to_done_and_cleared_when_reopened()
    {
        var line = new PosSaleOrderLine { KitchenSentQty = 2, KitchenPrepStatus = "queued" };
        var t1 = DateTime.UtcNow;
        PosKitchenKdsHelper.ApplyStatus(line, "ready");
        PosKitchenKdsHelper.StampKitchenDone(line, t1);
        Assert.Equal(t1, line.KitchenDoneAt);
        PosKitchenKdsHelper.ApplyStatus(line, "done");
        PosKitchenKdsHelper.StampKitchenDone(line, t1.AddMinutes(3));
        Assert.Equal(t1, line.KitchenDoneAt);
        // Khách gọi thêm → mốc cũ không còn đúng.
        line.KitchenSentQty = 3;
        PosKitchenKdsHelper.OnSent(line, sentBefore: 2);
        Assert.Null(line.KitchenDoneAt);
        Assert.Equal(180, PosKdsController.PrepSeconds(t1, t1.AddMinutes(3)));
        Assert.Null(PosKdsController.PrepSeconds(t1, t1.AddMinutes(-1)));
    }
}
