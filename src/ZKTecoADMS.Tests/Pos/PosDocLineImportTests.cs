using ClosedXML.Excel;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Interceptors;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Nhập / xuất dòng hàng chứng từ kho: đối chiếu mã (mã hàng, mã vạch, SKU biến thể, mã vạch ĐVT), tồn theo chi nhánh,
/// đọc Excel kiểu Việt Nam, file mẫu, xuất phiếu rồi đọc lại ra đúng dòng, chặn trùng hóa đơn đầu vào, sao chép phiếu
/// không mang hóa đơn / seri, giá nhập gần nhất, gợi ý chuyển kho, nhập tồn đầu kỳ (thử / thật).
/// </summary>
[Collection("pos-pg")]
public class PosDocLineImportTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    sealed record Shop(Guid Store, Guid Hq, Guid B);

    async Task<Shop> ShopAsync()
    {
        var store = await Fx.NewStoreAsync();
        var hq = Guid.NewGuid();
        var b = Guid.NewGuid();
        await using var db = Fx.NewDb();
        db.Branches.AddRange(
            new Branch { Id = hq, StoreId = store, Code = "HQ", Name = "Trụ sở", IsHeadquarter = true, IsActive = true },
            new Branch { Id = b, StoreId = store, Code = "B", Name = "Chi nhánh B", IsActive = true });
        await db.SaveChangesAsync();
        return new Shop(store, hq, b);
    }

    static BranchContext Ctx(Shop s, Guid? current = null) => new()
    {
        StoreUsesBranches = true, HeadquarterBranchId = s.Hq, CurrentBranchId = current ?? s.Hq,
    };

    ZKTecoDbContext DbWithInterceptor(IBranchContext ctx) => new(new DbContextOptionsBuilder<ZKTecoDbContext>()
        .UseNpgsql(Fx.ConnectionString!)
        .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking)
        .AddInterceptors(new BranchStockInterceptor(ctx))
        .Options);

    static T WithBranch<T>(T controller, Guid store, IBranchContext? ctx) where T : ControllerBase
    {
        PosPgFixture.As(controller, store);
        if (ctx != null)
        {
            var services = new ServiceCollection();
            services.AddSingleton(ctx);
            controller.ControllerContext.HttpContext.RequestServices = services.BuildServiceProvider();
        }
        return controller;
    }

    static PosDocLinesController Lines(ZKTecoDbContext db, Guid store, IBranchContext? ctx = null) =>
        WithBranch(new PosDocLinesController(db), store, ctx);

    static PosInventoryDocExportController Export(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosInventoryDocExportController(db), store);

    static PosPurchaseReceiptsController Receipts(ZKTecoDbContext db, Guid store) =>
        PosPgFixture.As(new PosPurchaseReceiptsController(db, null!), store);

    static IFormFile FormFile(byte[] bytes, string name)
    {
        var ms = new MemoryStream(bytes);
        return new FormFile(ms, 0, bytes.Length, "file", name)
        {
            Headers = new HeaderDictionary(),
            ContentType = name.EndsWith(".csv") ? "text/csv" : PosDocLineExcel.XlsxMime,
        };
    }

    static PosDocLineInput In(int row, string code, decimal? qty, string? variant = null, string? unit = null,
        decimal? price = null) =>
        new(row, code, variant, unit, qty, price, null, null, null, null, null, null, null);

    async Task<Guid> SupplierAsync(Guid store)
    {
        await using var db = Fx.NewDb();
        var s = new PosSupplier
        {
            Id = Guid.NewGuid(), StoreId = store, SupplierCode = "NCC" + Guid.NewGuid().ToString("N")[..4],
            Name = "NCC test", IsActive = true,
        };
        db.PosSuppliers.Add(s);
        await db.SaveChangesAsync();
        return s.Id;
    }

    async Task<PosPurchaseReceiptsController.ReceiptDto> ReceiveAsync(Guid store, Guid? supplier, bool complete,
        string? invoiceNo, string? serial, params PosPurchaseReceiptsController.ReceiptLineInput[] lines)
    {
        await using var db = Fx.NewDb();
        return Data(await Receipts(db, store).Create(new PosPurchaseReceiptsController.SaveReceiptDto(
            supplier, null, invoiceNo, null, 0, false, 0, 0, null, null, complete, null, "Tiền mặt", [.. lines],
            InputInvoiceSerial: serial)));
    }

    static PosPurchaseReceiptsController.ReceiptLineInput RLine(Guid productId, decimal qty, decimal price,
        string? unit = null, Guid? variantId = null, List<string>? serials = null) =>
        new(productId, variantId, qty, price, 0, 0, false, true, unit, null, SerialNumbers: serials);

    async Task<(PosProduct Shirt, PosProductVariant L, PosProductVariant M)> ShirtAsync(Guid store)
    {
        var shirt = await Fx.AddProductAsync(store, "Áo thun", PosProductType.Goods, 7, 50000, 100000);
        var l = new PosProductVariant
        {
            Id = Guid.NewGuid(), StoreId = store, ProductId = shirt.Id, SkuCode = "AO-L" + Guid.NewGuid().ToString("N")[..4],
            Name = "Size L", AttributeJson = "{\"Size\":\"L\"}", CostPrice = 50000, BasePrice = 100000, OnHandQty = 4,
            IsActive = true,
        };
        var m = new PosProductVariant
        {
            Id = Guid.NewGuid(), StoreId = store, ProductId = shirt.Id, SkuCode = "AO-M" + Guid.NewGuid().ToString("N")[..4],
            Name = "Size M", AttributeJson = "{\"Size\":\"M\"}", CostPrice = 50000, BasePrice = 100000, OnHandQty = 3,
            IsActive = true,
        };
        await using var db = Fx.NewDb();
        db.PosProductVariants.AddRange(l, m);
        await db.SaveChangesAsync();
        return (shirt, l, m);
    }

    // ═══════════════ Đối chiếu ═══════════════

    [Fact]
    public async Task Doi_chieu_theo_ma_hang_ma_vach_sku_bien_the_va_ma_vach_dvt()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var milk = await Fx.AddProductAsync(store, "Sữa hộp", PosProductType.Goods, 48, 7000, 10000,
            p => p.Barcode = "8935049500013");
        await using (var db = Fx.NewDb())
        {
            db.PosProductUnits.Add(new PosProductUnit
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = milk.Id, UnitName = "Thùng", ConversionRate = 24,
                Barcode = "18935049500010", IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        var (shirt, l, _) = await ShirtAsync(store);
        var gone = await Fx.AddProductAsync(store, "Hàng cũ", PosProductType.Goods, 0, 0, 0, p => p.Deleted = DateTime.UtcNow);
        var svc = await Fx.AddProductAsync(store, "Dịch vụ giặt", PosProductType.Service, 0, 0, 50000);

        await using var db2 = Fx.NewDb();
        var res = Data(await Lines(db2, store).Resolve(new PosDocLinesController.ResolveRequest("issue", null, null,
        [
            In(1, milk.ProductCode, 2),
            In(2, "8935049500013", 3),
            In(3, "18935049500010", 1),
            In(4, l.SkuCode, 1),
            In(5, shirt.ProductCode, 1, variant: "size l"),
            In(6, "KHONGCO", 1),
            In(7, gone.ProductCode, 1),
            In(8, shirt.ProductCode, 1),
            In(9, svc.ProductCode, 1),
            In(10, milk.ProductCode, 100),
        ])));

        var r = res.Lines.ToDictionary(x => x.Row);
        Assert.True(r[1].Ok);
        Assert.Equal(milk.Id, r[1].ProductId);
        Assert.Equal(48m, r[1].OnHand);
        Assert.True(r[2].Ok);
        Assert.Equal(milk.Id, r[2].ProductId);
        Assert.True(r[3].Ok);
        Assert.Equal("Thùng", r[3].UnitName);
        Assert.Equal(24m, r[3].ConversionRate);
        Assert.Equal(2m, r[3].OnHand);                 // 48 hộp = 2 thùng
        Assert.Equal(168000m, r[3].CostPrice);         // 7.000 × 24
        Assert.True(r[4].Ok);
        Assert.Equal(l.Id, r[4].VariantId);
        Assert.Equal(4m, r[4].OnHand);
        Assert.True(r[5].Ok);
        Assert.Equal(l.Id, r[5].VariantId);
        Assert.False(r[6].Ok);
        Assert.Contains("Không tìm thấy", r[6].Error);
        Assert.False(r[7].Ok);
        Assert.Contains("đã bị xóa", r[7].Error);
        Assert.False(r[8].Ok);                         // hàng có size phải chọn biến thể
        Assert.False(r[9].Ok);                         // dịch vụ không có định lượng → không xuất được
        Assert.True(r[10].Ok);
        Assert.Contains("Vượt tồn", r[10].Warning);
        Assert.Equal(6, res.OkCount);
        Assert.Equal(4, res.ErrorCount);
    }

    [Fact]
    public async Task Ton_theo_chi_nhanh_va_kiem_kho_tu_choi_hang_khong_quan_ly_ton()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var p = await Fx.AddProductAsync(s.Store, "Nước suối", PosProductType.Goods, 20, 3000, 5000);
        var svc = await Fx.AddProductAsync(s.Store, "Phí giao", PosProductType.Service, 0, 0, 10000);
        await using (var db = Fx.NewDb())
        {
            await BranchStockService.AddAtomicAsync(db, s.Store, s.B, p.Id, null, 6);
        }

        await using var db2 = Fx.NewDb();
        var atB = Data(await Lines(db2, s.Store, Ctx(s)).Resolve(
            new PosDocLinesController.ResolveRequest("transfer", s.B, null, [In(1, p.ProductCode, 8)])));
        Assert.Equal(6m, atB.Lines[0].OnHand);
        Assert.Contains("Vượt tồn", atB.Lines[0].Warning);
        var atHq = Data(await Lines(db2, s.Store, Ctx(s)).Resolve(
            new PosDocLinesController.ResolveRequest("transfer", s.Hq, null, [In(1, p.ProductCode, 8)])));
        Assert.Equal(14m, atHq.Lines[0].OnHand);       // trụ sở = 20 − 6
        Assert.Null(atHq.Lines[0].Warning);

        var count = Data(await Lines(db2, s.Store, Ctx(s)).Resolve(
            new PosDocLinesController.ResolveRequest("count", s.B, null, [In(1, p.ProductCode, 5), In(2, svc.ProductCode, 1)])));
        Assert.True(count.Lines[0].Ok);
        Assert.False(count.Lines[1].Ok);
        Assert.Contains("không quản lý tồn kho", count.Lines[1].Error);
    }

    // ═══════════════ Đọc Excel / CSV ═══════════════

    [Fact]
    public async Task Doc_excel_so_va_ngay_kieu_viet_nam()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = await Fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 0, 10000, 15000, x => x.AllowDecimalQty = true);
        var b = await Fx.AddProductAsync(store, "Kẹo", PosProductType.Goods, 0, 2000, 3000);

        byte[] bytes;
        using (var wb = new XLWorkbook())
        {
            var ws = wb.Worksheets.Add("Data");
            ws.Cell(1, 1).Value = "Danh sách nhập từ NCC";        // dòng tiêu đề nằm ở dòng 3
            ws.Cell(3, 1).Value = "MÃ HÀNG";
            ws.Cell(3, 2).Value = "Đơn vị tính";
            ws.Cell(3, 3).Value = "SL";
            ws.Cell(3, 4).Value = "Đơn giá";
            ws.Cell(3, 5).Value = "Hạn sử dụng";
            ws.Cell(3, 6).Value = "Ghi chú";
            ws.Cell(4, 1).SetValue(a.ProductCode);
            ws.Cell(4, 3).SetValue("1.234,5");
            ws.Cell(4, 4).SetValue("12.500");
            ws.Cell(4, 5).SetValue("25/12/2027");
            ws.Cell(4, 6).SetValue("lô đầu");
            ws.Cell(5, 1).SetValue(b.ProductCode);
            ws.Cell(5, 3).Value = 10;
            ws.Cell(5, 4).SetValue("2,500.75");
            ws.Cell(5, 5).Value = new DateTime(2028, 1, 31);
            ws.Cell(6, 1).SetValue(b.ProductCode);
            ws.Cell(6, 3).SetValue("mười");                    // không phải số → dòng lỗi
            ws.Cell(7, 1).SetValue(b.ProductCode);
            ws.Cell(7, 3).Value = 2;
            ws.Cell(7, 5).Value = 46000;                         // số sê-ri Excel 46000 = 09/12/2025
            using var ms = new MemoryStream();
            wb.SaveAs(ms);
            bytes = ms.ToArray();
        }

        await using var db = Fx.NewDb();
        var res = Data(await Lines(db, store).ParseExcel(FormFile(bytes, "nhap.xlsx"), "purchase", null, null, null));
        var r = res.Lines.ToDictionary(x => x.Row);
        Assert.Equal(4, r.Count);
        Assert.True(r[4].Ok);
        Assert.Equal(1234.5m, r[4].Qty);
        Assert.Equal(12500m, r[4].Price);
        Assert.Equal("2027-12-25", r[4].ExpiryDate);
        Assert.Equal("lô đầu", r[4].Note);
        Assert.True(r[5].Ok);
        Assert.Equal(10m, r[5].Qty);
        Assert.Equal(2500.75m, r[5].Price);
        Assert.Equal("2028-01-31", r[5].ExpiryDate);
        Assert.False(r[6].Ok);
        Assert.Contains("không phải số", r[6].Error);
        Assert.Equal("2025-12-09", r[7].ExpiryDate);
        Assert.Equal(2000m, r[7].Price);                 // nhập hàng không ghi giá → giá vốn

        // CSV dấu chấm phẩy (Excel tiếng Việt)
        var csv = System.Text.Encoding.UTF8.GetBytes($"Mã hàng;Số lượng\r\n{b.ProductCode};3\r\n");
        var res2 = Data(await Lines(db, store).ParseExcel(FormFile(csv, "kk.csv"), "count", null, null, null));
        Assert.Single(res2.Lines);
        Assert.Equal(2, res2.Lines[0].Row);
        Assert.Equal(3m, res2.Lines[0].Qty);

        // Không có dòng tiêu đề
        using var bad = new XLWorkbook();
        bad.Worksheets.Add("x").Cell(1, 1).Value = "abc";
        using var bms = new MemoryStream();
        bad.SaveAs(bms);
        Assert.NotNull(Error(await Lines(db, store).ParseExcel(FormFile(bms.ToArray(), "x.xlsx"), "count", null, null, null)));
    }

    [Fact]
    public void Doc_so_kieu_viet_nam()
    {
        Assert.Equal(12500m, PosDocLineExcel.ParseVnNumber("12.500").Value);
        Assert.Equal(1.5m, PosDocLineExcel.ParseVnNumber("1,5").Value);
        Assert.Equal(1234.5m, PosDocLineExcel.ParseVnNumber("1.234,5").Value);
        Assert.Equal(1234.5m, PosDocLineExcel.ParseVnNumber("1,234.5").Value);
        Assert.Equal(25000m, PosDocLineExcel.ParseVnNumber("25.000đ").Value);
        Assert.Equal(8m, PosDocLineExcel.ParseVnNumber("8%").Value);
        Assert.False(PosDocLineExcel.ParseVnNumber("abc").Ok);
        Assert.Equal(new DateTime(2026, 3, 5), PosDocLineExcel.ParseVnDate("05/03/2026").Value);
        Assert.Equal(new DateTime(2026, 3, 5), PosDocLineExcel.ParseVnDate("2026-03-05").Value);
        Assert.False(PosDocLineExcel.ParseVnDate("32/13/2026").Ok);
    }

    // ═══════════════ File mẫu ═══════════════

    [Fact]
    public async Task File_mau_theo_chung_tu()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await using var db = Fx.NewDb();
        foreach (var (purpose, cols) in new (string, string[])[]
                 {
                     ("count", ["Mã hàng", "Biến thể", "ĐVT", "Số lượng thực tế", "Ghi chú"]),
                     ("issue", ["Mã hàng", "Biến thể", "ĐVT", "Số lượng", "Ghi chú"]),
                     ("transfer", ["Mã hàng", "Biến thể", "ĐVT", "Số lượng"]),
                     ("purchase", ["Mã hàng", "Biến thể", "ĐVT", "Số lượng", "Đơn giá", "Chiết khấu", "VAT %", "Số lô", "NSX", "HSD", "Seri", "Ghi chú"]),
                 })
        {
            var file = Assert.IsType<FileContentResult>(await Lines(db, store).Template(purpose, null));
            Assert.Equal(PosDocLineExcel.XlsxMime, file.ContentType);
            using var wb = new XLWorkbook(new MemoryStream(file.FileContents));
            var ws = wb.Worksheet(1);
            Assert.Equal(cols, Enumerable.Range(1, cols.Length).Select(c => ws.Cell(1, c).GetString()).ToArray());
            Assert.True(ws.Cell(1, cols.Length + 1).IsEmpty());
            Assert.False(ws.Cell(2, 1).IsEmpty());
            Assert.False(ws.Cell(3, 1).IsEmpty());
            Assert.True(wb.Worksheets.Contains("HuongDan"));
            // File mẫu đọc lại được (2 dòng ví dụ, mã không có trong cửa hàng → lỗi «Không tìm thấy»).
            var parsed = PosDocLineExcel.Parse(file.FileContents, "mau.xlsx", purpose);
            Assert.Null(parsed.FatalError);
            Assert.Equal(2, parsed.Lines.Count);
        }
        Assert.IsType<BadRequestObjectResult>(await Lines(db, store).Template("abc", null));
    }

    // ═══════════════ Xuất phiếu → đọc lại ═══════════════

    static List<PosDocLineInput> Reparse(IActionResult r, string purpose)
    {
        var file = Assert.IsType<FileContentResult>(r);
        var parsed = PosDocLineExcel.Parse(file.FileContents, "x.xlsx", purpose);
        Assert.Null(parsed.FatalError);
        Assert.Empty(parsed.Errors);
        return parsed.Lines;
    }

    [Fact]
    public async Task Xuat_tung_loai_phieu_doc_lai_ra_dung_dong()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var a = await Fx.AddProductAsync(s.Store, "Gạo", PosProductType.Goods, 100, 15000, 20000);
        var (shirt, l, m) = await ShirtAsync(s.Store);
        var supplier = await SupplierAsync(s.Store);

        // Phiếu nhập (qua controller): 2 dòng, có HSD.
        PosPurchaseReceiptsController.ReceiptDto receipt;
        await using (var db = Fx.NewDb())
        {
            receipt = Data(await Receipts(db, s.Store).Create(new PosPurchaseReceiptsController.SaveReceiptDto(
                supplier, null, null, null, 0, false, 0, 0, null, null, false, null, "Tiền mặt",
                [
                    new(a.Id, null, 12, 14000, 0, 8, false, false, null, "ghi chú A", "L01", new DateTime(2026, 1, 1),
                        new DateTime(2027, 6, 30)),
                    new(shirt.Id, l.Id, 3, 48000, 0, 0, false, true, null, null),
                ])));
        }

        // Kiểm kho / xuất kho / trả NCC / chuyển kho: dựng thẳng trong CSDL.
        var countId = Guid.NewGuid();
        var issueId = Guid.NewGuid();
        var returnId = Guid.NewGuid();
        var transferId = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosStockCounts.Add(new PosStockCount
            {
                Id = countId, StoreId = s.Store, BranchId = s.Hq, CountNo = "KK0001", Name = "Kiểm tháng", IsActive = true,
                Lines =
                [
                    new PosStockCountLine { Id = Guid.NewGuid(), StoreId = s.Store, ProductId = a.Id, ProductName = a.Name, ProductCode = a.ProductCode, UnitName = "", CostPrice = 15000, SystemQty = 100, CountedQty = 97, IsActive = true },
                    new PosStockCountLine { Id = Guid.NewGuid(), StoreId = s.Store, ProductId = shirt.Id, VariantId = m.Id, ProductName = shirt.Name, CostPrice = 50000, SystemQty = 3, CountedQty = 4, IsActive = true },
                ],
            });
            db.PosStockIssues.Add(new PosStockIssue
            {
                Id = issueId, StoreId = s.Store, BranchId = s.Hq, IssueNo = "XH0001", Kind = PosStockIssueKind.Damage,
                Reason = "Hỏng", Status = PosStockIssueStatus.Completed, IsActive = true,
                Lines =
                [
                    new PosStockIssueLine { Id = Guid.NewGuid(), StoreId = s.Store, ProductId = a.Id, ProductName = a.Name, Qty = 2.5m, CostPrice = 15000, IsActive = true },
                    new PosStockIssueLine { Id = Guid.NewGuid(), StoreId = s.Store, ProductId = shirt.Id, VariantId = l.Id, ProductName = shirt.Name, Qty = 1, CostPrice = 50000, IsActive = true },
                ],
            });
            db.PosPurchaseReturns.Add(new PosPurchaseReturn
            {
                Id = returnId, StoreId = s.Store, BranchId = s.Hq, ReturnNo = "TH0001", SupplierId = supplier, IsActive = true,
                Lines =
                [
                    new PosPurchaseReturnLine { Id = Guid.NewGuid(), StoreId = s.Store, ProductId = a.Id, ProductName = a.Name, Qty = 4, CostPrice = 14000, LineTotal = 56000, IsActive = true },
                ],
            });
            db.PosStockTransfers.Add(new PosStockTransfer
            {
                Id = transferId, StoreId = s.Store, TransferNo = "CK0001", FromBranchId = s.Hq, ToBranchId = s.B,
                Lines =
                [
                    new PosStockTransferLine { Id = Guid.NewGuid(), ProductId = a.Id, ProductName = a.Name, Sku = a.ProductCode, Unit = a.BaseUnitName, Qty = 7 },
                    new PosStockTransferLine { Id = Guid.NewGuid(), ProductId = shirt.Id, VariantId = m.Id, ProductName = shirt.Name, Qty = 2 },
                ],
            });
            await db.SaveChangesAsync();
        }

        await using var db2 = Fx.NewDb();
        var x = Export(db2, s.Store);

        static Dictionary<string, PosDocLineInput> ByCode(List<PosDocLineInput> lines) => lines.ToDictionary(z => z.Code!);

        var rl = Reparse(await x.ExportOne("purchase-receipt", receipt.Id), "purchase");
        Assert.Equal(2, rl.Count);
        var ra = ByCode(rl)[a.ProductCode];
        Assert.Equal(12m, ra.Qty);
        Assert.Equal(14000m, ra.Price);
        Assert.Equal(8m, ra.VatRate);
        Assert.Equal("L01", ra.LotNo);
        Assert.Equal(new DateTime(2027, 6, 30), ra.ExpiryDate);
        Assert.Equal("ghi chú A", ra.Note);
        Assert.Equal(3m, ByCode(rl)[l.SkuCode].Qty);
        // Đọc lại khớp đúng hàng / biến thể.
        var res = Data(await Lines(db2, s.Store).Resolve(new PosDocLinesController.ResolveRequest("purchase", null, supplier, rl)));
        Assert.Equal(2, res.OkCount);
        Assert.Equal(l.Id, res.Lines.Single(z => z.Code == l.SkuCode).VariantId);

        var cl = ByCode(Reparse(await x.ExportOne("stock-count", countId), "count"));
        Assert.Equal(97m, cl[a.ProductCode].Qty);
        Assert.Equal(4m, cl[m.SkuCode].Qty);

        var il = ByCode(Reparse(await x.ExportOne("stock-issue", issueId), "issue"));
        Assert.Equal(2.5m, il[a.ProductCode].Qty);
        Assert.Equal(1m, il[l.SkuCode].Qty);

        var tl = Reparse(await x.ExportOne("purchase-return", returnId), "purchase-return");
        Assert.Single(tl);
        Assert.Equal(4m, tl[0].Qty);
        Assert.Equal(14000m, tl[0].Price);

        var trl = ByCode(Reparse(await x.ExportOne("transfer", transferId), "transfer"));
        Assert.Equal(7m, trl[a.ProductCode].Qty);
        Assert.Equal(2m, trl[m.SkuCode].Qty);

        // Danh sách theo ngày: mỗi dòng hàng một dòng, vẫn đọc lại được.
        var today = DateTime.UtcNow.AddHours(7).Date;
        var list = Reparse(await x.ExportList("stock-issue", today.AddDays(-1), today.AddDays(1), null, null, "damage", null), "issue");
        Assert.Equal(2, list.Count);
        Assert.IsType<BadRequestObjectResult>(await x.ExportList("stock-issue", null, null, null, null, null, null));

        // Kiểm kho: chủ cửa hàng thấy tồn sổ / lệch.
        var countFile = Assert.IsType<FileContentResult>(await x.ExportOne("stock-count", countId));
        using var wb = new XLWorkbook(new MemoryStream(countFile.FileContents));
        Assert.Contains(wb.Worksheet(1).CellsUsed(), c => c.GetString() == "Tồn sổ");
    }

    // ═══════════════ Báo cáo xuất hủy ═══════════════

    [Fact]
    public async Task Bao_cao_xuat_huy_theo_ly_do()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = await Fx.AddProductAsync(store, "Rau", PosProductType.Goods, 50, 10000, 15000);
        await using (var db = Fx.NewDb())
        {
            foreach (var (reason, qty, kind) in new[] { ("Hỏng", 3m, PosStockIssueKind.Damage), ("hỏng ", 2m, PosStockIssueKind.Damage),
                         ("Hết hạn", 1m, PosStockIssueKind.Damage), ("Bếp dùng", 4m, PosStockIssueKind.InternalUse) })
            {
                var issue = new PosStockIssue
                {
                    Id = Guid.NewGuid(), StoreId = store, IssueNo = "X" + Guid.NewGuid().ToString("N")[..6], Kind = kind,
                    Reason = reason, Status = PosStockIssueStatus.Completed, IsActive = true,
                };
                db.PosStockIssues.Add(issue);
                db.PosStockTransactions.Add(new PosStockTransaction
                {
                    Id = Guid.NewGuid(), StoreId = store, ProductId = a.Id, StockIssueId = issue.Id,
                    TransactionType = PosStockTransactionType.StockOut, QtyChange = -qty, QtyAfter = 0, UnitCost = 10000,
                    IsActive = true,
                });
            }
            await db.SaveChangesAsync();
        }
        await using var db2 = Fx.NewDb();
        var today = DateTime.UtcNow.AddHours(7).Date;
        var rep = Data(await Export(db2, store).IssueReport(today.AddDays(-1), today.AddDays(1), null, "damage", "reason"));
        Assert.Equal(6m, rep.TotalQty);
        Assert.Equal(60000m, rep.TotalValue);
        var hong = Assert.Single(rep.Rows, r => r.Label == "Hỏng");
        Assert.Equal(5m, hong.Qty);
        Assert.Equal(2, hong.Count);
        var all = Data(await Export(db2, store).IssueReport(today.AddDays(-1), today.AddDays(1), null, null, "product"));
        Assert.Equal(10m, all.TotalQty);
        Assert.IsType<FileContentResult>(await Export(db2, store).IssueReportExcel(today, today, null, null, "day"));
    }

    // ═══════════════ Nhập hàng: trùng hóa đơn, sao chép, giá gần nhất ═══════════════

    [Fact]
    public async Task Chan_trung_hoa_don_dau_vao_va_sao_chep_khong_mang_hoa_don()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = await Fx.AddProductAsync(store, "Dầu ăn", PosProductType.Goods, 0, 0, 50000);
        var sup = await SupplierAsync(store);
        var sup2 = await SupplierAsync(store);

        var first = await ReceiveAsync(store, sup, true, "0001234", "AA/26E", RLine(a.Id, 10, 40000));

        // Cùng NCC, cùng số + ký hiệu (khác hoa thường / khoảng trắng) → từ chối khi hoàn thành.
        await using (var db = Fx.NewDb())
        {
            var dup = await Receipts(db, store).Create(new PosPurchaseReceiptsController.SaveReceiptDto(
                sup, null, " 0001234 ", null, 0, false, 0, 0, null, null, true, null, "Tiền mặt", [RLine(a.Id, 1, 40000)],
                InputInvoiceSerial: "aa/26e"));
            Assert.Contains($"đã có ở phiếu {first.ReceiptNo}", Error(dup));
        }
        // Lưu tạm được; hoàn thành qua /complete thì bị chặn.
        var draft = await ReceiveAsync(store, sup, false, "0001234", "AA/26E", RLine(a.Id, 1, 40000));
        await using (var db = Fx.NewDb())
            Assert.Contains("đã có ở phiếu", Error(await Receipts(db, store).Complete(draft.Id)));
        // Khác ký hiệu / khác NCC → được.
        await ReceiveAsync(store, sup, true, "0001234", "BB/26E", RLine(a.Id, 1, 40000));
        await ReceiveAsync(store, sup2, true, "0001234", "AA/26E", RLine(a.Id, 1, 40000));

        // Sao chép: không mang số / ký hiệu hóa đơn.
        await using (var db = Fx.NewDb())
        {
            var copy = Data(await Receipts(db, store).Copy(first.Id));
            Assert.Null(copy.InputInvoiceNo);
            Assert.Null(copy.InputInvoiceSerial);
            Assert.Null(copy.InputInvoiceDate);
            Assert.Equal("Draft", copy.Status);
            Assert.Equal(10m, copy.Lines.Single().Qty);
        }
    }

    [Fact]
    public async Task Sao_chep_phieu_khong_mang_seri()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var phone = await Fx.AddProductAsync(store, "Điện thoại", PosProductType.Goods, 0, 0, 5000000, p => p.RequiresSerial = true);
        var src = await ReceiveAsync(store, null, false, null, null,
            RLine(phone.Id, 2, 4000000, serials: ["IMEI-A" + Guid.NewGuid().ToString("N")[..6], "IMEI-B" + Guid.NewGuid().ToString("N")[..6]]));
        await using var db = Fx.NewDb();
        var copy = Data(await Receipts(db, store).Copy(src.Id));
        Assert.True(copy.Lines.Single().SerialNumbers is null or { Count: 0 });
    }

    [Fact]
    public async Task Gia_nhap_gan_nhat_va_phieu_gan_nhat()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var a = await Fx.AddProductAsync(store, "Bia", PosProductType.Goods, 0, 0, 15000);
        await using (var db = Fx.NewDb())
        {
            db.PosProductUnits.Add(new PosProductUnit
            {
                Id = Guid.NewGuid(), StoreId = store, ProductId = a.Id, UnitName = "Thùng", ConversionRate = 24, IsActive = true,
            });
            await db.SaveChangesAsync();
        }
        var sup = await SupplierAsync(store);
        var sup2 = await SupplierAsync(store);
        await ReceiveAsync(store, sup, true, null, null, RLine(a.Id, 10, 10000));
        await Task.Delay(20);
        var last = await ReceiveAsync(store, sup, true, null, null, RLine(a.Id, 10, 11000), RLine(a.Id, 1, 252000, "Thùng"));
        await Task.Delay(20);
        await ReceiveAsync(store, sup2, true, null, null, RLine(a.Id, 5, 9000));
        await ReceiveAsync(store, sup, false, null, null, RLine(a.Id, 5, 1));        // phiếu tạm không tính

        await using var db2 = Fx.NewDb();
        var ctl = PosPgFixture.As(new PosPurchaseReceiptHelpersController(db2), store);
        var bySup = Data(await ctl.LastPrices(sup, $"{a.Id},{Guid.NewGuid()}"));
        Assert.Equal(2, bySup.Count);
        var unitRow = bySup.Single(r => r.UnitName == "Thùng");
        Assert.Equal(252000m, unitRow.Price);
        Assert.Equal(10500m, unitRow.BasePrice);
        Assert.Equal(last.Id, unitRow.ReceiptId);
        var baseRow = bySup.Single(r => r.UnitName != "Thùng");
        Assert.Equal(11000m, baseRow.Price);

        var any = Data(await ctl.LastPrices(null, a.Id.ToString()));
        Assert.Equal(9000m, any.Single(r => r.UnitName != "Thùng").Price);

        var lastReceipt = Data(await ctl.Last(sup));
        Assert.Equal(last.Id, lastReceipt!.Id);

        // Đối chiếu dòng nhập hàng không ghi giá → giá nhập gần nhất của NCC.
        var res = Data(await Lines(db2, store).Resolve(new PosDocLinesController.ResolveRequest("purchase", null, sup,
            [In(1, a.ProductCode, 2), In(2, a.ProductCode, 1, unit: "Thùng"), In(3, a.ProductCode, 1, price: 20000)])));
        Assert.Equal(11000m, res.Lines[0].Price);
        Assert.Equal(252000m, res.Lines[1].Price);
        Assert.Contains("lệch hơn 20%", res.Lines[2].Warning);
    }

    // ═══════════════ Gợi ý chuyển kho ═══════════════

    [Fact]
    public async Task Goi_y_chuyen_kho_theo_ton_toi_thieu()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var low = await Fx.AddProductAsync(s.Store, "Mì gói", PosProductType.Goods, 20, 3000, 5000, p => { p.MinStockQty = 5; p.MaxStockQty = 10; });
        var lowNoMax = await Fx.AddProductAsync(s.Store, "Nước mắm", PosProductType.Goods, 3, 3000, 5000, p => p.MinStockQty = 6);
        var enough = await Fx.AddProductAsync(s.Store, "Đường", PosProductType.Goods, 20, 3000, 5000, p => p.MinStockQty = 5);
        var emptyHq = await Fx.AddProductAsync(s.Store, "Muối", PosProductType.Goods, 1, 3000, 5000, p => p.MinStockQty = 5);
        await using (var db = Fx.NewDb())
        {
            await BranchStockService.AddAtomicAsync(db, s.Store, s.B, low.Id, null, 2);
            await BranchStockService.AddAtomicAsync(db, s.Store, s.B, enough.Id, null, 6);
            await BranchStockService.AddAtomicAsync(db, s.Store, s.B, emptyHq.Id, null, 1);
        }

        await using var db2 = Fx.NewDb();
        var ctl = PosPgFixture.As(new BranchOperationsController(db2, Ctx(s)), s.Store);
        var list = Data(await ctl.SuggestTransfer(s.Hq, s.B));
        Assert.Equal(2, list.Count);
        Assert.Equal(lowNoMax.Id, list[0].ProductId);   // tồn 0 / min 6 — thiếu nhất
        Assert.Equal(3m, list[0].SuggestQty);            // cần 6, kho đi chỉ còn 3
        var mi = list.Single(x => x.ProductId == low.Id);
        Assert.Equal(2m, mi.ToQty);
        Assert.Equal(18m, mi.FromQty);
        Assert.Equal(8m, mi.SuggestQty);                 // lên tới tồn tối đa 10
        Assert.DoesNotContain(list, x => x.ProductId == enough.Id || x.ProductId == emptyHq.Id);

        var same = await ctl.SuggestTransfer(s.Hq, s.Hq);
        var sameBody = (ZKTecoADMS.Application.Models.AppResponse<List<BranchOperationsController.TransferSuggestionDto>>)
            ((ObjectResult)same.Result!).Value!;
        Assert.False(sameBody.IsSuccess);
    }

    // ═══════════════ Tồn đầu kỳ ═══════════════

    static byte[] OpeningFile(params object?[][] rows)
    {
        using var wb = new XLWorkbook();
        var ws = wb.Worksheets.Add("TonDauKy");
        string[] head = ["Mã hàng", "Biến thể", "ĐVT", "Số lượng", "Giá vốn", "Số lô", "NSX", "HSD"];
        for (var c = 0; c < head.Length; c++) ws.Cell(1, c + 1).Value = head[c];
        for (var r = 0; r < rows.Length; r++)
            for (var c = 0; c < rows[r].Length; c++)
                switch (rows[r][c])
                {
                    case null: break;
                    case string sv: ws.Cell(r + 2, c + 1).SetValue(sv); break;
                    case int iv: ws.Cell(r + 2, c + 1).Value = iv; break;
                    case decimal dv: ws.Cell(r + 2, c + 1).Value = (double)dv; break;
                }
        using var ms = new MemoryStream();
        wb.SaveAs(ms);
        return ms.ToArray();
    }

    [Fact]
    public async Task Ton_dau_ky_thu_khong_ghi_that_ghi_ton_the_kho_chi_nhanh_va_lo()
    {
        if (NoDb) return;
        var s = await ShopAsync();
        var milk = await Fx.AddProductAsync(s.Store, "Sữa chua", PosProductType.Goods, 0, 0, 8000, p => p.TrackExpiry = true);
        var rice = await Fx.AddProductAsync(s.Store, "Gạo", PosProductType.Goods, 10, 1000, 2000);
        var (shirt, l, _) = await ShirtAsync(s.Store);
        var bytes = OpeningFile(
            [milk.ProductCode, null, null, 5, 2000, "L-SC1", "01/12/2026", "31/12/2027"],
            [rice.ProductCode, null, null, 10, 3000, null, null, null],
            [l.SkuCode, null, null, 2, null, null, null, null],
            ["KHONGCO", null, null, 1, null, null, null, null]);
        var ctx = Ctx(s);

        // Thử: không ghi gì.
        await using (var db = DbWithInterceptor(ctx))
        {
            var ctl = WithBranch(new PosOpeningStockController(db), s.Store, ctx);
            var dry = Data(await ctl.Import(FormFile(bytes, "tdk.xlsx"), s.B, dryRun: true));
            Assert.False(dry.Applied);
            Assert.Equal(3, dry.OkCount);
            Assert.Equal(1, dry.ErrorCount);
            // Chạy thật khi còn dòng lỗi mà không chọn bỏ qua → từ chối.
            Assert.NotNull(Error(await ctl.Import(FormFile(bytes, "tdk.xlsx"), s.B, dryRun: false)));
        }
        Assert.Equal(0m, await OnHandAsync(milk.Id));
        Assert.Equal(10m, await OnHandAsync(rice.Id));
        await using (var db = Fx.NewDb())
        {
            Assert.False(await db.PosStockTransactions.AnyAsync(t => t.StoreId == s.Store && t.ReferenceNo!.StartsWith("TDK")));
            Assert.False(await db.PosStockLots.AnyAsync(t => t.StoreId == s.Store));
        }

        // Thật (bỏ qua dòng lỗi).
        await using (var db = DbWithInterceptor(ctx))
        {
            var ctl = WithBranch(new PosOpeningStockController(db), s.Store, ctx);
            var res = Data(await ctl.Import(FormFile(bytes, "tdk.xlsx"), s.B, dryRun: false, skipErrors: true));
            Assert.True(res.Applied);
            Assert.Equal(s.B, res.BranchId);
        }
        Assert.Equal(5m, await OnHandAsync(milk.Id));
        Assert.Equal(20m, await OnHandAsync(rice.Id));
        await using (var db = Fx.NewDb())
        {
            Assert.Equal(2000m, (await db.PosProducts.FirstAsync(p => p.Id == rice.Id)).CostPrice);   // (10×1000 + 10×3000) / 20
            Assert.Equal(2000m, (await db.PosProducts.FirstAsync(p => p.Id == milk.Id)).CostPrice);
            Assert.Equal(6m, (await db.PosProductVariants.FirstAsync(v => v.Id == l.Id)).OnHandQty);
            Assert.Equal(9m, (await db.PosProducts.FirstAsync(p => p.Id == shirt.Id)).OnHandQty);       // cha = 6 + 3

            var tdk = await db.PosStockTransactions
                .Where(t => t.StoreId == s.Store && t.ReferenceNo!.StartsWith("TDK")).ToListAsync();
            Assert.Equal(3, tdk.Count);
            Assert.All(tdk, t => Assert.Equal(s.B, t.BranchId));
            var milkTx = tdk.Single(t => t.ProductId == milk.Id);
            Assert.Equal(5m, milkTx.QtyChange);
            Assert.Equal(2000m, milkTx.UnitCost);
            Assert.NotNull(milkTx.LotId);
            Assert.Equal(3000m, tdk.Single(t => t.ProductId == rice.Id).UnitCost);
            Assert.Equal(l.Id, tdk.Single(t => t.ProductId == shirt.Id).VariantId);

            var lot = await db.PosStockLots.SingleAsync(x => x.StoreId == s.Store);
            Assert.Equal(milk.Id, lot.ProductId);
            Assert.Equal("L-SC1", lot.LotNo);
            Assert.Equal(new DateTime(2027, 12, 31), lot.ExpiryDate);
            Assert.Equal(new DateTime(2026, 12, 1), lot.ManufactureDate);
            Assert.Equal(5m, lot.QtyOnHand);
            Assert.Equal(s.B, lot.BranchId);

            var atB = await BranchStockService.GetBranchQtyAsync(db, s.Store, s.B, s.Hq, [milk.Id, rice.Id, shirt.Id]);
            Assert.Equal(5m, atB.GetValueOrDefault((milk.Id, null)));
            Assert.Equal(10m, atB.GetValueOrDefault((rice.Id, null)));
            Assert.Equal(2m, atB.GetValueOrDefault((shirt.Id, l.Id)));
            var atHq = await BranchStockService.GetBranchQtyAsync(db, s.Store, s.Hq, s.Hq, [rice.Id]);
            Assert.Equal(10m, atHq.GetValueOrDefault((rice.Id, null)));                                  // trụ sở giữ nguyên
        }
    }

    [Fact]
    public async Task Ton_dau_ky_tu_choi_hang_seri_va_thieu_hsd()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var phone = await Fx.AddProductAsync(store, "Điện thoại", PosProductType.Goods, 0, 0, 1, p => p.RequiresSerial = true);
        var yog = await Fx.AddProductAsync(store, "Sữa chua", PosProductType.Goods, 0, 0, 1, p => p.TrackExpiry = true);
        var bytes = OpeningFile([phone.ProductCode, null, null, 1], [yog.ProductCode, null, null, 1]);
        await using var db = Fx.NewDb();
        var ctl = PosPgFixture.As(new PosOpeningStockController(db), store);
        var res = Data(await ctl.Import(FormFile(bytes, "tdk.xlsx"), null, dryRun: true));
        Assert.Equal(0, res.OkCount);
        Assert.Contains("seri", res.Rows[0].Error);
        Assert.Contains("HSD", res.Rows[1].Error);
    }
}
