using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Đơn online / QR do máy chủ báo bếp: hủy đơn để lại thẻ «Hủy» trên màn bếp; phiếu bếp máy chủ tự gửi có bản sao
/// cho máy «nhận mọi món» (phiếu tổng) như phía app.
/// </summary>
[Collection("pos-pg")]
public class PosQrOnlineKitchenTests(PosPgFixture fx)
{
    static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    bool NoDb => fx.ConnectionString == null;

    static PosPrintDispatchService Dispatch(ZKTecoDbContext db) =>
        new(db, new PosPrintDispatchTests.NullHub(), Microsoft.Extensions.Logging.Abstractions.NullLogger<PosPrintDispatchService>.Instance);

    static PosQrTableOrderController Qr(ZKTecoDbContext db, Guid store, IPosPrintDispatchService? dispatch = null) =>
        PosPgFixture.As(new PosQrTableOrderController(db, dispatch!, null!,
            new MemoryCache(new MemoryCacheOptions()),
            null!, null!, null!, null!, new PosQrMenuService(db), null!, null!), store);

    static JsonElement Data(object? result)
    {
        var obj = result is ObjectResult o ? o.Value : result;
        return JsonDocument.Parse(JsonSerializer.Serialize(obj, Json)).RootElement.GetProperty("data");
    }

    async Task<(Guid Order, Guid Open, Guid Done, Guid NotSent)> OnlineOrderAsync(Guid store,
        params PosProduct[] products)
    {
        var order = Guid.NewGuid();
        var ids = products.Select(_ => Guid.NewGuid()).ToArray();
        await using var db = fx.NewDb();
        db.PosSaleOrders.Add(new PosSaleOrder
        {
            Id = order, StoreId = store, OrderNo = "ON" + order.ToString("N")[..6], Status = PosSaleOrderStatus.Draft,
            SalesChannel = QrOnlineOrderStatuses.Channel, DeliveryStatus = QrOnlineOrderStatuses.Preparing,
            CustomerName = "Chị Hoa", IsActive = true,
        });
        // Dòng 0: đã báo bếp 2, chưa làm. Dòng 1: đã báo 1, bếp làm xong. Dòng 2: chưa báo bếp.
        var shapes = new[] { (Sent: 2m, Done: 0m), (Sent: 1m, Done: 1m), (Sent: 0m, Done: 0m) };
        for (var i = 0; i < products.Length; i++)
        {
            var (sent, done) = shapes[i];
            db.PosSaleOrderLines.Add(new PosSaleOrderLine
            {
                Id = ids[i], StoreId = store, SaleOrderId = order, ProductId = products[i].Id,
                ProductName = products[i].Name, Qty = 2, UnitPrice = 10000, LineTotal = 20000,
                KitchenSentQty = sent, KitchenDoneQty = done,
                KitchenSentAt = sent > 0 ? DateTime.UtcNow.AddMinutes(-4) : null,
                KitchenPrepStatus = sent <= 0 ? "none" : done >= sent ? "done" : "queued",
            });
        }
        await db.SaveChangesAsync();
        return (order, ids[0], ids[1], ids[2]);
    }

