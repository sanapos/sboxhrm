using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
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
/// Màn gán món cho máy in tìm không dấu như màn bán: gõ «tra sua» ra «Trà sữa» (T1 21/12: ra 0 món).
/// </summary>
[Collection("pos-pg")]
public class PosPrinterProductSearchTests(PosPgFixture fx)
{
    bool NoDb => fx.ConnectionString == null;

    static PosPrintersController Ctrl(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosPrintersController(db,
            new PosPrintDispatchService(db, new PosPrintDispatchTests.NullHub(), NullLogger<PosPrintDispatchService>.Instance),
            NullLogger<PosPrintersController>.Instance), store);

    static List<string> Names(ActionResult<AppResponse<object>> res)
    {
        var body = (res.Result as OkObjectResult)?.Value as AppResponse<object>;
        Assert.NotNull(body);
        var json = JsonSerializer.SerializeToElement(body!.Data);
        return json.GetProperty("items").EnumerateArray().Select(i => i.GetProperty("Name").GetString()!).ToList();
    }

    [Fact]
    public async Task Tim_khong_dau_o_ca_hai_danh_sach_gan_mon()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var printer = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosStorePrinters.Add(new PosStorePrinter
            {
                Id = printer, StoreId = store, Name = "Bếp", ConnectionType = PosPrinterConnectionType.Lan,
                LanHost = "10.3.0.1", LanPort = 9100, IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        await fx.AddProductAsync(store, "Trà sữa trân châu", PosProductType.Goods, 10, 0, 30000, p => p.DefaultPrinterId = printer);
        await fx.AddProductAsync(store, "Đậu phộng", PosProductType.Goods, 10, 0, 20000, p => p.DefaultPrinterId = printer);

        await using (var db = fx.NewDb())
        {
            Assert.Equal(["Trà sữa trân châu"],
                Names(await Ctrl(db, store).GetPrinterProducts(printer, search: "tra sua", assignedOnly: true)));
            Assert.Equal(["Đậu phộng"],
                Names(await Ctrl(db, store).GetProductAssignmentProducts(search: "DAU PHONG", categoryId: null)));
        }
    }
}
