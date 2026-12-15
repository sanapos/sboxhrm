using ClosedXML.Excel;
using Microsoft.AspNetCore.Http;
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
/// Lỗi nhỏ phía máy in: gửi lại lệnh mà máy in của lệnh cũ đã xóa → thông báo rõ (không phải «Sequence contains no
/// elements»); nhập Excel gán máy in khi có 2 máy trùng tên không còn 500.
/// </summary>
[Collection("pos-pg")]
public class PosPrintSmallFixTests(PosPgFixture fx)
{
    bool NoDb => fx.ConnectionString == null;

    static PosPrintJobsController Jobs(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosPrintJobsController(db,
            new PosPrintDispatchService(db, new PosPrintDispatchTests.NullHub(), NullLogger<PosPrintDispatchService>.Instance),
            null!), store);

    [Fact]
    public async Task Resend_after_printer_deleted_returns_clear_message()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        var printer = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosStorePrinters.Add(new PosStorePrinter
            {
                Id = printer, StoreId = store, Name = "Bếp cũ", ConnectionType = PosPrinterConnectionType.Lan,
                LanHost = "10.3.0.1", IsActive = true,
            });
            db.PosPrintAgents.Add(new PosPrintAgent
            {
                Id = Guid.NewGuid(), StoreId = store, DeviceId = "agent-x", AssignedPrinterIdsJson = $"[\"{printer}\"]",
                IsOnline = true, LastHeartbeatAt = DateTime.UtcNow, IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        var key = "cr-del-" + Guid.NewGuid().ToString("N")[..12];
        var dto = new PosPrintJobsController.CreateJobDto(
            nameof(PosPrintDocumentType.KitchenSlip), nameof(PosPrintPayloadFormat.KitchenSlipJson),
            "{\"lines\":[]}", 1, "R-DEL", null, printer, key);
        await using (var db = fx.NewDb())
            Assert.IsType<OkObjectResult>((await Jobs(db, store).Create(dto)).Result);

        await using (var db = fx.NewDb())
        {
            var now = DateTime.UtcNow;
            await db.PosStorePrinters.Where(p => p.Id == printer)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.Deleted, now).SetProperty(p => p.IsActive, false));
            await db.PosPrintJobs.Where(j => j.StoreId == store)
                .ExecuteUpdateAsync(s => s.SetProperty(j => j.Status, PosPrintJobStatus.Cancelled)
                    .SetProperty(j => j.ErrorCode, "PRINTER_DELETED"));
        }

        await using (var db = fx.NewDb())
        {
            var res = Assert.IsType<BadRequestObjectResult>((await Jobs(db, store).Create(dto)).Result);
            var msg = ((AppResponse<object>)res.Value!).Message;
            Assert.Contains("Bếp cũ", msg);
            Assert.Contains("chọn máy in khác", msg);
        }
    }

    static IFormFile Xlsx(Action<XLWorkbook> build)
    {
        using var wb = new XLWorkbook();
        build(wb);
        var ms = new MemoryStream();
        wb.SaveAs(ms);
        ms.Position = 0;
        return new FormFile(ms, 0, ms.Length, "file", "mayin.xlsx") { Headers = new HeaderDictionary() };
    }

    [Fact]
    public async Task Excel_import_with_duplicate_printer_names_does_not_fail()
    {
        if (NoDb) return;
        var store = await fx.NewStoreAsync();
        Guid shared = Guid.NewGuid(), local = Guid.NewGuid(), barA = Guid.NewGuid(), barB = Guid.NewGuid();
        await using (var db = fx.NewDb())
        {
            db.PosStorePrinters.AddRange(
                // Bản dùng chung + bản nội bộ của cùng máy «Bếp» → dùng bản dùng chung.
                new PosStorePrinter { Id = shared, StoreId = store, Name = "Bếp", IsActive = true },
                new PosStorePrinter { Id = local, StoreId = store, Name = "Bếp", IsActive = true, IsDeviceLocal = true, OwnerDeviceId = "pos-1" },
                // Hai máy dùng chung trùng tên → không đoán, báo rõ.
                new PosStorePrinter { Id = barA, StoreId = store, Name = "Bar", IsActive = true },
                new PosStorePrinter { Id = barB, StoreId = store, Name = "bar ", IsActive = true });
            await db.SaveChangesAsync();
        }
        var pho = await fx.AddProductAsync(store, "Phở", PosProductType.Goods, 10, 0, 50000);
        var beer = await fx.AddProductAsync(store, "Bia", PosProductType.Goods, 10, 0, 20000);
        var file = Xlsx(wb =>
        {
            var ws = wb.Worksheets.Add("Sản phẩm");
            ws.Cell(1, 1).Value = "Mã hàng";
            ws.Cell(1, 2).Value = "Tên hàng";
            ws.Cell(1, 3).Value = "Máy in (tên)";
            ws.Cell(2, 1).Value = pho.ProductCode;
            ws.Cell(2, 2).Value = "Phở";
            ws.Cell(2, 3).Value = "Bếp";
            ws.Cell(3, 1).Value = beer.ProductCode;
            ws.Cell(3, 2).Value = "Bia";
            ws.Cell(3, 3).Value = "Bar";
        });

        await using (var db = fx.NewDb())
        {
            var res = await PosPgFixture.As(new PosProductPrinterController(db), store).ImportExcel(file);
            var ok = Assert.IsType<OkObjectResult>(res.Result);
            var errors = System.Text.Json.JsonSerializer.Serialize(((AppResponse<object>)ok.Value!).Data);
            Assert.Contains("cùng tên", System.Text.RegularExpressions.Regex.Unescape(errors));
        }
        await using (var db = fx.NewDb())
        {
            Assert.Equal(shared, (await db.PosProducts.AsNoTracking().FirstAsync(p => p.Id == pho.Id)).DefaultPrinterId);
            Assert.Null((await db.PosProducts.AsNoTracking().FirstAsync(p => p.Id == beer.Id)).DefaultPrinterId);
        }
    }
}
