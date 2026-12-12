using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// «In hộ máy khác» trên máy in nội bộ (POST api/pos/printers/{id}/share): một lần bấm tạo bản cloud, vai trò,
/// chuyển món; thôi in hộ / bật lại giữ đúng GUID + món; thiết bị đăng xuất không làm mất máy in chia sẻ.
/// </summary>
[Collection("pos-pg")]
public class PosPrinterShareTests(PosPgFixture fx)
{
    bool NoDb => fx.ConnectionString == null;

    static PosPrintDispatchService Svc(ZKTecoDbContext db) =>
        new(db, new PosPrintDispatchTests.NullHub(), NullLogger<PosPrintDispatchService>.Instance);

    static PosPrintersController Ctrl(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosPrintersController(db, Svc(db), NullLogger<PosPrintersController>.Instance), store);

    static JsonElement Data(ActionResult<AppResponse<object>> res)
    {
        var ok = Assert.IsType<OkObjectResult>(res.Result);
        var body = Assert.IsType<AppResponse<object>>(ok.Value);
        return JsonSerializer.SerializeToElement(body.Data);
    }

    async Task<Guid> AddLocalAsync(Guid store, string device, PosPrinterConnectionType conn,
        string name = "Máy in Sunmi (máy này)", string? lanHost = null, string brand = "sunmi")
    {
        var id = Guid.NewGuid();
        await using var db = fx.NewDb();
        db.PosStorePrinters.Add(new PosStorePrinter
        {
            Id = id, StoreId = store, Name = name, ConnectionType = conn, PrinterBrand = brand, PaperSize = "K58",
            LanHost = lanHost, LanPort = 9100, IsDeviceLocal = true, OwnerDeviceId = device, IsActive = true,
            CutPerItem = true,
        });
        await db.SaveChangesAsync();
        return id;
    }

