using ClosedXML.Excel;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Ô công thức không kèm kết quả lưu sẵn (tệp do phần mềm khác / Google Sheets / script tạo ra, chưa từng mở bằng Excel): thư viện đọc
/// ra ô trống nên giá thành 0 mà không báo. Đánh dấu các ô đó để tự tính lại; ô đã có kết quả thì giữ nguyên số Excel đã tính.
/// </summary>
public static class PosExcelFormulaFix
{
    public static void EnsureFormulaResults(this XLWorkbook workbook)
    {
        foreach (var ws in workbook.Worksheets)
            foreach (var cell in ws.CellsUsed(c => c.HasFormula))
                try
                {
                    var v = cell.CachedValue;
                    if (v.IsBlank || (v.IsText && v.GetText().Length == 0)) cell.InvalidateFormula();
                }
                catch (Exception)
                {
                    // Công thức lạ — để nguyên, ô đó đọc như trống và nơi nhập báo giá không đọc được.
                }
    }
}
