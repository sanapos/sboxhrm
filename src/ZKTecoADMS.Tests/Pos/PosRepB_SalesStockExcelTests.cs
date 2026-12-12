using ClosedXML.Excel;
using Microsoft.AspNetCore.Mvc;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// File Excel dựng ở máy chủ (sales/export/excel, stock/export/excel): tổng cột khớp số trên màn hình,
/// tham số <c>columns</c> chọn / sắp cột.
/// HĐ1: 2 Trà sữa × 25.000 + 2 Bánh × 15.000 giảm đơn 5.000 → 75.000.
/// HĐ2: 4 Trà sữa × 25.000 giảm dòng 10.000 → 90.000. Giảm giá màn hình = 15.000.
/// </summary>
[Collection("pos-pg")]
public class PosRepB_SalesStockExcelTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static decimal N(object o, string name) =>
        Convert.ToDecimal(o.GetType().GetProperty(name)?.GetValue(o)
                          ?? throw new Xunit.Sdk.XunitException($"Thiếu trường {name}"));

    static (DateTime, DateTime) Today()
    {
        var d = DateTime.UtcNow.AddHours(7).Date;
        return (d, d);
    }

    static XLWorkbook Open(IActionResult r)
    {
        var file = Assert.IsType<FileContentResult>(r);
        return new XLWorkbook(new MemoryStream(file.FileContents));
    }

    /// <summary>Dòng tiêu đề cột = dòng đầu tiên có ô cột 1 bằng <paramref name="firstHeader"/>.</summary>
    static (int Row, List<string> Headers) HeaderRow(IXLWorksheet ws, string firstHeader)
    {
        for (var r = 1; r <= 30; r++)
        {
            if (ws.Cell(r, 1).GetString() != firstHeader) continue;
            var h = new List<string>();
            for (var c = 1; !ws.Cell(r, c).IsEmpty(); c++) h.Add(ws.Cell(r, c).GetString());
            return (r, h);
        }
        throw new Xunit.Sdk.XunitException("Không thấy dòng tiêu đề " + firstHeader);
    }

    static int TotalRow(IXLWorksheet ws, int from)
    {
        for (var r = from; r <= from + 500; r++)
            for (var c = 1; c <= 20; c++)
                if (ws.Cell(r, c).GetString() == "TỔNG CỘNG") return r;
        throw new Xunit.Sdk.XunitException("Không thấy dòng TỔNG CỘNG");
    }

    static decimal Col(IXLWorksheet ws, int row, List<string> headers, string header) =>
        (decimal)ws.Cell(row, headers.IndexOf(header) + 1).GetDouble();

    [Fact]
    public void Columns_nhan_chuoi_phay_lap_tham_so_bo_khoa_la_va_trung()
    {
        var keys = PosReportsController.SalesExcelColumnKeys;
        Assert.Equal(keys, PosReportsController.ResolveExcelColumns(null, keys));
        Assert.Equal(keys, PosReportsController.ResolveExcelColumns(["", "abc"], keys));
        Assert.Equal(["total", "orderNo", "vat"],
            PosReportsController.ResolveExcelColumns(["TOTAL, orderNo", "khong-co", "vat", "total"], keys));
    }

    [Fact]
    public async Task Excel_doanh_thu_tong_giam_gia_va_doanh_thu_khop_man_hinh()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var tra = await Fx.AddProductAsync(store, "Trà sữa", PosProductType.Goods, 100, 10000, 25000);
        var banh = await Fx.AddProductAsync(store, "Bánh", PosProductType.Goods, 100, 6000, 15000);
        await SellAsync(store, 5000, 0, (tra.Id, 2, 25000, null), (banh.Id, 2, 15000, null));
        await using (var db = Fx.NewDb())
        {
            Data(await Sales(db, store).CreateSale(new PosSalesController.CreateSaleDto(
                [new PosSalesController.SaleLineDto(tra.Id, 4, null, 25000, null, DiscountAmount: 10000)],
                0, 90000, "Chuyển khoản", null, null, null)));
        }
        var (from, to) = Today();

        object summary;
        await using (var db = Fx.NewDb())
            summary = Data(await Reports(db, store).GetSalesSummary(from, to, null));
        Assert.Equal(15000m, N(summary, "totalDiscount"));

        await using (var db = Fx.NewDb())
        {
            using var wb = Open(await Reports(db, store).ExportSalesExcel(from, to, null, null));
            var ws = wb.Worksheet("Doanh thu POS");
            var (hr, headers) = HeaderRow(ws, "STT");
            Assert.Equal(16, headers.Count);
            Assert.Equal(headers.Count, headers.Distinct().Count());
            var tr = TotalRow(ws, hr + 1);
            Assert.Equal(hr + 3, tr); // 2 đơn + dòng tổng
            // Trước đây cột Giảm giá chỉ có giảm cả đơn (5.000) — lệch ô Giảm giá 15.000 trên màn hình.
            Assert.Equal(N(summary, "totalDiscount"), Col(ws, tr, headers, "Giảm giá"));
            Assert.Equal(N(summary, "totalRevenue"), Col(ws, tr, headers, "Tổng (chưa VAT)"));
            // Tạm tính − Giảm giá = Tổng (chưa VAT) trên từng dòng.
            for (var r = hr + 1; r < tr; r++)
                Assert.Equal(Col(ws, r, headers, "Tạm tính") - Col(ws, r, headers, "Giảm giá"),
                    Col(ws, r, headers, "Tổng (chưa VAT)"));
            // Số để kiểu số (không phải chuỗi).
            Assert.Equal(XLDataType.Number, ws.Cell(hr + 1, headers.IndexOf("Tổng (chưa VAT)") + 1).DataType);
        }

        await using (var db = Fx.NewDb())
        {
            using var wb = Open(await Reports(db, store).ExportSalesExcel(from, to, null, ["orderNo,total", "discount"]));
            var ws = wb.Worksheet("Doanh thu POS");
            var (hr, headers) = HeaderRow(ws, "Mã đơn");
            Assert.Equal(["Mã đơn", "Tổng (chưa VAT)", "Giảm giá"], headers);
            var tr = TotalRow(ws, hr + 1);
            Assert.Equal("TỔNG CỘNG", ws.Cell(tr, 1).GetString());
            Assert.Equal(165000m, Col(ws, tr, headers, "Tổng (chưa VAT)"));
            Assert.Equal(15000m, Col(ws, tr, headers, "Giảm giá"));
        }
    }

    [Fact]
    public async Task Excel_ton_kho_co_dong_tong_khop_tong_quan_va_chon_cot()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        await Fx.AddProductAsync(store, "Gạo", PosProductType.Goods, 12.5m, 20000, 30000);
        await Fx.AddProductAsync(store, "Muối", PosProductType.Goods, 4, 5000, 8000);
        await Fx.AddProductAsync(store, "Đường", PosProductType.Goods, 0, 15000, 22000);

        object summary;
        await using (var db = Fx.NewDb())
            summary = Data(await Reports(db, store).GetStockSummary());

        await using (var db = Fx.NewDb())
        {
            using var wb = Open(await Reports(db, store).ExportStockExcel(null, null));
            var ws = wb.Worksheet("Ton kho POS");
            var (hr, headers) = HeaderRow(ws, "STT");
            Assert.Equal(12, headers.Count);
            var tr = TotalRow(ws, hr + 1);
            Assert.Equal(hr + 4, tr);
            Assert.Equal(N(summary, "totalQty"), Col(ws, tr, headers, "Tồn kho"));
            Assert.Equal(N(summary, "inventoryValue"), Col(ws, tr, headers, "Giá trị tồn"));
            Assert.Equal(12.5m * 20000 + 4 * 5000, Col(ws, tr, headers, "Giá trị tồn"));
        }

        await using (var db = Fx.NewDb())
        {
            using var wb = Open(await Reports(db, store).ExportStockExcel(null, "OutOfStock", null, ["name", "stockValue", "onHand"]));
            var ws = wb.Worksheet("Ton kho POS");
            var (hr, headers) = HeaderRow(ws, "Tên hàng");
            Assert.Equal(["Tên hàng", "Giá trị tồn", "Tồn kho"], headers);
            Assert.Equal("Đường", ws.Cell(hr + 1, 1).GetString());
            Assert.Equal("TỔNG CỘNG", ws.Cell(hr + 2, 1).GetString());
        }
    }
}
