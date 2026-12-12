using ClosedXML.Excel;
using Xunit;
using ZKTecoADMS.Api.Controllers;

namespace ZKTecoADMS.Tests.Reports;

public class ReportExcelAutoFilterTests
{
    private static XLWorkbook Sheet(out IXLWorksheet ws, int headerRow, int dataRows, string? lastLabel)
    {
        var wb = new XLWorkbook();
        ws = wb.AddWorksheet("BC");
        ws.Cell(1, 1).Value = "Tiêu đề";
        ws.Cell(headerRow, 1).Value = "Ngày";
        ws.Cell(headerRow, 2).Value = "Doanh thu";
        ws.Cell(headerRow, 3).Value = "Số đơn";
        for (var i = 1; i <= dataRows; i++)
        {
            ws.Cell(headerRow + i, 1).Value = $"0{i}/12";
            ws.Cell(headerRow + i, 2).Value = 1000 * i;
            ws.Cell(headerRow + i, 3).Value = i;
        }
        if (lastLabel != null)
        {
            var r = headerRow + dataRows + 1;
            ws.Cell(r, 1).Value = lastLabel;
            ws.Cell(r, 2).Value = 999;
        }
        return wb;
    }

    [Fact]
    public void Filter_covers_header_and_data_but_not_total_row()
    {
        using var wb = Sheet(out var ws, 4, 3, "TỔNG CỘNG");
        ReportExcelLayout.FinishSheet(ws, 4);
        Assert.True(ws.AutoFilter.IsEnabled);
        Assert.Equal("A4:C7", ws.AutoFilter.Range.RangeAddress.ToString());
    }

    [Fact]
    public void Filter_includes_last_row_when_not_total()
    {
        using var wb = Sheet(out var ws, 4, 3, null);
        ReportExcelLayout.FinishSheet(ws, 4);
        Assert.Equal("A4:C7", ws.AutoFilter.Range.RangeAddress.ToString());
    }

    [Fact]
    public void Single_data_row_labelled_tong_is_still_filtered_as_data()
    {
        // Chỉ 1 dòng dưới tiêu đề: không coi là dòng tổng (giữ vùng lọc có dữ liệu).
        using var wb = Sheet(out var ws, 4, 0, "Tổng ca sáng");
        ReportExcelLayout.FinishSheet(ws, 4);
        Assert.Equal("A4:C5", ws.AutoFilter.Range.RangeAddress.ToString());
    }

    [Fact]
    public void No_filter_when_disabled_or_no_data()
    {
        using var wb = Sheet(out var ws, 4, 3, null);
        ReportExcelLayout.FinishSheet(ws, 4, autoFilter: false);
        Assert.False(ws.AutoFilter.IsEnabled);

        using var wb2 = Sheet(out var ws2, 4, 0, null);
        ReportExcelLayout.FinishSheet(ws2, 4);
        Assert.False(ws2.AutoFilter.IsEnabled);
    }

    [Fact]
    public void Saved_file_keeps_filter()
    {
        using var wb = Sheet(out var ws, 4, 2, "Tổng");
        ReportExcelLayout.FinishSheet(ws, 4);
        using var ms = new MemoryStream();
        wb.SaveAs(ms);
        ms.Position = 0;
        using var back = new XLWorkbook(ms);
        Assert.Equal("A4:C6", back.Worksheet(1).AutoFilter.Range.RangeAddress.ToString());
    }
}

public class ReportExcelAutoFilterLabelTests
{
    [Fact]
    public void Total_label_in_later_column_is_excluded()
    {
        using var wb = new XLWorkbook();
        var ws = wb.AddWorksheet("BC");
        ws.Cell(3, 1).Value = "Tổng gồm VAT"; ws.Cell(3, 2).Value = "Mã đơn";
        ws.Cell(4, 1).Value = 1000; ws.Cell(4, 2).Value = "HD1";
        ws.Cell(5, 1).Value = 2000; ws.Cell(5, 2).Value = "HD2";
        ws.Cell(6, 1).Value = 3000; ws.Cell(6, 2).Value = "TỔNG CỘNG";
        ReportExcelLayout.FinishSheet(ws, 3);
        Assert.Equal("A3:B5", ws.AutoFilter.Range.RangeAddress.ToString());
    }
}