    async Task<Guid> AddCloudAsync(Guid store, string name, params PosPrintDocumentType[] roles)
    {
        var id = Guid.NewGuid();
        await using var db = fx.NewDb();
        db.PosStorePrinters.Add(new PosStorePrinter
        {
            Id = id, StoreId = store, Name = name, ConnectionType = PosPrinterConnectionType.Lan,
            LanHost = "192.168.1." + Random.Shared.Next(10, 250), RequiresAgent = true, IsActive = true,
        });
        foreach (var r in roles)
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(), StoreId = store, PrinterId = id, DocumentType = r, IsActive = true,
            });
        await db.SaveChangesAsync();
        return id;
    }

    async Task<List<PosPrintDocumentType>> RolesOfAsync(Guid printer)
    {
        await using var db = fx.NewDb();
        return await db.PosPrinterDocumentRoutes.IgnoreQueryFilters().AsNoTracking()
            .Where(r => r.PrinterId == printer && r.Deleted == null && r.IsActive)
            .Select(r => r.DocumentType).OrderBy(x => x).ToListAsync();
    }

    async Task<PosStorePrinter> PrinterAsync(Guid id)
    {
        await using var db = fx.NewDb();
        return await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking().FirstAsync(p => p.Id == id);
    }

    async Task<PosProduct> ProductAsync(Guid id)
    {
        await using var db = fx.NewDb();
        return await db.PosProducts.IgnoreQueryFilters().AsNoTracking().FirstAsync(p => p.Id == id);
    }

    async Task AddAgentAsync(Guid store, string device, params Guid[] chips)
    {
        await using var db = fx.NewDb();
        db.PosPrintAgents.Add(new PosPrintAgent
        {
            Id = Guid.NewGuid(), StoreId = store, DeviceId = device,
            AssignedPrinterIdsJson = JsonSerializer.Serialize(chips),
            IsOnline = true, LastHeartbeatAt = DateTime.UtcNow, IsActive = true,
        });
        await db.SaveChangesAsync();
    }

    async Task<ActionResult<AppResponse<object>>> ShareAsync(Guid store, Guid local, string device,
        bool replace = true, List<Guid>? deviceKitchen = null, params string[] types)
    {
        await using var db = fx.NewDb();
        return await Ctrl(db, store).ShareLocal(local,
            new PosPrintersController.ShareLocalPrinterDto(device, [.. types], replace, deviceKitchen));
    }

    [Fact]
    public async Task Share_as_kitchen_creates_linked_cloud_printer_moves_products_and_joins_agent()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var local = await AddLocalAsync(store, "dev-a", PosPrinterConnectionType.Sunmi);
        var assigned = await fx.AddProductAsync(store, "Cà phê", PosProductType.Goods, 0, 0, 20000,
            p => p.DefaultPrinterId = local);
        var deviceOnly = await fx.AddProductAsync(store, "Trà", PosProductType.Goods, 0, 0, 20000);
        var other = await AddCloudAsync(store, "Bếp 2", PosPrintDocumentType.KitchenSlip);
        var stolen = await fx.AddProductAsync(store, "Phở", PosProductType.Goods, 0, 0, 50000,
            p => p.DefaultPrinterId = other);
        await AddAgentAsync(store, "dev-a");

        var data = Data(await ShareAsync(store, local, "dev-a", deviceKitchen: [deviceOnly.Id, stolen.Id],
            types: "KitchenSlip"));
        var cloud = data.GetProperty("cloudPrinterId").GetGuid();

        var twin = await PrinterAsync(cloud);
        Assert.False(twin.IsDeviceLocal);
        Assert.True(twin.RequiresAgent);
        Assert.Equal(local, twin.SharedFromPrinterId);
        Assert.Equal("dev-a", twin.OwnerDeviceId);
        Assert.True(twin.CutPerItem); // chép thiết lập in từ bản nội bộ
        Assert.Equal([PosPrintDocumentType.KitchenSlip, PosPrintDocumentType.KitchenVoid], await RolesOfAsync(cloud));

        Assert.Equal(cloud, (await ProductAsync(assigned.Id)).DefaultPrinterId);
        Assert.Equal(cloud, (await ProductAsync(deviceOnly.Id)).DefaultPrinterId);
        // Món của máy bếp khác: không giành.
        Assert.Equal(other, (await ProductAsync(stolen.Id)).DefaultPrinterId);

        await using var db = fx.NewDb();
        var agent = await db.PosPrintAgents.AsNoTracking().FirstAsync(a => a.StoreId == store && a.DeviceId == "dev-a");
        Assert.Contains(cloud, JsonSerializer.Deserialize<List<Guid>>(agent.AssignedPrinterIdsJson)!);
    }

    [Fact]
    public async Task Share_as_invoice_replaces_other_shared_invoice_printers_only()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var local = await AddLocalAsync(store, "dev-a", PosPrinterConnectionType.Sunmi);
        var oldInvoice = await AddCloudAsync(store, "Quầy cũ", PosPrintDocumentType.SaleInvoice,
            PosPrintDocumentType.EndOfDayReport);
        var otherDeviceLocal = await AddLocalAsync(store, "dev-b", PosPrinterConnectionType.Sunmi);
        await using (var db = fx.NewDb())
        {
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(), StoreId = store, PrinterId = otherDeviceLocal,
                DocumentType = PosPrintDocumentType.SaleInvoice, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        var data = Data(await ShareAsync(store, local, "dev-a", types: "SaleInvoice"));
        var cloud = data.GetProperty("cloudPrinterId").GetGuid();

        Assert.Equal([PosPrintDocumentType.SaleInvoice], await RolesOfAsync(cloud));
        // Máy cũ mất vai Hóa đơn, giữ vai khác.
        Assert.Equal([PosPrintDocumentType.EndOfDayReport], await RolesOfAsync(oldInvoice));
        Assert.Contains("Quầy cũ", data.GetProperty("replacedPrinters").EnumerateArray().Select(x => x.GetString()));
        // Máy nội bộ thiết bị khác (vai trò do thiết bị đó tự đồng bộ) không đụng.
        Assert.Equal([PosPrintDocumentType.SaleInvoice], await RolesOfAsync(otherDeviceLocal));
    }

    [Fact]
    public async Task Stop_sharing_keeps_guid_and_products_then_reshare_revives_same_printer()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var local = await AddLocalAsync(store, "dev-a", PosPrinterConnectionType.Lan, "Bếp LAN", "10.0.0.9", "xprinter");
        var dish = await fx.AddProductAsync(store, "Cơm", PosProductType.Goods, 0, 0, 30000,
            p => p.DefaultPrinterId = local);
        await AddAgentAsync(store, "dev-a");

        var cloud = Data(await ShareAsync(store, local, "dev-a", types: "KitchenSlip"))
            .GetProperty("cloudPrinterId").GetGuid();
        Assert.Equal(cloud, (await ProductAsync(dish.Id)).DefaultPrinterId);

        var stop = Data(await ShareAsync(store, local, "dev-a"));
        Assert.True(stop.GetProperty("stopped").GetBoolean());
        var off = await PrinterAsync(cloud);
        Assert.False(off.IsActive);
        Assert.Null(off.Deleted);
        Assert.Empty(await RolesOfAsync(cloud));
        // Món về bản nội bộ — thiết bị vẫn in món đó ở máy mình.
        Assert.Equal(local, (await ProductAsync(dish.Id)).DefaultPrinterId);
        await using (var db = fx.NewDb())
        {
            var agent = await db.PosPrintAgents.AsNoTracking().FirstAsync(a => a.StoreId == store);
            Assert.DoesNotContain(cloud, JsonSerializer.Deserialize<List<Guid>>(agent.AssignedPrinterIdsJson)!);
        }

        var again = Data(await ShareAsync(store, local, "dev-a", types: "KitchenSlip"))
            .GetProperty("cloudPrinterId").GetGuid();
        Assert.Equal(cloud, again);
        Assert.True((await PrinterAsync(cloud)).IsActive);
        Assert.Equal(cloud, (await ProductAsync(dish.Id)).DefaultPrinterId);
    }

    [Fact]
    public async Task Share_from_other_device_is_rejected()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var local = await AddLocalAsync(store, "dev-a", PosPrinterConnectionType.Sunmi);
        var res = await ShareAsync(store, local, "dev-b", types: "SaleInvoice");
        Assert.IsType<BadRequestObjectResult>(res.Result);
    }

    [Fact]
    public async Task Label_share_on_label_printer_adds_barcode_role_and_moves_label_lane()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var local = await AddLocalAsync(store, "dev-a", PosPrinterConnectionType.Lan, "Tem", "10.0.0.7", "label");
        var cup = await fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 0, 0, 30000,
            p => p.DefaultLabelPrinterId = local);

        var cloud = Data(await ShareAsync(store, local, "dev-a", types: ["KitchenLabel", "SaleInvoice"]))
            .GetProperty("cloudPrinterId").GetGuid();
        // Máy tem không nhận vai Hóa đơn.
        Assert.Equal([PosPrintDocumentType.BarcodeLabel, PosPrintDocumentType.KitchenLabel], await RolesOfAsync(cloud));
        Assert.Equal(cloud, (await ProductAsync(cup.Id)).DefaultLabelPrinterId);
    }

    [Fact]
    public async Task Agent_offline_keeps_chips_and_orphan_cleanup_keeps_shared_printer()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var localA = await AddLocalAsync(store, "dev-a", PosPrinterConnectionType.Lan, "Hóa đơn", "10.0.0.5", "xprinter");
        var localB = await AddLocalAsync(store, "dev-b", PosPrinterConnectionType.Lan, "Bếp", "10.0.0.6", "xprinter");
        var dish = await fx.AddProductAsync(store, "Bún", PosProductType.Goods, 0, 0, 30000,
            p => p.DefaultPrinterId = localB);
        await AddAgentAsync(store, "dev-a");
        await AddAgentAsync(store, "dev-b");
        var cloudA = Data(await ShareAsync(store, localA, "dev-a", types: "SaleInvoice")).GetProperty("cloudPrinterId").GetGuid();
        var cloudB = Data(await ShareAsync(store, localB, "dev-b", types: "KitchenSlip")).GetProperty("cloudPrinterId").GetGuid();
        // Bản cloud quá 3 phút tuổi (lượt dọn bỏ qua máy vừa tạo).
        await using (var db = fx.NewDb())
        {
            await db.PosStorePrinters.IgnoreQueryFilters()
                .Where(p => p.Id == cloudA || p.Id == cloudB)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.CreatedAt, DateTime.UtcNow.AddHours(-1)));
        }

        // B đăng xuất (đổi ca).
        await using (var db = fx.NewDb())
            await Svc(db).MarkAgentOfflineAsync(store, "dev-b");

        await using (var db = fx.NewDb())
        {
            var agentB = await db.PosPrintAgents.AsNoTracking().FirstAsync(a => a.StoreId == store && a.DeviceId == "dev-b");
            Assert.False(agentB.IsOnline);
            Assert.Contains(cloudB, JsonSerializer.Deserialize<List<Guid>>(agentB.AssignedPrinterIdsJson)!);
        }

        // «In thử» ở Mẫu in từng tự gọi lượt dọn này → xóa máy bếp của B + món gán.
        await using (var db = fx.NewDb())
            await Ctrl(db, store).CleanupAgentOrphanPrinters();

        var b = await PrinterAsync(cloudB);
        Assert.Null(b.Deleted);
        Assert.True(b.IsActive);
        Assert.Equal(cloudB, (await ProductAsync(dish.Id)).DefaultPrinterId);
        Assert.Equal([PosPrintDocumentType.KitchenSlip, PosPrintDocumentType.KitchenVoid], await RolesOfAsync(cloudB));
    }

    [Fact]
    public async Task Kitchen_job_to_offline_device_printer_is_not_redirected_to_other_counter()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var localB = await AddLocalAsync(store, "dev-b", PosPrinterConnectionType.Lan, "Bếp", "10.0.0.6", "xprinter");
        var bar = await AddCloudAsync(store, "Quầy bar", PosPrintDocumentType.KitchenSlip);
        await AddAgentAsync(store, "dev-a", bar);
        await AddAgentAsync(store, "dev-b");
        var cloudB = Data(await ShareAsync(store, localB, "dev-b", types: "KitchenSlip")).GetProperty("cloudPrinterId").GetGuid();
        await using (var db = fx.NewDb())
            await Svc(db).MarkAgentOfflineAsync(store, "dev-b");

        await using var db2 = fx.NewDb();
        var job = await Svc(db2).EnqueueJobAsync(new EnqueuePrintJobRequest(
            store, PosPrintDocumentType.KitchenSlip, PosPrintPayloadFormat.EscPosBase64,
            Convert.ToBase64String("bep"u8.ToArray()), 1, "HD-share-1", null, null, "test",
            PrinterIdOverride: cloudB));
        Assert.Equal(cloudB, job.PrinterId);
    }

    [Fact]
    public async Task Share_does_not_adopt_admin_cloud_printer_on_same_lan_port()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var local = await AddLocalAsync(store, "dev-a", PosPrinterConnectionType.Lan,
            name: "[Nội bộ] Máy LAN", lanHost: "192.168.1.77", brand: "xprinter");
        // Máy «Bếp» do quản trị tạo, cùng IP, không có chủ — không phải bản chia sẻ của dev-a.
        var admin = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosStorePrinters.Add(new PosStorePrinter
            {
                Id = admin, StoreId = store, Name = "Bếp", ConnectionType = PosPrinterConnectionType.Lan,
                LanHost = "192.168.1.77", LanPort = 9100, RequiresAgent = true, IsActive = true,
            });
            db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
            {
                Id = Guid.NewGuid(), StoreId = store, PrinterId = admin,
                DocumentType = PosPrintDocumentType.KitchenSlip, IsActive = true,
            });
            await db.SaveChangesAsync();
        }

        var cloud = Data(await ShareAsync(store, local, "dev-a", replace: false, types: "SaleInvoice"))
            .GetProperty("cloudPrinterId").GetGuid();
        Assert.NotEqual(admin, cloud);
        Assert.Contains(PosPrintDocumentType.KitchenSlip, await RolesOfAsync(admin));
        Assert.Null((await PrinterAsync(admin)).SharedFromPrinterId);

        Data(await ShareAsync(store, local, "dev-a", types: []));
        Assert.True((await PrinterAsync(admin)).IsActive);
        Assert.Contains(PosPrintDocumentType.KitchenSlip, await RolesOfAsync(admin));
        Assert.False((await PrinterAsync(cloud)).IsActive);
    }

    [Fact]
    public async Task Concurrent_share_creates_single_linked_cloud_printer()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var local = await AddLocalAsync(store, "dev-a", PosPrinterConnectionType.Sunmi);
        await Task.WhenAll(Enumerable.Range(0, 4).Select(_ =>
            ShareAsync(store, local, "dev-a", types: "KitchenSlip")));
        await using var db = fx.NewDb();
        var twins = await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking()
            .CountAsync(p => p.SharedFromPrinterId == local && p.Deleted == null);
        Assert.Equal(1, twins);
    }

    [Fact]
    public async Task Shared_twin_is_never_made_store_default()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var local = await AddLocalAsync(store, "dev-a", PosPrinterConnectionType.Sunmi);
        var cloud = Data(await ShareAsync(store, local, "dev-a", types: "SaleInvoice"))
            .GetProperty("cloudPrinterId").GetGuid();
        var twin = await PrinterAsync(cloud);
        Assert.False(twin.IsDefault);
        // Chỉ đúng vai trò đã chọn — không bị tự gán đủ loại chứng từ dù là máy cloud duy nhất.
        Assert.Equal([PosPrintDocumentType.SaleInvoice], await RolesOfAsync(cloud));
    }
}