    [Fact]
    public async Task Cancelling_online_order_leaves_void_card_for_unfinished_kitchen_dishes()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var pho = await fx.AddProductAsync(store, "Phở", PosProductType.Goods, 100, 0, 10000);
        var tea = await fx.AddProductAsync(store, "Trà đá", PosProductType.Goods, 100, 0, 10000);
        var cake = await fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 100, 0, 10000);
        var o = await OnlineOrderAsync(store, pho, tea, cake);

        await using (var db = fx.NewDb())
        {
            var res = await Qr(db, store).SetOnlineOrderStatus(o.Order,
                new PosQrTableOrderController.QrOnlineStatusDto { Status = QrOnlineOrderStatuses.Cancelled });
            Assert.IsType<OkObjectResult>(res.Result);
        }

        await using (var db = fx.NewDb())
        {
            var slips = await db.PosKitchenVoidSlips.AsNoTracking()
                .Where(v => v.StoreId == store && v.SaleOrderId == o.Order).ToListAsync();
            var slip = Assert.Single(slips);
            Assert.Equal(pho.Id, slip.ProductId);
            Assert.Equal(2, slip.Qty);
            Assert.False(slip.Printed);

            // Màn bếp hiện thẻ «Hủy» của món đó.
            var kds = PosPgFixture.As(new PosKdsController(db, null!, null!), store);
            var voided = Data((await kds.Tickets()).Result).GetProperty("tickets").EnumerateArray()
                .SelectMany(t => t.GetProperty("items").EnumerateArray())
                .Where(i => i.GetProperty("status").GetString() == "voided")
                .Select(i => i.GetProperty("productName").GetString())
                .ToList();
            Assert.Equal(["Phở"], voided);
        }
    }
    [Fact]
    public async Task Server_kitchen_slip_also_goes_to_copy_all_printer_without_tracking_lines()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        Guid kitchen = Guid.NewGuid(), bar = Guid.NewGuid(), all = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            PosStorePrinter P(Guid id, string name, string host, bool copyAll = false) => new()
            {
                Id = id, StoreId = store, Name = name, ConnectionType = PosPrinterConnectionType.Lan,
                LanHost = host, IsActive = true, KitchenCopyAll = copyAll,
            };
            db.PosStorePrinters.AddRange(P(kitchen, "Bếp", "10.1.0.1"), P(bar, "Bar", "10.1.0.2"),
                P(all, "Phiếu tổng", "10.1.0.3", copyAll: true));
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(), StoreId = store, PrinterId = kitchen,
                DocumentType = PosPrintDocumentType.KitchenSlip, IsActive = true,
            });
            db.PosPrintAgents.Add(new PosPrintAgent
            {
                Id = Guid.NewGuid(), StoreId = store, DeviceId = "agent-1",
                AssignedPrinterIdsJson = $"[\"{kitchen}\",\"{bar}\",\"{all}\"]",
                IsOnline = true, LastHeartbeatAt = DateTime.UtcNow, IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        var pho = await fx.AddProductAsync(store, "Phở", PosProductType.Goods, 100, 0, 10000, p => p.DefaultPrinterId = kitchen);
        var beer = await fx.AddProductAsync(store, "Bia", PosProductType.Goods, 100, 0, 10000, p => p.DefaultPrinterId = bar);
        var order = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = order, StoreId = store, OrderNo = "ON" + order.ToString("N")[..6], Status = PosSaleOrderStatus.Draft,
                SalesChannel = QrOnlineOrderStatuses.Channel, DeliveryStatus = QrOnlineOrderStatuses.Confirmed,
                IsActive = true,
            });
            foreach (var p in new[] { pho, beer })
                db.PosSaleOrderLines.Add(new PosSaleOrderLine
                {
                    Id = Guid.NewGuid(), StoreId = store, SaleOrderId = order, ProductId = p.Id, ProductName = p.Name,
                    Qty = 1, UnitPrice = 10000, LineTotal = 10000,
                });
            await db.SaveChangesAsync();
        }

        await using (var db = fx.NewDb())
        {
            var res = await Qr(db, store, Dispatch(db)).PrintOnlineOrderKitchen(order, null);
            Assert.IsType<OkObjectResult>(res.Result);
        }

        await using (var db = fx.NewDb())
        {
            var jobs = await db.PosPrintJobs.AsNoTracking()
                .Where(j => j.StoreId == store && j.ReferenceId == order).ToListAsync();
            Assert.Equal(3, jobs.Count);
            var byPrinter = jobs.ToDictionary(j => j.PrinterId);
            static List<string> Names(PosPrintJob j) => JsonDocument.Parse(j.Payload!).RootElement
                .GetProperty("lines").EnumerateArray().Select(l => l.GetProperty("productName").GetString()!)
                .OrderBy(x => x).ToList();
            Assert.Equal(["Phở"], Names(byPrinter[kitchen]));
            Assert.Equal(["Bia"], Names(byPrinter[bar]));
            // Phiếu tổng: đủ cả hai món, nhưng không giữ dòng «đã báo bếp» (bản sao lỗi không trả món).
            Assert.Equal(["Bia", "Phở"], Names(byPrinter[all]));
            Assert.Null(byPrinter[all].KitchenLinesJson);
            Assert.NotNull(byPrinter[kitchen].KitchenLinesJson);
        }
    }

    [Fact]
    public void Copy_all_printer_gets_only_dishes_it_does_not_already_print()
    {
        Guid k = Guid.NewGuid(), copy = Guid.NewGuid(), l1 = Guid.NewGuid(), l2 = Guid.NewGuid();
        var groups = new Dictionary<Guid, List<Guid>> { [k] = [l1], [copy] = [l2] };
        var copies = PosPrintDispatchService.AddKitchenCopies(groups, [l1, l2], x => x, [copy]);
        Assert.Equal([l2, l1], groups[copy]);
        Assert.Equal([(copy, l1)], copies);
        // Máy phiếu tổng đã có đủ món → không thêm lệnh rỗng.
        var none = PosPrintDispatchService.AddKitchenCopies(groups, [l1], x => x, [k]);
        Assert.Empty(none);
        Assert.Equal([l1], groups[k]);
    }

    [Fact]
    public async Task Online_kitchen_slip_lists_combo_components()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var kitchen = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosStorePrinters.Add(new PosStorePrinter
            {
                Id = kitchen, StoreId = store, Name = "Bếp", ConnectionType = PosPrinterConnectionType.Lan,
                LanHost = "10.4.0.1", IsActive = true,
            });
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(), StoreId = store, PrinterId = kitchen,
                DocumentType = PosPrintDocumentType.KitchenSlip, IsActive = true,
            });
            db.PosPrintAgents.Add(new PosPrintAgent
            {
                Id = Guid.NewGuid(), StoreId = store, DeviceId = "agent-c", AssignedPrinterIdsJson = $"[\"{kitchen}\"]",
                IsOnline = true, LastHeartbeatAt = DateTime.UtcNow, IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        var combo = await fx.AddProductAsync(store, "Combo sáng", PosProductType.Goods, 10, 0, 60000, p => p.DefaultPrinterId = kitchen);
        var coffee = await fx.AddProductAsync(store, "Cà phê", PosProductType.Goods, 10, 0, 20000);
        var order = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosProductComboLines.Add(new PosProductComboLine
            {
                Id = Guid.NewGuid(), StoreId = store, ComboProductId = combo.Id, ComponentProductId = coffee.Id, Qty = 2,
            });
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = order, StoreId = store, OrderNo = "ON" + order.ToString("N")[..6], Status = PosSaleOrderStatus.Draft,
                SalesChannel = QrOnlineOrderStatuses.Channel, DeliveryStatus = QrOnlineOrderStatuses.Confirmed,
                IsActive = true,
            });
            db.PosSaleOrderLines.Add(new PosSaleOrderLine
            {
                Id = Guid.NewGuid(), StoreId = store, SaleOrderId = order, ProductId = combo.Id, ProductName = combo.Name,
                Qty = 1, UnitPrice = 60000, LineTotal = 60000,
            });
            await db.SaveChangesAsync();
        }

        await using (var db = fx.NewDb())
            Assert.IsType<OkObjectResult>((await Qr(db, store, Dispatch(db)).PrintOnlineOrderKitchen(order, null)).Result);

        await using (var db = fx.NewDb())
        {
            var job = await db.PosPrintJobs.AsNoTracking().SingleAsync(j => j.StoreId == store && j.ReferenceId == order);
            var note = JsonDocument.Parse(job.Payload!).RootElement.GetProperty("lines")[0].GetProperty("note").GetString();
            Assert.Equal("- 2 Cà phê", note);
        }
    }

    /// <summary>
    /// Tem dán ly của đơn online in cả ghi chú khách gõ cho cả đơn, không in câu máy chủ tự ghi. Trước đây tem chỉ có
    /// ghi chú từng món.
    /// </summary>
    [Fact]
    public async Task Online_cup_labels_print_the_guest_order_note_without_system_text()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var label = Guid.NewGuid();
        var tea = await fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 10, 0, 30000);
        var milk = await fx.AddProductAsync(store, "Sữa tươi", PosProductType.Goods, 10, 0, 30000);
        var order = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosStorePrinters.Add(new PosStorePrinter
            {
                Id = label, StoreId = store, Name = "Máy tem", ConnectionType = PosPrinterConnectionType.Lan,
                LanHost = "10.5.0.1", IsActive = true,
            });
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(), StoreId = store, PrinterId = label,
                DocumentType = PosPrintDocumentType.KitchenLabel, IsActive = true,
            });
            db.PosPrintAgents.Add(new PosPrintAgent
            {
                Id = Guid.NewGuid(), StoreId = store, DeviceId = "agent-l", AssignedPrinterIdsJson = $"[\"{label}\"]",
                IsOnline = true, LastHeartbeatAt = DateTime.UtcNow, IsActive = true,
            });
            var set = await db.PosStoreSellSettings.AsTracking().FirstOrDefaultAsync(x => x.StoreId == store);
            if (set == null)
            {
                set = new PosStoreSellSettings { Id = Guid.NewGuid(), StoreId = store, IsActive = true };
                db.PosStoreSellSettings.Add(set);
            }
            set.ExtraJson = """{"cupLabel":{"mode":"withKitchen"}}""";
            db.PosSaleOrders.Add(new PosSaleOrder
            {
                Id = order, StoreId = store, OrderNo = "ON" + order.ToString("N")[..6], Status = PosSaleOrderStatus.Draft,
                SalesChannel = QrOnlineOrderStatuses.Channel, DeliveryStatus = QrOnlineOrderStatuses.Confirmed,
                Note = "QR online — quán gọi lại xác nhận. Giao trước 10 giờ · GPS 10.77123,106.70123", IsActive = true,
            });
            foreach (var (p, note, top) in new[] { (tea, "Ít đá", """[{"id":"t1","name":"Trân châu","price":5000,"qty":1}]"""), (milk, (string?)null, (string?)null) })
                db.PosSaleOrderLines.Add(new PosSaleOrderLine
                {
                    Id = Guid.NewGuid(), StoreId = store, SaleOrderId = order, ProductId = p.Id, ProductName = p.Name,
                    Qty = 1, UnitPrice = 30000, LineTotal = 30000, LineNote = note, ToppingsJson = top,
                });
            await db.SaveChangesAsync();
        }

        await using (var db = fx.NewDb())
            await Qr(db, store, Dispatch(db)).PrintOnlineOrderKitchen(order, null);

        await using (var db = fx.NewDb())
        {
            var job = await db.PosPrintJobs.AsNoTracking().SingleAsync(j =>
                j.StoreId == store && j.ReferenceId == order && j.DocumentType == PosPrintDocumentType.KitchenLabel);
            var tickets = JsonDocument.Parse(job.Payload!).RootElement.GetProperty("tickets").EnumerateArray()
                .ToDictionary(t => t.GetProperty("productName").GetString()!);
            Assert.Equal("Ít đá · Giao trước 10 giờ", tickets["Trà sữa"].GetProperty("lineNote").GetString());
            Assert.Equal("Giao trước 10 giờ", tickets["Sữa tươi"].GetProperty("lineNote").GetString());
            // Agent bản cũ chỉ đọc «note»: topping và cả hai ghi chú gộp một ô.
            var merged = tickets["Trà sữa"].GetProperty("note").GetString()!;
            Assert.Contains("Trân châu", merged);
            Assert.EndsWith("Ít đá · Giao trước 10 giờ", merged);
        }
    }
}
