using ClosedXML.Excel;
using ZKTecoADMS.Api.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosProductsController
{
    [HttpGet("export/excel")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportExcel(
        [FromQuery] string? search,
        [FromQuery] Guid? categoryId,
        [FromQuery] Guid? supplierId,
        [FromQuery] PosProductType? productType,
        [FromQuery] bool all = true)
    {
        var storeId = RequiredStoreId;
        var query = dbContext.PosProducts
            .AsNoTracking()
            .Include(p => p.Category)
            .Include(p => p.Brand)
            .Include(p => p.Supplier)
            .Include(p => p.DefaultPrinter)
            .Include(p => p.DefaultLabelPrinter)
            .Include(p => p.StorageLocation)
            .Where(p => p.StoreId == storeId && p.Deleted == null);

        if (!all)
        {
            query = query.Where(p => p.IsActive);
            if (!string.IsNullOrWhiteSpace(search))
            {
                var s = search.Trim().ToLower();
                query = query.Where(p =>
                    p.Name.ToLower().Contains(s) ||
                    p.ProductCode.ToLower().Contains(s) ||
                    (p.Barcode != null && p.Barcode.ToLower().Contains(s)));
            }
            if (categoryId.HasValue) query = query.Where(p => p.CategoryId == categoryId);
            if (supplierId.HasValue) query = query.Where(p => p.SupplierId == supplierId);
        }
        if (productType.HasValue) query = query.Where(p => p.ProductType == productType);

        var products = await query
            .OrderBy(p => p.ProductType)
            .ThenBy(p => p.ProductCode)
            .ThenBy(p => p.Name)
            .ToListAsync();
        // Không có quyền xem giá vốn → BỎ HẲN cột «Giá vốn» khỏi file. Trước đây cột vẫn có với giá trị 0,
        // nên người có quyền nhập lại chính file đó là xóa sạch giá vốn của cửa hàng.
        var includeCost = await CanViewCostAsync();

        var productIdsForDetail = products.Select(p => p.Id).ToList();
        var codeById = products.ToDictionary(p => p.Id, p => p.ProductCode);
        // Biến thể (size / màu) và đơn vị quy đổi — nạp trước để sheet hàng hóa ghi được cột «Giá size / ĐVT
        // khác»: trước đây sheet chính chỉ có MỘT giá (size mặc định), giá size L nằm ở sheet thứ 7 nên người
        // dùng tưởng file mất size.
        var variants = productIdsForDetail.Count == 0
            ? []
            : await dbContext.PosProductVariants
                .AsNoTracking()
                .Where(v => v.StoreId == storeId && v.Deleted == null &&
                            productIdsForDetail.Contains(v.ProductId))
                .OrderBy(v => v.SkuCode)
                .ToListAsync();
        var units = productIdsForDetail.Count == 0
            ? []
            : await dbContext.PosProductUnits
                .AsNoTracking()
                .Where(u => u.StoreId == storeId && u.Deleted == null &&
                            productIdsForDetail.Contains(u.ProductId))
                .OrderBy(u => u.ProductId)
                .ThenByDescending(u => u.IsBaseUnit)
                .ThenBy(u => u.ConversionRate)
                .ToListAsync();
        var otherPrices = BuildOtherPriceSummary(products, variants, units);
        var otherSizes = BuildOtherSizesCells(products, variants, units);
        var toppingTexts = await PosToppingGroupExcel.TextsAsync(dbContext, storeId);

        using var workbook = new XLWorkbook();
        var typesToWrite = productType.HasValue
            ? new[] { productType.Value }
            : new[]
            {
                PosProductType.Goods, PosProductType.Service, PosProductType.Combo,
                PosProductType.Material, PosProductType.Topping,
            };
        foreach (var type in typesToWrite)
        {
            var slice = products.Where(p => p.ProductType == type).ToList();
            WriteProductExportSheet(workbook, User, Request, type, slice, products.Count, includeCost, otherPrices,
                otherSizes, toppingTexts);
        }

        // Biến thể (size / màu) — sheet đứng ngay sau các sheet hàng (trước đây sau cả sheet Combo).
        {
            var ws = workbook.Worksheets.Add("BienThe");
            var headers = includeCost
                ? new[] { "Mã hàng", "Tên biến thể", "SKU", "Mã vạch", "Giá vốn", "Giá bán", "Tồn kho", "Đang KD" }
                : new[] { "Mã hàng", "Tên biến thể", "SKU", "Mã vạch", "Giá bán", "Tồn kho", "Đang KD" };
            ws.Cell(1, 1).Value =
                "SIZE / BIẾN THỂ — mỗi dòng một size (L, XL…) hoặc màu; size mặc định là «Giá bán» ở sheet hàng. "
                + "Thêm dòng mới = thêm size; «Tồn kho» chỉ dùng khi tạo mới";
            ws.Cell(1, 1).Style.Font.Bold = true;
            ReportExcelLayout.ApplyHeaderRow(ws, 2, headers);
            var r = 3;
            foreach (var v in variants)
            {
                var c = 1;
                ws.Cell(r, c++).Value = codeById.TryGetValue(v.ProductId, out var pc) ? pc : "";
                ws.Cell(r, c++).Value = v.Name;
                ws.Cell(r, c++).Value = v.SkuCode;
                ws.Cell(r, c++).Value = v.Barcode ?? "";
                if (includeCost) ws.Cell(r, c++).Value = v.CostPrice;
                ws.Cell(r, c++).Value = v.BasePrice;
                ws.Cell(r, c++).Value = v.OnHandQty;
                ws.Cell(r, c).Value = v.IsActive ? "Có" : "Không";
                r++;
            }
            ws.Columns(1, headers.Length).AdjustToContents();
        }

        // Đơn vị bán quy đổi (thùng / lốc / hộp). Size tạo trong app có CẢ dòng ở đây lẫn dòng ở BienThe
        // (cùng một size) — cột «Ghi chú» nói rõ để không tưởng là hai thứ khác nhau.
        var mirroredUnitKeys = variants
            .Select(v => (v.ProductId, Unit: PosVariantStockHelper.UnitNameOf(v.AttributeJson)))
            .Where(x => x.Unit != null)
            .Select(x => (x.ProductId, x.Unit!.ToLowerInvariant()))
            .ToHashSet();
        {
            var ws = workbook.Worksheets.Add("DonVi");
            var headers = new[]
            {
                "Mã hàng", "Tên đơn vị", "Quy đổi", "Giá bán", "Bán trực tiếp", "Mã vạch", "Đơn vị cơ bản", "Ghi chú",
            };
            ws.Cell(1, 1).Value =
                "ĐƠN VỊ BÁN QUY ĐỔI — «Quy đổi» = 1 đơn vị này bằng mấy đơn vị cơ bản; dòng «Đơn vị cơ bản = Có» không đổi tỷ lệ";
            ws.Cell(1, 1).Style.Font.Bold = true;
            ReportExcelLayout.ApplyHeaderRow(ws, 2, headers);
            var r = 3;
            foreach (var u in units)
            {
                ws.Cell(r, 1).Value = codeById.TryGetValue(u.ProductId, out var pc) ? pc : "";
                ws.Cell(r, 2).Value = u.UnitName;
                ws.Cell(r, 3).Value = u.ConversionRate;
                ws.Cell(r, 4).Value = u.BasePrice;
                ws.Cell(r, 5).Value = u.IsDirectSale ? "Có" : "Không";
                ws.Cell(r, 6).Value = u.Barcode ?? "";
                ws.Cell(r, 7).Value = u.IsBaseUnit ? "Có" : "Không";
                if (!u.IsBaseUnit && mirroredUnitKeys.Contains((u.ProductId, u.UnitName.Trim().ToLowerInvariant())))
                    ws.Cell(r, 8).Value = "Cùng size / ĐVT với sheet BienThe — sửa giá ở một trong hai sheet";
                else if (u.IsBaseUnit)
                    ws.Cell(r, 8).Value = "Size / ĐVT mặc định — giá = «Giá bán» ở sheet hàng";
                r++;
            }
            ws.Columns(1, headers.Length).AdjustToContents();
        }

        var comboProductIds = products
            .Where(p => p.ProductType == PosProductType.Combo)
            .Select(p => p.Id)
            .ToList();
        var comboLines = comboProductIds.Count == 0
            ? []
            : await dbContext.PosProductComboLines
                .AsNoTracking()
                .Include(x => x.ComboProduct)
                .Include(x => x.ComponentProduct)
                .Where(x => x.StoreId == storeId && x.Deleted == null &&
                            comboProductIds.Contains(x.ComboProductId))
                .OrderBy(x => x.ComboProduct!.ProductCode)
                .ThenBy(x => x.CreatedAt)
                .ToListAsync();

        // Sheet luôn có mặt dù rỗng: file xuất phải dùng được NGAY làm mẫu nhập. Cửa hàng chưa có
        // combo / biến thể / đơn vị quy đổi mà thiếu sheet thì không có cách nào thêm bằng Excel.
        {
            var comboWs = workbook.Worksheets.Add("Combo");
            var comboHeaders = new[] { "Mã combo", "Mã thành phần", "Số lượng" };
            comboWs.Cell(1, 1).Value = "THÀNH PHẦN COMBO — mỗi dòng là 1 thành phần của 1 combo";
            comboWs.Cell(1, 1).Style.Font.Bold = true;
            ReportExcelLayout.ApplyHeaderRow(comboWs, 2, comboHeaders);

            var comboRow = 3;
            foreach (var line in comboLines)
            {
                comboWs.Cell(comboRow, 1).Value = line.ComboProduct?.ProductCode ?? "";
                comboWs.Cell(comboRow, 2).Value = line.ComponentProduct?.ProductCode ?? "";
                comboWs.Cell(comboRow, 3).Value = line.Qty;
                comboRow++;
            }
            comboWs.Columns(1, comboHeaders.Length).AdjustToContents();
        }

        // Danh sách chọn (sheet ẩn «DanhSach») tạo sau cùng để không chen giữa sheet hàng và BienThe.
        var pickLists = await LoadImportPickListsAsync(storeId);
        foreach (var sheet in workbook.Worksheets.ToList())
            ApplyImportPickLists(workbook, sheet, pickLists);
        WriteImportHelpSheet(workbook, includeCost);

        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        var typeTag = productType.HasValue
            ? PosProductTypeRules.CodePrefix(productType.Value)
            : "ALL";
        var fileName = $"HangHoa_POS_{typeTag}_{products.Count}_{DateTime.Now:yyyyMMdd_HHmm}.xlsx";
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", fileName);
    }

    private static void WriteProductExportSheet(
        XLWorkbook workbook,
        System.Security.Claims.ClaimsPrincipal user,
        HttpRequest request,
        PosProductType type,
        List<PosProduct> products,
        int catalogTotal,
        bool includeCost = true,
        IReadOnlyDictionary<Guid, string>? otherPrices = null,
        IReadOnlyDictionary<Guid, string>? otherSizes = null,
        IReadOnlyDictionary<Guid, string>? toppingTexts = null)
    {
        var sheetName = type switch
        {
            PosProductType.Service => "DichVu",
            PosProductType.Combo => "ComboHang",
            PosProductType.Material => "NVL",
            PosProductType.Topping => "Topping",
            _ => "HangHoa",
        };
        var ws = workbook.Worksheets.Add(sheetName);
        var headers = ProductSheetHeaders(includeCost);
        var typeName = PosProductTypeRules.DisplayName(type);
        var meta = ReportExcelMeta.FromUser(
            user,
            $"DANH SÁCH {typeName.ToUpperInvariant()} POS — đủ danh sách để xem/sửa rồi nhập lại",
            null, null,
            new[]
            {
                $"{typeName}: {products.Count} dòng  |  Cả cửa hàng: {catalogTotal}",
                "Gồm hàng đang KD và ngừng KD. Sửa file rồi «Nhập Excel (giữ cột Loại hàng)». "
                + "Cột nào xoá khỏi file thì dữ liệu đó GIỮ NGUYÊN; «Tồn kho» chỉ dùng khi tạo mới. "
                + "Muốn đổi mã hàng thì ghi mã mới vào cột «Mã hàng mới».",
                "Hàng có nhiều size: «Giá bán» là giá size mặc định (cột «Đơn vị», vd M). Size khác ghi ở cột "
                + "«" + OtherSizesHeader + "» dạng L=35000; XL=40000 — sửa giá / thêm size ngay ở đó.",
            },
            products.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Count);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);

        var imageCol = headers.IndexOf("Link ảnh") + 1;
        var row = dataStartRow;
        var idx = 1;
        foreach (var p in products)
        {
            var c = 1;
            ws.Cell(row, c++).Value = idx++;
            ws.Cell(row, c++).Value = p.ProductCode;
            ws.Cell(row, c++).Value = p.Barcode ?? "";
            ws.Cell(row, c++).Value = p.Name;
            ws.Cell(row, c++).Value = p.Category?.Name ?? "";
            ws.Cell(row, c++).Value = p.Brand?.Name ?? "";
            ws.Cell(row, c++).Value = p.Supplier?.Name ?? "";
            if (includeCost) ws.Cell(row, c++).Value = p.CostPrice;
            ws.Cell(row, c++).Value = p.BasePrice;
            if (p.VatExempt) ws.Cell(row, c++).Value = "KCT";
            else ws.Cell(row, c++).Value = p.VatRate;
            ws.Cell(row, c++).Value = p.OnHandQty;
            ws.Cell(row, c++).Value = p.MinStockQty;
            ws.Cell(row, c++).Value = p.MaxStockQty;
            ws.Cell(row, c++).Value = p.BaseUnitName;
            ws.Cell(row, c++).Value = otherSizes != null && otherSizes.TryGetValue(p.Id, out var sizesText) ? sizesText : "";
            ws.Cell(row, c++).Value = PosProductTypeRules.DisplayName(p.ProductType);
            ws.Cell(row, c++).Value = PosServiceBillingText.Format(p);
            ws.Cell(row, c++).Value = toppingTexts?.GetValueOrDefault(p.Id) ?? "";
            ws.Cell(row, c++).Value = p.IsDirectSale ? "Có" : "Không";
            ws.Cell(row, c++).Value = p.AllowDecimalQty ? "Có" : "Không";
            ws.Cell(row, c++).Value = p.Weight.HasValue ? p.Weight.Value : "";
            ws.Cell(row, c++).Value = p.StorageLocation?.Name ?? "";
            ws.Cell(row, c++).Value = p.Description ?? "";
            // Mã máy in (nhập từ tệp KiotViet) giữ nguyên để nhập lại không mất; không có thì tên máy bếp + máy tem.
            ws.Cell(row, c++).Value = p.PrinterSlotCodes ?? string.Join(", ",
                new[] { p.DefaultPrinter?.Name, p.DefaultLabelPrinter?.Name }.Where(n => !string.IsNullOrWhiteSpace(n)).Distinct());
            ws.Cell(row, c++).Value = p.IsActive ? "Có" : "Không";
            var imageLink = PosPublicFileUrl.ForPath(request, p.ImageUrl);
            ws.Cell(row, c).Value = imageLink;
            if (imageLink.Length > 0)
                ws.Cell(row, c).SetHyperlink(new XLHyperlink(imageLink));
            // Cột «Mã hàng mới» để trống — người dùng điền khi muốn đổi mã.
            if (otherPrices != null && otherPrices.TryGetValue(p.Id, out var others))
                ws.Cell(row, headers.IndexOf(OtherPricesHeader) + 1).Value = others;
            row++;
        }
        ws.Columns(1, headers.Count).AdjustToContents();
        if (imageCol > 0 && ws.Column(imageCol).Width > 48) ws.Column(imageCol).Width = 48;
    }

    /// <summary>Sheet ẩn chứa danh sách chọn cho ô «Nhóm hàng» / «Loại hàng» / Có-Không / «Máy in». Bộ nhập bỏ qua.</summary>
    internal const string PickListSheetName = "DanhSach";

    internal sealed record ImportPickLists(List<string> Categories, List<string> Printers, List<string> ToppingGroups);

    private async Task<ImportPickLists> LoadImportPickListsAsync(Guid storeId)
    {
        var categories = await dbContext.PosProductCategories.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.IsActive)
            .OrderBy(x => x.SortOrder).ThenBy(x => x.Name)
            .Select(x => x.Name)
            .ToListAsync();
        var printers = await dbContext.PosStorePrinters.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.IsActive)
            .OrderBy(x => x.Name)
            .Select(x => x.Name)
            .ToListAsync();
        var toppingGroups = await dbContext.PosToppingGroups.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.IsActive)
            .OrderBy(x => x.SortOrder).ThenBy(x => x.Name)
            .Select(x => x.Name)
            .ToListAsync();
        static List<string> Clean(IEnumerable<string> names) => names
            .Where(n => !string.IsNullOrWhiteSpace(n))
            .Select(n => n.Trim())
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        // Thêm nhãn mã máy in (Bếp A … Tem D) — món chọn mã tự in ra máy được đặt mã đó.
        return new ImportPickLists(Clean(categories), Clean(printers.Concat(PosPrinterSlots.All.Select(s => s.Label))), Clean(toppingGroups));
    }

    /// <summary>
    /// Ô chọn sẵn (mũi tên) cho sheet hàng: «Nhóm hàng» lấy từ nhóm đang có của cửa hàng, «Loại hàng», các cột
    /// Có/Không, «Máy in». Chỉ cảnh báo khi gõ giá trị ngoài danh sách — gõ nhóm mới vẫn được (nhập sẽ tạo nhóm).
    /// Sheet không có dòng tiêu đề hàng (BienThe, DonVi, Combo, HuongDan) bỏ qua.
    /// </summary>
    internal static void ApplyImportPickLists(XLWorkbook workbook, IXLWorksheet ws, ImportPickLists lists)
    {
        if (ws.Name.Equals(PickListSheetName, StringComparison.OrdinalIgnoreCase)) return;
        // Tìm dòng tiêu đề: dòng có ô «Tên hàng» trong 15 dòng đầu.
        var headerRow = 0;
        var colByHeader = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        for (var r = 1; r <= 15 && headerRow == 0; r++)
        {
            var lastCol = ws.Row(r).LastCellUsed()?.Address.ColumnNumber ?? 0;
            for (var c = 1; c <= lastCol; c++)
            {
                if (ws.Cell(r, c).GetString().Trim() != "Tên hàng") continue;
                headerRow = r;
                for (var cc = 1; cc <= lastCol; cc++)
                    colByHeader.TryAdd(ws.Cell(r, cc).GetString().Trim(), cc);
                break;
            }
        }
        if (headerRow == 0) return;

        var listWs = workbook.Worksheets.TryGetWorksheet(PickListSheetName, out var existing)
            ? existing
            : CreatePickListSheet(workbook, lists);
        var firstRow = headerRow + 1;
        var lastRow = Math.Min(Math.Max(ws.LastRowUsed()?.RowNumber() ?? firstRow, firstRow) + 2000, 1_048_576);

        void Apply(string header, int listCol, int count, string prompt)
        {
            if (count == 0 || !colByHeader.TryGetValue(header, out var col)) return;
            var dv = ws.Range(firstRow, col, lastRow, col).CreateDataValidation();
            dv.List(listWs.Range(2, listCol, count + 1, listCol), true);
            dv.IgnoreBlanks = true;
            dv.ErrorStyle = XLErrorStyle.Warning;
            dv.ErrorTitle = header;
            dv.ErrorMessage = prompt;
        }
        Apply("Nhóm hàng", 1, CountList(listWs, 1),
            "Nhóm này chưa có — bấm «Có» để vẫn dùng: nhập Excel sẽ tạo nhóm mới.");
        Apply("Loại hàng", 2, CountList(listWs, 2), "Chọn một loại trong danh sách.");
        Apply(BillingHeader, 5, CountList(listWs, 5),
            "Ghi như danh sách, sửa số được: «Theo giờ; tối thiểu 60 phút», «Gói 12 buổi; hạn 60 ngày».");
        Apply(PosToppingGroupExcel.Header, 6, CountList(listWs, 6),
            "Tên nhóm topping (hoặc tên topping); nhiều nhóm cách nhau dấu chấm phẩy. Nhóm mới thì ghi ở cả dòng topping.");
        foreach (var yesNo in new[] { "Bán trực tiếp", "Bán số lẻ", "Đang KD" })
            Apply(yesNo, 3, CountList(listWs, 3), "Chọn Có hoặc Không.");
        Apply("Máy in", 4, CountList(listWs, 4),
            "Tên máy in đang bật hoặc mã máy in (Bếp A–D, Pha chế A–D, Tem A–D, KitchenA…); nhiều máy cách nhau dấu phẩy.");
    }

    static int CountList(IXLWorksheet lists, int col) =>
        Math.Max(0, (lists.Column(col).LastCellUsed()?.Address.RowNumber ?? 1) - 1);

    static IXLWorksheet CreatePickListSheet(XLWorkbook workbook, ImportPickLists lists)
    {
        var ws = workbook.Worksheets.Add(PickListSheetName);
        ws.Cell(1, 1).Value = "Nhóm hàng";
        ws.Cell(1, 2).Value = "Loại hàng";
        ws.Cell(1, 3).Value = "Có/Không";
        ws.Cell(1, 4).Value = "Máy in";
        for (var i = 0; i < lists.Categories.Count; i++) ws.Cell(i + 2, 1).Value = lists.Categories[i];
        var types = new[]
        {
            PosProductType.Goods, PosProductType.Service, PosProductType.Combo,
            PosProductType.Material, PosProductType.Topping,
        };
        for (var i = 0; i < types.Length; i++) ws.Cell(i + 2, 2).Value = PosProductTypeRules.DisplayName(types[i]);
        ws.Cell(2, 3).Value = "Có";
        ws.Cell(3, 3).Value = "Không";
        for (var i = 0; i < lists.Printers.Count; i++) ws.Cell(i + 2, 4).Value = lists.Printers[i];
        ws.Cell(1, 5).Value = BillingHeader;
        for (var i = 0; i < PosServiceBillingText.Examples.Length; i++) ws.Cell(i + 2, 5).Value = PosServiceBillingText.Examples[i];
        ws.Cell(1, 6).Value = PosToppingGroupExcel.Header;
        for (var i = 0; i < lists.ToppingGroups.Count; i++) ws.Cell(i + 2, 6).Value = lists.ToppingGroups[i];
        ws.Visibility = XLWorksheetVisibility.Hidden;
        return ws;
    }

    /// <summary>Cột sheet hàng hóa — dùng chung cho bản xuất và tệp mẫu để hai tệp luôn khớp nhau.</summary>
    private static List<string> ProductSheetHeaders(bool includeCost)
    {
        var headers = new List<string>
        {
            "STT", "Mã hàng", "Mã vạch", "Tên hàng", "Nhóm hàng", "Thương hiệu", "Nhà cung cấp",
        };
        if (includeCost) headers.Add("Giá vốn");
        headers.AddRange(new[]
        {
            "Giá bán", "VAT (%)", "Tồn kho", "Tồn thấp nhất", "Tồn cao nhất",
            "Đơn vị", OtherSizesHeader, "Loại hàng", BillingHeader, PosToppingGroupExcel.Header, "Bán trực tiếp", "Bán số lẻ", "Trọng lượng", "Vị trí", "Mô tả", "Máy in",
            "Đang KD", "Link ảnh", "Mã hàng mới", OtherPricesHeader,
        });
        return headers;
    }

    /// <summary>Cách tính tiền của dịch vụ (giờ hát, gói buổi, phòng theo đêm) — chữ do <see cref="PosServiceBillingText"/> đọc / ghi.</summary>
    internal const string BillingHeader = "Cách tính tiền";

    /// <summary>
    /// Cột chỉ để xem ở cuối sheet hàng: giá các size / ĐVT khác ngoài size mặc định. Tên cột cố ý không chứa
    /// «đơn vị», «giá bán», «unit»… để bộ đọc nhập không nhận nhầm thành cột dữ liệu.
    /// </summary>
    internal const string OtherPricesHeader = "Giá size / ĐVT khác (chỉ xem)";

    /// <summary>
    /// Cột SỬA ĐƯỢC ngay sau «Đơn vị»: size F&amp;B ngoài size mặc định, dạng «L=35000; XL=40000». Size = ĐVT quy đổi 1
    /// (+ biến thể _unit) như hộp «Size» trên app. Thùng / lốc (quy đổi khác 1) vẫn ở sheet DonVi.
    /// </summary>
    internal const string OtherSizesHeader = "Size khác";

    /// <summary>Ô «Size khác» cho từng hàng: size quy đổi 1 ngoài size mặc định, giá riêng của size.</summary>
    internal static Dictionary<Guid, string> BuildOtherSizesCells(
        IEnumerable<PosProduct> products,
        IEnumerable<PosProductVariant> variants,
        IEnumerable<PosProductUnit> units)
    {
        var byProduct = products.ToDictionary(p => p.Id);
        var sizes = new Dictionary<Guid, List<(string Name, decimal Price)>>();
        var seen = new HashSet<(Guid, string)>();
        void Add(Guid pid, string name, decimal price)
        {
            if (!byProduct.TryGetValue(pid, out var p)) return;
            if (!PosProductTypeRules.CanHaveVariants(p.ProductType)) return;
            if (string.IsNullOrWhiteSpace(name) || SameName(name, p.BaseUnitName)) return;
            if (!seen.Add((pid, name.Trim().ToLowerInvariant()))) return;
            if (!sizes.TryGetValue(pid, out var list)) sizes[pid] = list = [];
            list.Add((name.Trim(), price > 0 ? price : p.BasePrice));
        }
        // Hàng có biến thể màu / thuộc tính: size sửa ở BienThe (cột này nhập sẽ bỏ qua) → không ghi.
        var withAttributes = variants
            .Where(v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
            .Select(v => v.ProductId)
            .ToHashSet();
        foreach (var v in variants.Where(v => v.IsActive && !withAttributes.Contains(v.ProductId)))
        {
            var unit = PosVariantStockHelper.UnitNameOf(v.AttributeJson);
            if (unit == null || PosVariantStockHelper.ParseConversionRate(v.AttributeJson) != 1) continue;
            Add(v.ProductId, unit, v.BasePrice);
        }
        // ĐVT đi kèm biến thể size (kể cả size đã ngừng) theo biến thể; chỉ ĐVT quy đổi 1 không có biến thể mới lấy ở đây.
        var mirrored = variants
            .Select(v => (v.ProductId, Unit: PosVariantStockHelper.UnitNameOf(v.AttributeJson)?.Trim().ToLowerInvariant()))
            .Where(x => x.Unit != null)
            .ToHashSet();
        foreach (var u in units.Where(u => !u.IsBaseUnit && u.IsActive && u.IsDirectSale && u.ConversionRate == 1
                                           && !withAttributes.Contains(u.ProductId)))
        {
            if (mirrored.Contains((u.ProductId, u.UnitName?.Trim().ToLowerInvariant()))) continue;
            Add(u.ProductId, u.UnitName ?? "", u.BasePrice);
        }
        return sizes.ToDictionary(kv => kv.Key, kv => PosProductExcelImportParser.FormatOtherSizes(kv.Value));
    }

    /// <summary>Size quy đổi 1 đã nằm ở cột «Size khác» (sửa được) → cột «chỉ xem» không lặp lại.</summary>
    static bool InOtherSizesColumn(PosProduct p, string? unitName, decimal rate) =>
        unitName != null && rate == 1 && PosProductTypeRules.CanHaveVariants(p.ProductType);

    /// <summary>«Size L: 38.000 · Thùng (24): 240.000» cho từng hàng có size / ĐVT ngoài size mặc định.</summary>
    internal static Dictionary<Guid, string> BuildOtherPriceSummary(
        IEnumerable<PosProduct> products,
        IEnumerable<PosProductVariant> variants,
        IEnumerable<PosProductUnit> units)
    {
        var vi = System.Globalization.CultureInfo.GetCultureInfo("vi-VN");
        string Money(decimal v) => v.ToString("#,##0.##", vi);
        string Rate(decimal r) => r == 1 ? "" : $" ({r.ToString("0.###", vi)})";
        var byProduct = products.ToDictionary(p => p.Id);
        var attrProducts = variants
            .Where(v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
            .Select(v => v.ProductId)
            .ToHashSet();
        var parts = new Dictionary<Guid, List<string>>();
        var seen = new HashSet<(Guid, string)>();
        void Add(Guid pid, string label, string text)
        {
            if (!seen.Add((pid, label.Trim().ToLowerInvariant()))) return;
            if (!parts.TryGetValue(pid, out var list)) parts[pid] = list = [];
            list.Add(text);
        }
        foreach (var v in variants.Where(v => v.IsActive))
        {
            if (!byProduct.TryGetValue(v.ProductId, out var p)) continue;
            var unit = PosVariantStockHelper.UnitNameOf(v.AttributeJson);
            var label = unit ?? v.Name;
            if (string.IsNullOrWhiteSpace(label)) continue;
            // Size mặc định đã ở cột «Giá bán».
            if (unit != null && string.Equals(unit, p.BaseUnitName, StringComparison.OrdinalIgnoreCase)) continue;
            var rate = unit != null ? PosVariantStockHelper.ParseConversionRate(v.AttributeJson) : 1;
            if (InOtherSizesColumn(p, unit, rate) && !attrProducts.Contains(p.Id)) continue;
            var price = v.BasePrice > 0 ? v.BasePrice : p.BasePrice * rate;
            Add(v.ProductId, label, $"{(unit != null ? unit : v.Name)}{Rate(rate)}: {Money(price)}");
        }
        foreach (var u in units.Where(u => !u.IsBaseUnit && u.IsDirectSale))
        {
            if (!byProduct.TryGetValue(u.ProductId, out var p)) continue;
            if (string.IsNullOrWhiteSpace(u.UnitName)) continue;
            if (InOtherSizesColumn(p, u.UnitName, u.ConversionRate) && !attrProducts.Contains(p.Id)) continue;
            var price = u.BasePrice > 0 ? u.BasePrice : p.BasePrice * u.ConversionRate;
            Add(u.ProductId, u.UnitName, $"{u.UnitName.Trim()}{Rate(u.ConversionRate)}: {Money(price)}");
        }
        return parts.ToDictionary(kv => kv.Key, kv => string.Join(" · ", kv.Value));
    }

    /// <summary>Sheet «HuongDan» — luật nhập, đi kèm cả bản xuất và tệp mẫu.</summary>
    private static void WriteImportHelpSheet(XLWorkbook workbook, bool includeCost)
    {
        var ws = workbook.Worksheets.Add("HuongDan");
        var lines = new List<string>
        {
            "CÁCH SỬA FILE RỒI NHẬP LẠI",
            "",
            "1. Dùng menu «Nhập Excel (giữ cột Loại hàng)». Menu «Nhập Excel ép 1 loại» sẽ đổi MỌI dòng trong file thành loại bạn chọn.",
            "2. Cột nào XOÁ khỏi file thì dữ liệu đó GIỮ NGUYÊN trên hệ thống (không bị xoá). Muốn xoá một giá trị thì giữ cột và để ô trống.",
            "3. «Tồn kho» chỉ dùng khi TẠO MỚI. Hàng đã có phải sửa tồn bằng phiếu nhập / kiểm kho.",
            "4. «Mã hàng» là chìa khóa khớp hàng — ĐỪNG sửa trực tiếp. Muốn đổi mã thì ghi mã mới vào cột «Mã hàng mới».",
            "5. Để trống «Mã hàng» ở dòng mới → hệ thống tự cấp mã theo loại (HH / DV / CB / NVL / TP).",
            "6. Cột «STT» chỉ để xem, hệ thống không dùng.",
            "7. «Loại hàng»: Hàng hóa | Dịch vụ | Combo | Nguyên vật liệu | Topping. Để trống thì lấy theo tên sheet (HangHoa / DichVu / ComboHang / NVL / Topping); không suy được thì mặc định Hàng hóa.",
            "8. «Nhóm hàng» / «Thương hiệu» / «Nhà cung cấp» / «Vị trí» khớp theo TÊN; tên chưa có sẽ được tạo mới — gõ sai chính tả là sinh nhóm rác.",
            "9. «Máy in» phải trùng đúng tên một máy in đang bật, không trùng thì bỏ qua và có cảnh báo.",
            "10. NVL và Topping luôn bị tắt «Bán trực tiếp»; Dịch vụ không giữ tồn thấp / tồn cao.",
            "11. «Bán số lẻ»: Có = bán / nhập được 1,5 kg, 0,5 giờ. Hàng seri, gói buổi, dịch vụ tính giờ luôn là Không. Xoá cột thì giữ nguyên thiết lập cũ.",
            "12. SIZE (quán nước, quán ăn): «Đơn vị» là size mặc định (vd M), «Giá bán» là giá size đó. Size khác ghi ở cột «" + OtherSizesHeader + "» dạng L=35000; XL=40000 (ngăn bằng dấu chấm phẩy). Ghi size mới là thêm size, sửa số là đổi giá; để trống thì giữ nguyên size đang có (xoá size làm trên app).",
            "13. «Nhóm hàng», «Loại hàng», các cột Có/Không có danh sách chọn sẵn (bấm mũi tên ở ô). Nhóm hàng lấy từ sheet «DanhSach»; gõ tên mới vẫn được — hệ thống tạo nhóm mới.",
            "14. Dòng mẫu có «Mã hàng» bắt đầu bằng " + PosProductExcelImportParser.SampleCodePrefix + " (và các dòng ở sheet Combo / BienThe / DonVi trỏ tới mã đó) luôn bị BỎ QUA khi nhập. Ghi hàng của bạn ở dòng mới; muốn dùng lại dòng mẫu thì xoá ô «Mã hàng» và đổi tên.",
            "15. «VAT (%)»: 0, 5, 8, 10 hoặc KCT (không chịu thuế). Để trống thì giữ thuế đang có; hàng mới để trống là 8%.",
            "16. Tệp xuất từ KiotViet, POS365, Sapo nhập thẳng được, không cần đổi tên cột: thùng / lốc gộp vào hàng gốc, size / màu thành biến thể.",
            "17. «Cách tính tiền» (chỉ Dịch vụ): Theo lần | Theo giờ | Theo block 15 phút | Theo phút | Theo đêm | Gói 10 buổi; hạn 90 ngày | Không giới hạn buổi; hạn 30 ngày. "
            + "Giờ hát / giờ bàn thêm được «; tối thiểu 60 phút; làm tròn 15 phút». Giá bán là giá 1 giờ / 1 block / 1 đêm / cả gói. Để trống thì giữ nguyên; hàng mới tự hiểu theo đơn vị (Giờ, Đêm) và tên gói.",
            "18. «" + PosToppingGroupExcel.Header + "»: ở dòng MÓN ghi nhóm topping khách được chọn (vd Topping trà sữa; Kem), ghi thẳng tên topping cũng được; ở dòng TOPPING ghi nhóm chứa topping đó — nhóm chưa có sẽ được tạo. "
            + "Ô trống thì giữ nguyên; ghi «Không» để gỡ hết; bớt tên nhóm trong ô là gỡ nhóm đó khỏi món.",
            "19. «Đơn vị» để trống: hàng đã có giữ đơn vị đang dùng; hàng mới là «Phần» ở quán ăn, «Cái» ở ngành khác (nguyên vật liệu luôn là «Cái»).",
            "",
            "CÁC SHEET",
            "- HangHoa / DichVu / ComboHang / NVL / Topping: danh sách hàng. Có thể gộp hết vào MỘT sheet nếu có cột «Loại hàng».",
            "- Combo: THÀNH PHẦN của combo (Mã combo | Mã thành phần | Số lượng). Đặt tên sheet là «Combo» cho chính hàng combo thì phải để tên khác, ví dụ «ComboHang».",
            "- BienThe: SIZE / biến thể (Mã hàng | Tên biến thể | SKU | Mã vạch | Giá bán | Tồn kho). Mỗi dòng một size: thêm dòng «Size XL» là thêm size XL cho món đó. Chỉ hàng hóa và dịch vụ có size (dịch vụ không giữ tồn).",
            "- Size mặc định (M / Ly…) KHÔNG có dòng ở BienThe: giá của nó là «Giá bán», tên là «Đơn vị» ở sheet hàng.",
            "- Size quy đổi 1 (M / L / XL) sửa nhanh ở cột «" + OtherSizesHeader + "» sheet hàng; BienThe cần khi có màu / thuộc tính hoặc mã vạch riêng cho size.",
            "- Cột cuối sheet hàng «" + OtherPricesHeader + "» chỉ để xem nhanh giá ĐVT quy đổi khác (thùng / lốc) — sửa ở đó không có tác dụng.",
            "- DonVi: đơn vị bán quy đổi cho hàng bán lẻ (Mã hàng | Tên đơn vị | Quy đổi | Giá bán | Bán trực tiếp | Mã vạch). Giá bán theo thùng / lốc nằm ở đây — quán nước không cần sheet này.",
            "- Size tạo trong app có dòng ở CẢ BienThe lẫn DonVi (cột «Ghi chú» ghi rõ). Sửa giá ở MỘT sheet là đủ: hệ thống lấy ô bạn đã sửa; sửa cả hai mà khác nhau thì lấy BienThe.",
            "- Sheet tên «HuongDan» luôn được bỏ qua.",
            "",
            "LƯU FILE",
            "- Chỉ nhận .xlsx hoặc .csv. File .xls (Excel 97-2003) phải «Lưu thành» .xlsx.",
            "- Lưu thành .csv chỉ giữ được 1 sheet: mất thành phần combo, biến thể và đơn vị quy đổi.",
        };
        if (!includeCost)
            lines.Add("- Tài khoản của bạn không có quyền xem giá vốn nên file KHÔNG có cột «Giá vốn»; nhập lại sẽ không đổi giá vốn.");

        for (var i = 0; i < lines.Count; i++)
        {
            ws.Cell(i + 1, 1).Value = lines[i];
            // Dòng tiêu đề mục: chữ in hoa, không bắt đầu bằng số / gạch.
            if (lines[i].Length > 0 && lines[i] == lines[i].ToUpperInvariant())
                ws.Cell(i + 1, 1).Style.Font.Bold = true;
        }
        ws.Column(1).Width = 120;
        ws.Column(1).Style.Alignment.WrapText = true;
    }

    /// <summary>
    /// Tệp mẫu nhập. Không truyền <paramref name="productType"/> → mẫu ĐỦ LOẠI: một sheet có cột «Loại hàng»
    /// với một dòng ví dụ cho từng loại, kèm sheet Combo / BienThe / DonVi.
    /// </summary>
    [HttpGet("excel-template")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Create)]
    public async Task<IActionResult> ExcelTemplate([FromQuery] PosProductType? productType)
    {
        var includeCost = await CanViewCostAsync();
        // Quán ăn / đồ uống: size là ĐVT quy đổi 1 (M / L / XL) → mẫu ghi size ngay ở sheet hàng, không mẫu «Thùng 24».
        var fnb = !await DefaultToppingTrackStockAsync(RequiredStoreId);
        using var workbook = new XLWorkbook();
        var headers = ProductSheetHeaders(includeCost);

        var allTypes = new[]
        {
            PosProductType.Goods, PosProductType.Service, PosProductType.Combo,
            PosProductType.Material, PosProductType.Topping,
        };
        var typesToWrite = productType.HasValue ? new[] { productType.Value } : allTypes;
        var sheetName = productType switch
        {
            PosProductType.Service => "DichVu",
            PosProductType.Combo => "ComboHang",
            PosProductType.Material => "NVL",
            PosProductType.Topping => "Topping",
            PosProductType.Goods => "HangHoa",
            _ => "TatCaHang",
        };

        var ws = workbook.Worksheets.Add(sheetName);
        ReportExcelLayout.ApplyHeaderRow(ws, 1, headers);

        var row = 2;
        var idx = 1;
        foreach (var t in typesToWrite)
        {
            var typeName = PosProductTypeRules.DisplayName(t);
            var prefix = PosProductTypeRules.CodePrefix(t);
            var tracks = PosProductTypeRules.TracksInventory(t);
            var sizedSample = fnb && t == PosProductType.Goods;
            var c = 1;
            ws.Cell(row, c++).Value = idx++;
            ws.Cell(row, c++).Value = PosProductExcelImportParser.SampleCodePrefix + prefix;
            ws.Cell(row, c++).Value = "";
            ws.Cell(row, c++).Value = sizedSample ? "Trà sữa mẫu (size M / L / XL)" : $"Tên {typeName.ToLowerInvariant()} mẫu";
            ws.Cell(row, c++).Value = "";
            ws.Cell(row, c++).Value = "";
            ws.Cell(row, c++).Value = "";
            if (includeCost) ws.Cell(row, c++).Value = 0;
            ws.Cell(row, c++).Value = sizedSample ? 30000 : 0;
            ws.Cell(row, c++).Value = 8;
            ws.Cell(row, c++).Value = 0;
            ws.Cell(row, c++).Value = 0;
            ws.Cell(row, c++).Value = tracks ? 999999999 : 0;
            ws.Cell(row, c++).Value = sizedSample ? "M" : PosUnitDefaults.For(fnb ? PosSellProfile.Restaurant : null, t);
            ws.Cell(row, c++).Value = sizedSample ? "L=35000; XL=40000" : "";
            ws.Cell(row, c++).Value = typeName;
            ws.Cell(row, c++).Value = t == PosProductType.Service ? PosServiceBillingText.Examples[0] : "";
            ws.Cell(row, c++).Value = t == PosProductType.Topping || sizedSample ? "Topping trà sữa" : "";
            ws.Cell(row, c++).Value = t is PosProductType.Material or PosProductType.Topping ? "Không" : "Có";
            // Bán số lẻ: NVL thường cân ký nên mẫu để «Có»; hàng khác «Không».
            ws.Cell(row, c++).Value = t == PosProductType.Material ? "Có" : "Không";
            ws.Cell(row, c++).Value = "";
            ws.Cell(row, c++).Value = "";
            ws.Cell(row, c++).Value = "";
            ws.Cell(row, c++).Value = "";
            ws.Cell(row, c++).Value = "Có";
            ws.Cell(row, c++).Value = "";
            ws.Cell(row, c).Value = "";
            row++;
        }
        ws.Columns(1, headers.Count).AdjustToContents();
        ApplyImportPickLists(workbook, ws, await LoadImportPickListsAsync(RequiredStoreId));

        // Sheet thành phần combo — có trong mẫu combo và mẫu đủ loại.
        if (!productType.HasValue || productType == PosProductType.Combo)
        {
            var comboWs = workbook.Worksheets.Add("Combo");
            comboWs.Cell(1, 1).Value = "THÀNH PHẦN COMBO";
            comboWs.Cell(1, 1).Style.Font.Bold = true;
            ReportExcelLayout.ApplyHeaderRow(comboWs, 2, new[] { "Mã combo", "Mã thành phần", "Số lượng" });
            comboWs.Cell(3, 1).Value = PosProductExcelImportParser.SampleCodePrefix + "CB";
            comboWs.Cell(3, 2).Value = PosProductExcelImportParser.SampleCodePrefix + "HH";
            comboWs.Cell(3, 3).Value = 1;
            comboWs.Columns(1, 3).AdjustToContents();
        }

        // Sheet size / biến thể + đơn vị — hàng hóa và dịch vụ (trà sữa size M/L là dịch vụ) đều có size.
        if (!productType.HasValue || productType is PosProductType.Goods or PosProductType.Service)
        {
            var variantHeaders = includeCost
                ? new[] { "Mã hàng", "Tên biến thể", "SKU", "Mã vạch", "Giá vốn", "Giá bán", "Tồn kho", "Đang KD" }
                : new[] { "Mã hàng", "Tên biến thể", "SKU", "Mã vạch", "Giá bán", "Tồn kho", "Đang KD" };
            var vws = workbook.Worksheets.Add("BienThe");
            vws.Cell(1, 1).Value =
                "SIZE / BIẾN THỂ — hàng hóa và dịch vụ; mỗi dòng một size (L, XL…), để trống SKU để hệ thống tự cấp";
            vws.Cell(1, 1).Style.Font.Bold = true;
            ReportExcelLayout.ApplyHeaderRow(vws, 2, variantHeaders);
            // FnB: size mẫu đã ở cột «Size khác» sheet hàng — dòng mẫu ở đây sẽ thành size trùng.
            if (!fnb)
            {
                vws.Cell(3, 1).Value = PosProductExcelImportParser.SampleCodePrefix
                                       + (productType == PosProductType.Service ? "DV" : "HH");
                vws.Cell(3, 2).Value = "Size L";
            }
            vws.Columns(1, variantHeaders.Length).AdjustToContents();

            var unitHeaders = new[]
            {
                "Mã hàng", "Tên đơn vị", "Quy đổi", "Giá bán", "Bán trực tiếp", "Mã vạch", "Đơn vị cơ bản",
            };
            var uws = workbook.Worksheets.Add("DonVi");
            uws.Cell(1, 1).Value =
                "ĐƠN VỊ BÁN QUY ĐỔI — «Quy đổi» = 1 đơn vị này bằng mấy đơn vị cơ bản (thùng 24 lon → 24)";
            uws.Cell(1, 1).Style.Font.Bold = true;
            ReportExcelLayout.ApplyHeaderRow(uws, 2, unitHeaders);
            if (!fnb)
            {
                uws.Cell(3, 1).Value = PosProductExcelImportParser.SampleCodePrefix + "HH";
                uws.Cell(3, 2).Value = "Thùng";
                uws.Cell(3, 3).Value = 24;
                uws.Cell(3, 4).Value = 0;
                uws.Cell(3, 5).Value = "Có";
                uws.Cell(3, 7).Value = "Không";
            }
            uws.Columns(1, unitHeaders.Length).AdjustToContents();
        }

        WriteImportHelpSheet(workbook, includeCost);

        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        var safe = productType switch
        {
            PosProductType.Service => "DichVu",
            PosProductType.Combo => "Combo",
            PosProductType.Material => "NVL",
            PosProductType.Topping => "Topping",
            PosProductType.Goods => "HangHoa",
            _ => "DuLoai",
        };
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            $"Mau_{safe}_POS.xlsx");
    }

    [HttpPost("import/excel/file")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Create)]
    [RequestSizeLimit(20_000_000)]
    public Task<ActionResult<AppResponse<object>>> ImportExcelFile(
        IFormFile file,
        [FromQuery] PosProductType? forceProductType) => RunExcelImportAsync(file, forceProductType, preview: false);

    /// <summary>
    /// Xem trước tệp Excel: chạy đúng đường nhập thật trong một giao dịch rồi hoàn tác, nên số «tạo mới / cập nhật» và cảnh báo là
    /// kết quả thật sẽ có. Đường dẫn riêng (không phải tham số) để app mới gặp máy chủ cũ không nhập thật khi chỉ định xem trước.
    /// </summary>
    [HttpPost("import/excel/preview")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Create)]
    [RequestSizeLimit(20_000_000)]
    public async Task<ActionResult<AppResponse<object>>> PreviewExcelFile(
        IFormFile file,
        [FromQuery] PosProductType? forceProductType)
    {
        if (!dbContext.Database.IsRelational())
            return BadRequest(AppResponse<object>.Fail("Máy chủ không hỗ trợ xem trước"));
        await using var tx = await dbContext.Database.BeginTransactionAsync();
        try
        {
            return await RunExcelImportAsync(file, forceProductType, preview: true);
        }
        finally
        {
            await tx.RollbackAsync();
            dbContext.ChangeTracker.Clear();
        }
    }

    /// <summary>Một dòng trong bảng xem trước.</summary>
    private sealed record ImportPreviewRow(
        int Line, string Action, string Code, string Name, string? Category, string Unit, decimal CostPrice, decimal BasePrice,
        decimal OnHandQty, string Type, string? Billing);

    const int MaxPreviewRows = 300;

    private async Task<ActionResult<AppResponse<object>>> RunExcelImportAsync(
        IFormFile file, PosProductType? forceProductType, bool preview)
    {
        if (file == null || file.Length == 0)
            return BadRequest(AppResponse<object>.Fail("File không hợp lệ"));

        var storeId = RequiredStoreId;
        PosProductExcelImportParser.ParseResult parsed;
        try
        {
            await using var stream = file.OpenReadStream();
            await using var ms = new MemoryStream();
            await stream.CopyToAsync(ms);
            var bytes = ms.ToArray();
            // ClosedXML chỉ đọc .xlsx — .xls (Excel 97-2003) báo rõ cách lưu lại.
            if (PosProductExcelImportParser.IsLegacyXls(bytes, file.FileName))
                return BadRequest(AppResponse<object>.Fail(PosMenuSheetReader.XlsMessage));
            parsed = PosProductExcelImportParser.ParseAll(bytes, file.FileName);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "POS product import parse failed");
            return BadRequest(AppResponse<object>.Fail("Không đọc được file Excel — kiểm tra file .xlsx / .csv mở được bằng Excel."));
        }

        var (withoutSamples, sampleRows) = PosProductExcelImportParser.StripTemplateSamples(parsed);
        parsed = withoutSamples;
        var rows = parsed.Products;
        if (forceProductType.HasValue)
            rows = rows
                .Select(r => r with { ProductType = forceProductType.Value, Present = r.Present | PosImportCols.Type })
                .ToList();
        var comboImportRows = parsed.ComboLines;
        var variantRows = parsed.VariantRows;
        var unitRows = parsed.UnitRows;

        // Cảnh báo mức file / sheet — app hiện cùng lỗi từng dòng để không «mất hàng mà không biết».
        var sheetWarnings = parsed.Skipped
            .Select(s => $"Sheet «{s.SheetName}»: {s.Reason}")
            .Concat(parsed.Notes)
            .ToList();
        var manySheets = rows.Select(r => r.SheetName).Distinct().Count() > 1;
        // Số dòng đúng như trong Excel (kèm tên sheet khi tệp có nhiều sheet).
        string RowLabel(PosProductExcelImportParser.ImportRow r, int i) =>
            (manySheets && r.SheetName != null ? $"Sheet «{r.SheetName}» dòng " : "Dòng ") + (r.Line > 0 ? r.Line : i);
        if (sampleRows > 0)
            sheetWarnings.Add(
                $"Đã bỏ qua {sampleRows} dòng mẫu của tệp mẫu (mã {PosProductExcelImportParser.SampleCodePrefix}… hoặc «Tên … mẫu»). "
                + "Muốn nhập dòng đó thì xoá ô «Mã hàng» và đổi tên.");
        if (forceProductType.HasValue && rows.Count > 0)
        {
            var distinctSheets = rows
                .Select(r => r.SheetName ?? "")
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .Count();
            sheetWarnings.Add(
                $"Đã ÉP toàn bộ {rows.Count} dòng ({distinctSheets} sheet) thành «{PosProductTypeRules.DisplayName(forceProductType.Value)}». "
                + "Muốn giữ loại ghi trong file thì dùng «Nhập Excel (giữ cột Loại hàng)».");
        }

        if (rows.Count == 0 && comboImportRows.Count == 0 &&
            variantRows.Count == 0 && unitRows.Count == 0)
        {
            var why = sheetWarnings.Count > 0
                ? "Không có dòng dữ liệu hợp lệ — " + string.Join(" | ", sheetWarnings)
                : "Không có dòng dữ liệu hợp lệ";
            return BadRequest(AppResponse<object>.Fail(why));
        }

        var categories = await dbContext.PosProductCategories
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .GroupBy(x => x.Name.Trim().ToLower())
            .ToDictionaryAsync(g => g.Key, g => g.OrderBy(x => x.CreatedAt).First().Id);
        var brands = await dbContext.PosProductBrands
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .GroupBy(x => x.Name.ToLower())
            .ToDictionaryAsync(g => g.Key, g => g.OrderBy(x => x.CreatedAt).First().Id);
        var suppliers = await dbContext.PosSuppliers
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .GroupBy(x => x.Name.ToLower())
            .ToDictionaryAsync(g => g.Key, g => g.OrderBy(x => x.CreatedAt).First().Id);
        // Cột «Mã nhà cung cấp» (POS365…): khớp cả mã, không thì mỗi lần nhập lại sinh thêm một NCC tên «NCC-0009».
        foreach (var x in await dbContext.PosSuppliers.AsNoTracking()
                     .Where(x => x.StoreId == storeId && x.Deleted == null && x.SupplierCode != "")
                     .Select(x => new { x.Id, x.SupplierCode }).ToListAsync())
            suppliers.TryAdd(x.SupplierCode.Trim().ToLower(), x.Id);
        // Nhóm nhiều cấp «Đồ uống>>Bia» (KiotViet) → nhóm cha / con; khóa (nhóm cha, tên).
        var categoryTree = rows.Any(r => r.CategoryName?.Contains(">>") == true)
            ? (await dbContext.PosProductCategories.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null)
                .OrderBy(x => x.CreatedAt).Select(x => new { x.Id, x.ParentId, x.Name }).ToListAsync())
                .GroupBy(x => (x.ParentId, x.Name.Trim().ToLower())).ToDictionary(g => g.Key, g => g.First().Id)
            : [];
        // NCC tạo mới trong lô: cấp mã NCC0001… tăng dần. Trước đây để mã rỗng → từ NCC mới thứ 2 (hoặc đã có
        // một NCC mã rỗng) đụng unique (StoreId, SupplierCode) → cả tệp «lỗi hệ thống», không dòng nào được lưu.
        int? nextSupplierNo = null;
        if (rows.Any(r => !string.IsNullOrWhiteSpace(r.SupplierName)))
        {
            var firstCode = await PosPurchaseStockHelper.NextSupplierCodeAsync(dbContext, storeId);
            nextSupplierNo = int.Parse(firstCode[3..]);
        }
        var locations = await dbContext.PosStorageLocations
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .GroupBy(x => x.Name.ToLower())
            .ToDictionaryAsync(g => g.Key, g => g.OrderBy(x => x.CreatedAt).First().Id);
        var printerRows = await dbContext.PosStorePrinters.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null && x.IsActive)
            .Select(x => new { x.Id, x.Name, x.PrinterBrand, x.PaperSize, x.SlotCode, x.CreatedAt })
            .ToListAsync();
        var printers = printerRows
            .GroupBy(x => x.Name.Trim().ToLower())
            .ToDictionary(g => g.Key, g => g.OrderBy(x => x.CreatedAt).First().Id);
        // Máy tem (theo phần cứng hoặc mã Tem A–D) → gán vào «máy in tem» của món, không đè máy phiếu bếp.
        var labelPrinterIds = printerRows
            .Where(x => PosPrinterKind.IsLabelBrand(x.PrinterBrand) || PosPrinterKind.LooksLikeLabelPaper(x.PaperSize)
                || (PosPrinterSlots.CodeOf(x.SlotCode, x.Name) is { } sc && PosPrinterSlots.IsLabel(sc)))
            .Select(x => x.Id)
            .ToHashSet();
        // Mã máy in kiểu KiotViet (KitchenA, BartenderD, Tem B …) → máy in mang mã đó.
        var slotPrinters = await PosPrinterSlotAssigner.SlotPrintersAsync(dbContext, storeId);
        var unassignedSlots = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

        var created = 0;
        var updated = 0;
        var renamed = 0;
        var stockIgnored = 0;
        var errors = new List<string>();
        var previewRows = new List<ImportPreviewRow>();
        // Hàng đã có dòng trong CHÍNH tệp này → dòng nào, tên gì. Trước đây dòng sau cùng mã / cùng mã vạch / cùng tên ghi đè dòng
        // trước: ba mặt hàng trùng mã chỉ còn một mà app báo «Nhập thành công».
        var seenInFile = new Dictionary<Guid, (string Where, string Name)>();
        var duplicateRows = new List<string>();
        var recoded = new List<string>();
        var barcodeDropped = new List<string>();
        var negativeStock = new List<string>();
        var zeroPrices = new List<string>();
        var tinyPrices = new List<string>();
        var inferredBilling = new List<string>();
        var rowCodes = new Dictionary<string, string>(StringComparer.Ordinal);
        ILookup<string, PosProduct>? namesakes = null;
        HashSet<string>? codesInFile = null;
        Dictionary<string, string?>? fileBarcodes = null;
        var canViewCost = await CanViewCostAsync();
        var countByType = new Dictionary<PosProductType, int>();
        // Hàng đã tạo / sửa trong lần nhập này → đồng bộ đơn vị cơ bản sau khi lưu.
        var touched = new List<PosProduct>();
        // Ô «Size khác» có dữ liệu → tạo / sửa giá size sau khi hàng đã lưu (cần mã hàng cuối cùng).
        var sizeCells = new List<(PosProduct Product, PosProductExcelImportParser.ImportRow Row, int Line)>();
        var toppingCells = new List<PosToppingGroupExcel.Cell>();

        var existingProducts = await dbContext.PosProducts
            .AsTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null)
            .ToListAsync();
        // Giá TRƯỚC khi nhập: một size có thể nằm ở 3 chỗ (giá bán sheet hàng / BienThe / DonVi). Mỗi sheet chỉ
        // ghi giá khi ô đó KHÁC giá cũ — trước đây sheet nạp sau ghi đè giá cũ lên ô người dùng vừa sửa ở sheet
        // khác (sửa giá size ở DonVi mà máy bán vẫn giá BienThe cũ).
        var priceSnap = new ImportPriceSnapshot
        {
            Product = existingProducts.ToDictionary(p => p.Id, p => p.BasePrice),
            Variant = await dbContext.PosProductVariants.AsNoTracking()
                .Where(v => v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id, v => v.BasePrice),
            Unit = await dbContext.PosProductUnits.AsNoTracking()
                .Where(u => u.StoreId == storeId && u.Deleted == null)
                .ToDictionaryAsync(u => u.Id, u => u.BasePrice),
        };
        var byCode = new Dictionary<string, PosProduct>(StringComparer.OrdinalIgnoreCase);
        var byBarcode = new Dictionary<string, PosProduct>(StringComparer.OrdinalIgnoreCase);
        // Dòng không ghi mã hàng / mã vạch → khớp hàng đã có theo tên giống hệt (giữ dấu) để nhập lại không nhân đôi.
        var byName = new Dictionary<string, PosProduct>();
        foreach (var p in existingProducts.OrderBy(p => p.CreatedAt))
        {
            if (!string.IsNullOrWhiteSpace(p.ProductCode))
                byCode[p.ProductCode] = p;
            if (!string.IsNullOrWhiteSpace(p.Barcode) && !byBarcode.ContainsKey(p.Barcode))
                byBarcode[p.Barcode] = p;
            byName.TryAdd(PosProductNameMatch.ExactKey(p.Name), p);
        }

        var nextByPrefix = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase)
        {
            ["HH"] = NextCodeNumber(existingProducts, "HH"),
            ["DV"] = NextCodeNumber(existingProducts, "DV"),
            ["CB"] = NextCodeNumber(existingProducts, "CB"),
            ["NVL"] = NextCodeNumber(existingProducts, "NVL"),
            ["TP"] = NextCodeNumber(existingProducts, "TP"),
        };
        var usedCodes = new HashSet<string>(existingProducts.Select(p => p.ProductCode), StringComparer.OrdinalIgnoreCase);
        // Chỉ mục duy nhất (StoreId, ProductCode) tính cả hàng ĐÃ XOÁ: mã tự cấp / mã ghi trong file trùng hàng đã xoá
        // làm SaveChanges lỗi 23505 → cả file báo lỗi hệ thống. Coi mã hàng đã xoá là đã dùng.
        usedCodes.UnionWith(await dbContext.PosProducts.IgnoreQueryFilters().AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted != null)
            .Select(p => p.ProductCode)
            .ToListAsync());
        var sellProfile = await StoreSellProfileAsync(storeId);

        string NextTypedCode(PosProductType type)
        {
            var prefix = PosProductTypeRules.CodePrefix(type);
            var n = nextByPrefix[prefix];
            string candidate;
            do
            {
                candidate = $"{prefix}{n:D5}";
                n++;
            } while (usedCodes.Contains(candidate));
            usedCodes.Add(candidate);
            nextByPrefix[prefix] = n;
            return candidate;
        }

        var catalogRows = await dbContext.PosBarcodeCatalog
            .AsTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .ToListAsync();
        var catalogCache = catalogRows
            .Where(x => !string.IsNullOrWhiteSpace(x.Barcode))
            .GroupBy(x => x.Barcode.Trim(), StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key.ToLowerInvariant(), g => g.OrderBy(x => x.CreatedAt).First(),
                StringComparer.OrdinalIgnoreCase);

        // Nhập Excel chỉ đòi quyền Thêm hàng; dòng khớp hàng ĐÃ CÓ là sửa hàng → phải có thêm quyền Sửa. Trước đây
        // người chỉ được thêm hàng vẫn sửa giá cả danh mục, ngừng KD, đổi loại hàng, đổi mã hàng loạt qua Excel.
        var canEditExisting = await HasModuleActionAsync("PosProducts", ModulePermissionAction.Edit);
        var skippedNoEdit = 0;
        var createdCodes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        foreach (var (sourceRow, i) in rows.Select((r, idx) => (r, idx + 1)))
        {
            var row = sourceRow;
            var where = RowLabel(row, i);
            // Kiểm tra trước khi thêm gì vào DbContext — dòng lỗi không để lại hàng / nhóm dở dang.
            if (PosProductExcelImportParser.ValidateRow(row) is string invalid)
            {
                errors.Add($"{where} «{row.Name}»: {invalid}");
                continue;
            }
            var match = PosProductExcelImportParser.MatchExisting(row, byCode, byBarcode, byName);
            if (match != null && seenInFile.TryGetValue(match.Id, out var first))
            {
                var sameName = PosProductNameMatch.ExactKey(first.Name) == PosProductNameMatch.ExactKey(row.Name);
                var byItsCode = !string.IsNullOrWhiteSpace(row.ProductCode)
                                && byCode.TryGetValue(row.ProductCode.Trim(), out var codeOwner) && codeOwner.Id == match.Id;
                if (sameName && (byItsCode || string.IsNullOrWhiteSpace(row.ProductCode)))
                {
                    duplicateRows.Add($"{where} «{row.Name}» (trùng {first.Where.ToLower()})");
                    continue;
                }
                if (byItsCode)
                {
                    // Cùng mã, khác tên: hai mặt hàng khác nhau. Tên này đã có trong cửa hàng (lần nhập trước cấp mã mới) → dùng lại.
                    // Bỏ qua hàng cùng tên nhưng có dòng riêng (mã khác) trong tệp, không thì mỗi lần nhập lại sinh thêm một hàng.
                    namesakes ??= existingProducts.ToLookup(p => PosProductNameMatch.ExactKey(p.Name));
                    codesInFile ??= rows.Where(r => !string.IsNullOrWhiteSpace(r.ProductCode)).Select(r => r.ProductCode!.Trim())
                        .ToHashSet(StringComparer.OrdinalIgnoreCase);
                    match = namesakes[PosProductNameMatch.ExactKey(row.Name)]
                        .FirstOrDefault(p => !seenInFile.ContainsKey(p.Id) && !codesInFile.Contains(p.ProductCode));
                    if (match == null) recoded.Add($"{where} «{row.Name}» (mã {row.ProductCode} đã dùng ở {first.Where.ToLower()} «{first.Name}»)");
                    row = row with { ProductCode = match?.ProductCode, Present = row.Present & ~PosImportCols.Barcode, Barcode = null };
                }
                else
                {
                    // Cùng mã vạch, khác hàng: giữ mã vạch cho dòng đầu, dòng này vẫn thành hàng riêng.
                    barcodeDropped.Add($"{where} «{row.Name}» ({row.Barcode} đã dùng ở {first.Where.ToLower()} «{first.Name}»)");
                    row = row with { Barcode = null, Present = row.Present & ~PosImportCols.Barcode };
                    match = null;
                }
            }
            // Mã vạch đang thuộc hàng KHÁC trong cửa hàng (quét ra hai hàng thì máy bán chọn nhầm). Trừ khi chính tệp này đổi mã vạch của
            // hàng kia (xuất ra, hoán đổi hai mã rồi nhập lại).
            if (match != null && !string.IsNullOrWhiteSpace(row.Barcode) && byBarcode.TryGetValue(row.Barcode.Trim(), out var holder)
                && holder.Id != match.Id && string.Equals(holder.Barcode, row.Barcode.Trim(), StringComparison.OrdinalIgnoreCase))
            {
                fileBarcodes ??= rows.Where(r => !string.IsNullOrWhiteSpace(r.ProductCode) && r.Has(PosImportCols.Barcode))
                    .GroupBy(r => r.ProductCode!.Trim(), StringComparer.OrdinalIgnoreCase)
                    .ToDictionary(g => g.Key, g => g.First().Barcode?.Trim(), StringComparer.OrdinalIgnoreCase);
                var released = fileBarcodes.TryGetValue(holder.ProductCode, out var next)
                               && !string.Equals(next, row.Barcode.Trim(), StringComparison.OrdinalIgnoreCase);
                if (!released)
                {
                    barcodeDropped.Add($"{where} «{row.Name}» ({row.Barcode} đang dùng ở hàng «{holder.Name}»)");
                    row = row with { Barcode = null, Present = row.Present & ~PosImportCols.Barcode };
                }
            }
            if (!canEditExisting && PosProductExcelImportParser.MatchExisting(row, byCode, byBarcode, byName) is { } owned
                && !createdCodes.Contains(owned.ProductCode))
            {
                skippedNoEdit++;
                errors.Add($"{where} «{row.Name}»: trùng hàng đã có «{owned.ProductCode}» — tài khoản không có quyền Sửa hàng hóa nên bỏ qua.");
                continue;
            }
            var addedThisRow = new List<object>();
            PosProduct? newEntity = null;
            try
            {
                Guid? catId = null;
                if (!string.IsNullOrWhiteSpace(row.CategoryName))
                {
                    var key = row.CategoryName.Trim().ToLower();
                    var levels = row.CategoryName.Split(">>", StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
                    if (levels.Length > 1)
                    {
                        Guid? parent = null;
                        foreach (var level in levels)
                        {
                            var levelKey = (parent, level.ToLower());
                            if (!categoryTree.TryGetValue(levelKey, out var levelId))
                            {
                                var node = new PosProductCategory
                                {
                                    Id = Guid.NewGuid(), StoreId = storeId, Name = level, ParentId = parent,
                                    IsActive = true, CreatedBy = CurrentUserEmail,
                                };
                                dbContext.PosProductCategories.Add(node);
                                categoryTree[levelKey] = levelId = node.Id;
                                categories.TryAdd(level.ToLower(), node.Id);
                            }
                            parent = levelId;
                        }
                        catId = parent;
                    }
                    else if (!categories.TryGetValue(key, out var cid))
                    {
                        var cat = new PosProductCategory
                        {
                            Id = Guid.NewGuid(), StoreId = storeId, Name = row.CategoryName.Trim(),
                            IsActive = true, CreatedBy = CurrentUserEmail,
                        };
                        dbContext.PosProductCategories.Add(cat);
                        categories[key] = cat.Id;
                        categoryTree.TryAdd((null, key), cat.Id);
                        catId = cat.Id;
                    }
                    else catId = cid;
                }

                Guid? brandId = await EnsureMasterAsync(row.BrandName, brands, name =>
                {
                    var e = new PosProductBrand { Id = Guid.NewGuid(), StoreId = storeId, Name = name, IsActive = true, CreatedBy = CurrentUserEmail };
                    dbContext.PosProductBrands.Add(e);
                    return e.Id;
                });

                Guid? supplierId = await EnsureMasterAsync(row.SupplierName, suppliers, name =>
                {
                    var e = new PosSupplier
                    {
                        Id = Guid.NewGuid(), StoreId = storeId, Name = name, IsActive = true, CreatedBy = CurrentUserEmail,
                        SupplierCode = "NCC" + (nextSupplierNo++ ?? 1).ToString("D4"),
                    };
                    dbContext.PosSuppliers.Add(e);
                    return e.Id;
                });

                Guid? locId = await EnsureMasterAsync(row.LocationName, locations, name =>
                {
                    var e = new PosStorageLocation { Id = Guid.NewGuid(), StoreId = storeId, Name = name, IsActive = true, CreatedBy = CurrentUserEmail };
                    dbContext.PosStorageLocations.Add(e);
                    return e.Id;
                });

                var entity = match;

                var isNew = entity == null;
                if (isNew && row.OnHandQty < 0)
                {
                    // Tồn âm của phần mềm cũ là hàng bán mà không nhập kho; đưa vào sẽ thành tồn đầu kỳ âm và làm sai giá vốn.
                    negativeStock.Add($"{where} «{row.Name}» ({row.OnHandQty:0.###})");
                    row = row with { OnHandQty = 0 };
                }
                if (entity == null)
                {
                    if (!row.Has(PosImportCols.Unit))
                        row = row with { BaseUnitName = PosUnitDefaults.For(sellProfile, row.ProductType) };
                    var code = row.ProductCode?.Trim();
                    if (string.IsNullOrEmpty(code) || usedCodes.Contains(code))
                        code = NextTypedCode(row.ProductType);
                    else
                        usedCodes.Add(code);

                    entity = new PosProduct
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        ProductCode = code,
                        IsActive = true,
                        CreatedBy = CurrentUserEmail,
                        // Topping mới: quán FnB mặc định không quản lý tồn (xem DefaultToppingTrackStockAsync).
                        ToppingTrackStock = row.ProductType != PosProductType.Topping || sellProfile != PosSellProfile.Restaurant,
                    };
                    dbContext.PosProducts.Add(entity);
                    var baseUnit = new PosProductUnit
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        ProductId = entity.Id,
                        UnitName = row.BaseUnitName,
                        ConversionRate = 1,
                        BasePrice = row.BasePrice,
                        IsDirectSale = row.IsDirectSale,
                        IsBaseUnit = true,
                        IsActive = true,
                        CreatedBy = CurrentUserEmail,
                    };
                    dbContext.PosProductUnits.Add(baseUnit);
                    addedThisRow.Add(entity);
                    addedThisRow.Add(baseUnit);
                    newEntity = entity;
                    byCode[code] = entity;
                }
                seenInFile[entity.Id] = (where, row.Name);
                if (row.RowKey != null) rowCodes[row.RowKey] = entity.ProductCode;

                // Khớp theo tên (file không có mã hàng / mã vạch): chỉ cập nhật ô có dữ liệu, không xóa mã vạch,
                // đơn vị, loại hàng… của hàng đã có.
                if (!isNew && string.IsNullOrWhiteSpace(row.ProductCode) && string.IsNullOrWhiteSpace(row.Barcode))
                {
                    if (catId != null) entity.CategoryId = catId;
                    if (brandId != null) entity.BrandId = brandId;
                    if (supplierId != null) entity.SupplierId = supplierId;
                    if (locId != null) entity.StorageLocationId = locId;
                    if (row.BasePrice > 0) entity.BasePrice = row.BasePrice;
                    if (row.CostPrice > 0 && canViewCost) entity.CostPrice = row.CostPrice;
                    if (row.MinStockQty > 0) entity.MinStockQty = row.MinStockQty;
                    if (row.MaxStockQty > 0) entity.MaxStockQty = row.MaxStockQty;
                    if (row.IsActive is bool act) entity.IsActive = act;
                    if (row.Weight != null) entity.Weight = row.Weight;
                    if (!string.IsNullOrWhiteSpace(row.Description)) entity.Description = row.Description;
                    if (SanitizeImportedImageUrl(row.ImageUrl) is { } img) entity.ImageUrl = img;
                    if (row.Has(PosImportCols.Unit)) entity.BaseUnitName = row.BaseUnitName;
                    entity.UpdatedAt = DateTime.UtcNow;
                    entity.UpdatedBy = CurrentUserEmail;
                    touched.Add(entity);
                    if (!string.IsNullOrWhiteSpace(row.OtherSizes)) sizeCells.Add((entity, row, i));
                    if (!string.IsNullOrWhiteSpace(row.ToppingGroups)) toppingCells.Add(new(entity, row.ToppingGroups, where));
                    if (row.Has(PosImportCols.Vat)) ApplyImportedVat(entity, row);
                    ApplyImportedBilling(entity, row, isNew: false, where, errors, inferredBilling);
                    countByType[entity.ProductType] = countByType.GetValueOrDefault(entity.ProductType) + 1;
                    updated++;
                    AddPreview(entity, "update");
                    continue;
                }

                // CHỈ ghi những cột THỰC SỰ có trong file. Trước đây mọi cột đều gán vô điều kiện, nên một file
                // cắt bớt cột (vd chỉ còn Mã hàng + Tên hàng để sửa tên) là xóa sạch mã vạch, nhóm hàng,
                // NCC, mô tả, trọng lượng, tồn thấp / cao và đưa giá bán về 0.
                entity.Name = row.Name;
                if (row.Has(PosImportCols.Barcode)) entity.Barcode = row.Barcode;
                if (row.Has(PosImportCols.Category)) entity.CategoryId = catId;
                if (row.Has(PosImportCols.Brand)) entity.BrandId = brandId;
                if (row.Has(PosImportCols.Supplier)) entity.SupplierId = supplierId;
                if (row.Has(PosImportCols.Location)) entity.StorageLocationId = locId;
                if (!isNew && row.Has(PosImportCols.Type) && entity.ProductType != row.ProductType
                    && await TypeChangeBlockReasonAsync(storeId, entity.Id, entity.Name, row.ProductType) is { } typeErr)
                    errors.Add($"{where} «{row.Name}»: giữ loại cũ — {typeErr}");
                else if (isNew || row.Has(PosImportCols.Type)) entity.ProductType = row.ProductType;
                // Tệp không có cột loại hàng: bán theo giờ / đêm chỉ có thể là dịch vụ.
                if (isNew && !row.Has(PosImportCols.Type) && !row.Has(PosImportCols.TypeFromSheet) && entity.ProductType == PosProductType.Goods
                    && PosServiceBillingText.TimedUnit(row.BaseUnitName) != null)
                    entity.ProductType = PosProductType.Service;
                ApplyImportedBilling(entity, row, isNew, where, errors, inferredBilling);
                if ((isNew || canViewCost) && row.Has(PosImportCols.Cost)) entity.CostPrice = row.CostPrice;
                if (row.Has(PosImportCols.Price)) entity.BasePrice = row.BasePrice;
                if (row.Has(PosImportCols.Vat)) ApplyImportedVat(entity, row);
                // Tồn kho chỉ đổi khi tạo mới — cập nhật Excel không ghi đè phiếu nhập/bán/kiểm.
                if (isNew && row.Has(PosImportCols.Stock))
                    entity.OnHandQty = row.OnHandQty;
                else if (!isNew && row.Has(PosImportCols.Stock) && row.OnHandQty != entity.OnHandQty)
                    stockIgnored++;
                if (row.Has(PosImportCols.MinStock)) entity.MinStockQty = row.MinStockQty;
                if (row.Has(PosImportCols.MaxStock)) entity.MaxStockQty = row.MaxStockQty;
                if (isNew || row.Has(PosImportCols.Unit)) entity.BaseUnitName = row.BaseUnitName;
                if (isNew || row.Has(PosImportCols.DirectSale)) entity.IsDirectSale = row.IsDirectSale;
                if (row.IsActive is bool active)
                    entity.IsActive = active;
                if (row.Has(PosImportCols.Weight)) entity.Weight = row.Weight;
                if (row.Has(PosImportCols.Desc)) entity.Description = row.Description;
                if (SanitizeImportedImageUrl(row.ImageUrl) is { } newImg)
                    entity.ImageUrl = newImg;
                // «Bán số lẻ»: theo cột nếu có; hàng mới có tồn đầu lẻ (2,5 kg) thì tự bật — trước đây nhận tồn lẻ
                // nhưng cờ tắt nên không bán / nhập lẻ được. Seri / gói buổi / tính giờ bị NormalizeByProductType tắt lại.
                if (row.Has(PosImportCols.DecimalQty) && row.AllowDecimalQty is bool dq)
                    entity.AllowDecimalQty = dq;
                else if (isNew && (!PosQtyRules.IsWhole(entity.OnHandQty) || PosQtyRules.IsMeasuredUnit(entity.BaseUnitName)))
                    entity.AllowDecimalQty = true;
                var qtyBeforeNormalize = entity.OnHandQty;
                NormalizeByProductType(entity);
                if (isNew)
                {
                    // Tồn đầu kỳ vào thẻ kho (giá trị theo giá vốn). Chi nhánh để trống → chi nhánh đang thao tác, cùng
                    // chi nhánh interceptor cộng tồn cho hàng mới (một lần, khi thêm hàng).
                    var opening = PosStockRecording.RecordOpening(
                        dbContext, storeId, entity.Id, null, entity.OnHandQty, entity.CostPrice, CurrentUserEmail,
                        "Tồn đầu kỳ khi nhập Excel");
                    if (opening != null) addedThisRow.Add(opening);
                }
                else
                {
                    // Cột «Loại hàng» đổi hàng đang có tồn sang dịch vụ / combo không theo dõi tồn → tồn về 0 có thẻ kho.
                    await PosStockRecording.RecordStopTrackingAsync(
                        dbContext, storeId, entity, qtyBeforeNormalize, CurrentUserEmail);
                }
                if (!string.IsNullOrWhiteSpace(row.PrinterName))
                {
                    // Một ô nhiều máy («KitchenA,BartenderD», «Bếp 1, Tem quầy»): tên máy in thật trước, rồi mã máy in.
                    var cell = row.PrinterName.Trim();
                    var tokens = printers.ContainsKey(cell.ToLower()) ? [cell] : PosPrinterSlots.SplitCell(cell);
                    Guid? kitchenId = null, labelId = null;
                    var codes = new List<string>();
                    var unknown = new List<string>();
                    foreach (var token in tokens)
                    {
                        if (printers.TryGetValue(token.ToLower(), out var pid))
                        {
                            if (labelPrinterIds.Contains(pid)) labelId ??= pid;
                            else kitchenId ??= pid;
                        }
                        else if (PosPrinterSlots.Normalize(token) is { } code) codes.Add(code);
                        else unknown.Add(token);
                    }
                    var bySlot = PosPrinterSlotAssigner.Resolve(codes, slotPrinters);
                    kitchenId ??= bySlot.Kitchen;
                    labelId ??= bySlot.Label;
                    // Giữ mã trên món: đặt mã cho máy in thật sau này là món tự gán, không phải nhập lại tệp.
                    entity.PrinterSlotCodes = PosPrinterSlots.Join(codes);
                    if (kitchenId != null) entity.DefaultPrinterId = kitchenId;
                    if (labelId != null) entity.DefaultLabelPrinterId = labelId;
                    foreach (var code in codes.Where(c => !slotPrinters.ContainsKey(c)))
                        unassignedSlots[code] = unassignedSlots.GetValueOrDefault(code) + 1;
                    if (unknown.Count > 0)
                        errors.Add($"{where} «{row.Name}»: không có máy in đang bật tên «{string.Join(", ", unknown)}» — bỏ qua phần này của cột Máy in");
                }

                // Đổi mã hàng: phải ghi mã mới vào cột «Mã hàng mới». Sửa thẳng cột «Mã hàng» thì hệ thống
                // coi là hàng khác và tạo thêm bản mới.
                var newCode = row.NewProductCode?.Trim();
                if (!string.IsNullOrEmpty(newCode) &&
                    !string.Equals(newCode, entity.ProductCode, StringComparison.OrdinalIgnoreCase))
                {
                    if (usedCodes.Contains(newCode))
                    {
                        errors.Add($"{where} «{row.Name}»: mã hàng mới «{newCode}» đã có hàng khác dùng — giữ mã cũ");
                    }
                    else
                    {
                        var oldCode = entity.ProductCode;
                        usedCodes.Remove(oldCode);
                        usedCodes.Add(newCode);
                        byCode.Remove(oldCode);
                        entity.ProductCode = newCode;
                        byCode[newCode] = entity;
                        if (row.RowKey != null) rowCodes[row.RowKey] = newCode;
                        renamed++;
                    }
                }

                entity.UpdatedAt = DateTime.UtcNow;
                entity.UpdatedBy = CurrentUserEmail;
                touched.Add(entity);
                countByType[entity.ProductType] = countByType.GetValueOrDefault(entity.ProductType) + 1;

                if (!string.IsNullOrWhiteSpace(row.Barcode))
                {
                    byBarcode[row.Barcode.Trim()] = entity;
                    var ck = row.Barcode.Trim().ToLower();
                    if (catalogCache.TryGetValue(ck, out var catRow))
                    {
                        catRow.Name = row.Name;
                        catRow.UnitName = entity.BaseUnitName;
                        if (!string.IsNullOrWhiteSpace(row.BrandName)) catRow.BrandName = row.BrandName;
                        if (!string.IsNullOrWhiteSpace(row.CategoryName)) catRow.CategoryName = row.CategoryName;
                        catRow.UpdatedAt = DateTime.UtcNow;
                    }
                    else
                    {
                        var catRowNew = new PosBarcodeCatalog
                        {
                            Id = Guid.NewGuid(),
                            StoreId = storeId,
                            Barcode = row.Barcode.Trim(),
                            Name = row.Name,
                            UnitName = entity.BaseUnitName,
                            BrandName = row.BrandName,
                            CategoryName = row.CategoryName,
                            IsActive = true,
                            CreatedBy = CurrentUserEmail,
                        };
                        dbContext.PosBarcodeCatalog.Add(catRowNew);
                        addedThisRow.Add(catRowNew);
                        catalogCache[ck] = catRowNew;
                    }
                }
                byName.TryAdd(PosProductNameMatch.ExactKey(row.Name), entity);
                if (!string.IsNullOrWhiteSpace(row.OtherSizes)) sizeCells.Add((entity, row, i));
                if (!string.IsNullOrWhiteSpace(row.ToppingGroups)) toppingCells.Add(new(entity, row.ToppingGroups, where));
                if (entity.IsActive && entity.IsDirectSale && entity.BasePrice == 0) zeroPrices.Add($"{where} «{row.Name}»");
                else if (entity.BasePrice is > 0 and < 1000 && row.Has(PosImportCols.Price))
                    tinyPrices.Add($"{where} «{row.Name}»: {entity.BasePrice:0.##}đ");
                if (isNew)
                {
                    created++;
                    createdCodes.Add(entity.ProductCode);
                }
                else updated++;
                AddPreview(entity, isNew ? "new" : "update");
            }
            catch (Exception ex)
            {
                // Bỏ hàng / đơn vị vừa thêm của dòng lỗi để không lưu bản dở dang.
                foreach (var e in addedThisRow)
                    dbContext.Entry(e).State = EntityState.Detached;
                if (newEntity != null)
                {
                    byCode.Remove(newEntity.ProductCode);
                    seenInFile.Remove(newEntity.Id);
                }
                if (errors.Count < 20) logger.LogWarning(ex, "POS product import row {Row} failed", row.Line);
                errors.Add($"{where}: {UserErrorText.For(ex, "chưa nhập được dòng này, xem lại các ô rồi nhập lại")}");
            }

            void AddPreview(PosProduct p, string action)
            {
                if (!preview || previewRows.Count >= MaxPreviewRows) return;
                previewRows.Add(new ImportPreviewRow(row.Line, action, p.ProductCode, p.Name, row.CategoryName?.Replace(">>", " › "),
                    p.BaseUnitName, canViewCost ? p.CostPrice : 0, p.BasePrice, p.OnHandQty, PosProductTypeRules.DisplayName(p.ProductType),
                    p.ProductType == PosProductType.Service ? PosServiceBillingText.Format(p) : null));
            }
        }

        static string Sample(IReadOnlyCollection<string> items) => PosProductExcelImportParser.Sample(items);
        if (duplicateRows.Count > 0)
            sheetWarnings.Add($"{duplicateRows.Count} dòng lặp lại hàng đã có ở dòng trên — bỏ qua, giữ dòng đầu. Nếu là size khác, ghi vào cột "
                              + $"«{OtherSizesHeader}» (L=35000): {Sample(duplicateRows)}");
        if (recoded.Count > 0)
            sheetWarnings.Add($"{recoded.Count} dòng dùng trùng mã với hàng khác tên — đã cấp mã mới để không mất hàng: {Sample(recoded)}");
        if (barcodeDropped.Count > 0)
            sheetWarnings.Add($"{barcodeDropped.Count} hàng trùng mã vạch với hàng khác — vẫn nhập nhưng không gán mã vạch: {Sample(barcodeDropped)}");
        if (negativeStock.Count > 0)
            sheetWarnings.Add($"{negativeStock.Count} hàng mới có tồn âm trong tệp — đặt tồn đầu kỳ là 0, kiểm kho để ghi số thật: {Sample(negativeStock)}");
        if (zeroPrices.Count > 0)
            sheetWarnings.Add($"{zeroPrices.Count} hàng đang bán có giá 0đ: {Sample(zeroPrices)}");
        if (tinyPrices.Count > 0)
            sheetWarnings.Add($"{tinyPrices.Count} hàng có giá dưới 1.000đ — kiểm tra có thiếu ba số 0 không: {Sample(tinyPrices)}");

        // Đơn vị / biến thể / thành phần đọc từ cùng dòng với hàng mang mã tạm → đổi về mã hàng thật; hàng của dòng lỗi thì bỏ theo.
        string? RealCode(string code) =>
            !PosProductExcelImportParser.IsRowRef(code) ? code : rowCodes.GetValueOrDefault(code);
        comboImportRows = comboImportRows
            .Select(x => (Combo: RealCode(x.ComboProductCode), Part: RealCode(x.ComponentProductCode), x.Qty))
            .Where(x => x.Combo != null && x.Part != null)
            .Select(x => new PosProductExcelImportParser.ComboLineImportRow(x.Combo!, x.Part!, x.Qty)).ToList();
        variantRows = variantRows.Where(x => RealCode(x.ProductCode) != null)
            .Select(x => x with { ProductCode = RealCode(x.ProductCode)! }).ToList();
        unitRows = unitRows.Where(x => RealCode(x.ProductCode) != null)
            .Select(x => x with { ProductCode = RealCode(x.ProductCode)! }).ToList();

        // Tệp lớn đọc mất nhiều giây: trong lúc đó máy khác có thể đã tạo NCC cùng mã → giữ khóa rồi cấp lại mã nối tiếp
        // ngay trước khi lưu, không để cả tệp hỏng vì trùng một mã NCC.
        var newSuppliers = dbContext.ChangeTracker.Entries<PosSupplier>()
            .Where(e => e.State == EntityState.Added).Select(e => e.Entity)
            .OrderBy(s => s.SupplierCode, StringComparer.Ordinal).ToList();
        await using (var codeTx = newSuppliers.Count == 0
            ? null
            : await PosStoreLock.BeginAsync(dbContext, storeId, PosStoreLock.Supplier))
        {
            if (codeTx != null)
            {
                var no = int.Parse((await PosPurchaseStockHelper.NextSupplierCodeAsync(dbContext, storeId))[3..]);
                foreach (var s in newSuppliers) s.SupplierCode = "NCC" + no++.ToString("D4");
            }
            await dbContext.SaveChangesAsync();
            if (codeTx != null) await codeTx.CommitAsync();
        }

        // Không có quyền Sửa: sheet Combo / BienThe / DonVi chỉ được áp cho hàng vừa tạo trong lần nhập này.
        if (!canEditExisting)
        {
            bool Own(string? code) => !string.IsNullOrWhiteSpace(code) && createdCodes.Contains(code.Trim());
            var before = comboImportRows.Count + variantRows.Count + unitRows.Count;
            comboImportRows = comboImportRows.Where(c => Own(c.ComboProductCode)).ToList();
            variantRows = variantRows.Where(v => Own(v.ProductCode)).ToList();
            unitRows = unitRows.Where(u => Own(u.ProductCode)).ToList();
            var dropped = before - comboImportRows.Count - variantRows.Count - unitRows.Count;
            if (dropped > 0)
                sheetWarnings.Add(
                    $"Bỏ qua {dropped} dòng ở sheet Combo / BienThe / DonVi của hàng đã có — tài khoản không có quyền Sửa hàng hóa.");
        }
        if (skippedNoEdit > 0)
            sheetWarnings.Add(
                $"Bỏ qua {skippedNoEdit} dòng trùng hàng đã có — tài khoản chỉ có quyền Thêm hàng hóa, không có quyền Sửa.");

        // Đơn vị cơ bản giữ giá bán / ĐVT riêng trong PosProductUnits và chính nó là giá POS dùng khi bán
        // theo đơn vị. Nhập Excel trước đây không đồng bộ, nên sửa giá bằng Excel mà máy bán vẫn giá cũ.
        var unitSyncErrors = new List<string>();
        try
        {
            await SyncBaseUnitsBatchAsync(storeId, touched, priceSnap);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "POS import base unit sync failed");
            unitSyncErrors.Add($"Không đồng bộ được đơn vị cơ bản sau khi nhập: {UserErrorText.For(ex, "máy chủ gặp lỗi, thử nhập lại sau ít phút")}");
        }

        var newToppings = touched.Where(p => p.ProductType == PosProductType.Topping && createdCodes.Contains(p.ProductCode)).ToList();
        if (toppingCells.Count > 0 || newToppings.Count > 0)
        {
            try
            {
                sheetWarnings.AddRange(await PosToppingGroupExcel.ApplyAsync(dbContext, storeId, toppingCells, newToppings, CurrentUserEmail));
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "POS topping group column import failed");
                sheetWarnings.Add($"Không áp dụng được cột «{PosToppingGroupExcel.Header}»: {UserErrorText.For(ex, "máy chủ gặp lỗi, thử nhập lại sau ít phút")}");
            }
        }

        var comboApplied = 0;
        var comboErrors = new List<string>();
        if (comboImportRows.Count > 0)
        {
            try
            {
                (comboApplied, comboErrors) = await ApplyImportedComboLinesAsync(
                    storeId, comboImportRows);
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "POS combo sheet import failed after product import");
                comboErrors.Add($"Không áp dụng được sheet Combo: {UserErrorText.For(ex, "máy chủ gặp lỗi, thử nhập lại sau ít phút")}");
            }
        }

        // Combo mới chưa có thành phần: bán được nhưng không trừ kho gì — tệp phần mềm khác thường không có danh sách thành phần.
        var newCombos = touched.Where(p => p.ProductType == PosProductType.Combo && createdCodes.Contains(p.ProductCode)).ToList();
        if (newCombos.Count > 0)
        {
            var comboIds = newCombos.Select(p => p.Id).ToList();
            var withLines = (await dbContext.PosProductComboLines.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null && comboIds.Contains(x.ComboProductId))
                .Select(x => x.ComboProductId).Distinct().ToListAsync()).ToHashSet();
            var empty = newCombos.Where(p => !withLines.Contains(p.Id)).Select(p => $"«{p.Name}»").ToList();
            if (empty.Count > 0)
                sheetWarnings.Add($"{empty.Count} combo chưa có thành phần (tệp không ghi) — bán được nhưng không trừ kho, thêm thành phần trên app: {Sample(empty)}");
        }

        var variantsApplied = 0;
        var variantErrors = new List<string>();
        // Cột «Size khác» ở sheet hàng → chạy qua đúng đường của sheet BienThe (size = biến thể _unit + ĐVT
        // quy đổi 1, như hộp «Size» trên app), TRƯỚC BienThe: ô nào khác giá cũ thì ô đó thắng (priceSnap).
        if (sizeCells.Count > 0)
        {
            try
            {
                var sizeRows = await BuildOtherSizeRowsAsync(storeId, sizeCells, variantErrors);
                if (sizeRows.Count > 0)
                {
                    var (applied, errs) = await ApplyImportedVariantsAsync(storeId, sizeRows, canViewCost, priceSnap);
                    variantsApplied += applied;
                    variantErrors.AddRange(errs);
                }
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "POS other-sizes column import failed");
                variantErrors.Add($"Không áp dụng được cột «{OtherSizesHeader}»: {UserErrorText.For(ex, "máy chủ gặp lỗi, thử nhập lại sau ít phút")}");
            }
        }
        if (variantRows.Count > 0)
        {
            try
            {
                var (applied, errs) = await ApplyImportedVariantsAsync(
                    storeId, variantRows, canViewCost, priceSnap);
                variantsApplied += applied;
                variantErrors.AddRange(errs);
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "POS variant sheet import failed");
                variantErrors.Add($"Không áp dụng được sheet BienThe: {UserErrorText.For(ex, "máy chủ gặp lỗi, thử nhập lại sau ít phút")}");
            }
        }

        var unitsApplied = 0;
        var unitErrors = new List<string>(unitSyncErrors);
        if (unitRows.Count > 0)
        {
            try
            {
                var (applied, errs) = await ApplyImportedUnitsAsync(storeId, unitRows, priceSnap);
                unitsApplied = applied;
                unitErrors.AddRange(errs);
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "POS unit sheet import failed");
                unitErrors.Add($"Không áp dụng được sheet DonVi: {UserErrorText.For(ex, "máy chủ gặp lỗi, thử nhập lại sau ít phút")}");
            }
        }

        if (unassignedSlots.Count > 0)
            sheetWarnings.Add(
                "Mã máy in chưa gắn máy thật: "
                + string.Join(", ", unassignedSlots.OrderBy(kv => kv.Key)
                    .Select(kv => $"{kv.Key} ({PosPrinterSlots.Find(kv.Key)?.Label}) {kv.Value} món"))
                + ". Đã lưu mã trên món — vào Thiết lập SBOX › Máy in, sửa máy in thật và chọn «Mã máy in» "
                + "(hoặc đặt tên máy «Máy in báo bếp A», «Pha chế B», «Tem C») là món tự in ra máy đó.");

        if (inferredBilling.Count > 0)
            sheetWarnings.Add(
                $"{inferredBilling.Count} dịch vụ được hiểu cách tính tiền theo đơn vị / tên — kiểm tra lại: "
                + string.Join("; ", inferredBilling.Take(8)) + (inferredBilling.Count > 8 ? "…" : ""));

        if (stockIgnored > 0)
            sheetWarnings.Add(
                $"{stockIgnored} dòng có «Tồn kho» khác hệ thống — nhập Excel KHÔNG đổi tồn của hàng đã có. "
                + "Sửa tồn bằng phiếu nhập hàng hoặc kiểm kho.");

        // Gộp mọi cảnh báo mức file / sheet vào một chỗ để app hiện được (trước đây comboErrors bị bỏ im lặng).
        var warnings = sheetWarnings
            .Concat(comboErrors)
            .Concat(variantErrors)
            .Concat(unitErrors)
            .ToList();

        var byType = countByType
            .OrderBy(kv => kv.Key)
            .Select(kv => new { type = kv.Key.ToString(), name = PosProductTypeRules.DisplayName(kv.Key), count = kv.Value })
            .ToList();

        return Ok(AppResponse<object>.Success(new
        {
            created,
            updated,
            renamed,
            total = rows.Count,
            errors,
            byType,
            comboLinesApplied = comboApplied,
            comboErrors,
            variantsApplied,
            variantErrors,
            unitsApplied,
            unitErrors,
            warnings,
            preview,
            rows = previewRows,
        }));
    }

    /// <summary>Cột «VAT (%)»: ô trống giữ thuế đang có.</summary>
    static void ApplyImportedVat(PosProduct p, PosProductExcelImportParser.ImportRow row)
    {
        if (row.VatRate is not decimal vat) return;
        p.VatExempt = row.VatExempt;
        p.VatRate = row.VatExempt ? 0 : vat;
    }

    /// <summary>
    /// Cột «Cách tính tiền» của dịch vụ. Ô giống thiết lập đang có → không đụng (giữ phụ thu, làm tròn riêng); ô trống ở hàng mới →
    /// đoán theo ĐVT «Giờ» / «Đêm» và tên «Gói 10 buổi», «Thẻ tập tháng» rồi liệt kê cho người dùng soát.
    /// </summary>
    static void ApplyImportedBilling(
        PosProduct p, PosProductExcelImportParser.ImportRow row, bool isNew, string where, List<string> errors, List<string> inferred)
    {
        if (p.ProductType != PosProductType.Service) return;
        if (row.Has(PosImportCols.Billing) && !string.IsNullOrWhiteSpace(row.Billing))
        {
            if (!isNew && string.Equals(row.Billing.Trim(), PosServiceBillingText.Format(p), StringComparison.OrdinalIgnoreCase)) return;
            if (PosServiceBillingText.Parse(row.Billing) is { } b) PosServiceBillingText.Apply(p, b);
            else errors.Add($"{where} «{row.Name}»: không hiểu cách tính tiền «{row.Billing}» — ghi như «Theo giờ», «Theo block 15 phút», «Gói 10 buổi; hạn 90 ngày»");
        }
        else if (isNew && PosServiceBillingText.Infer(row.Name, row.BaseUnitName) is { } guess)
        {
            PosServiceBillingText.Apply(p, guess);
            inferred.Add($"«{row.Name}» → {PosServiceBillingText.Format(p)}");
        }
    }

    /// <summary>
    /// Ô «Size khác» → dòng kiểu sheet BienThe. Size đã có (khớp theo tên ĐVT của biến thể _unit) giữ SKU / tên
    /// biến thể để chỉ đổi giá; size mới tạo như hộp «Size» trên app. Ô trống = giữ nguyên size đang có
    /// (xoá size làm trên app). Hàng có biến thể màu / thuộc tính → bỏ qua, sửa ở sheet BienThe.
    /// </summary>
    private async Task<List<PosProductExcelImportParser.VariantImportRow>> BuildOtherSizeRowsAsync(
        Guid storeId,
        List<(PosProduct Product, PosProductExcelImportParser.ImportRow Row, int Line)> cells,
        List<string> warnings)
    {
        var result = new List<PosProductExcelImportParser.VariantImportRow>();
        var ids = cells.Select(c => c.Product.Id).Distinct().ToList();
        var variants = await dbContext.PosProductVariants.AsNoTracking()
            .Where(v => v.StoreId == storeId && v.Deleted == null && ids.Contains(v.ProductId))
            .Select(v => new { v.ProductId, v.Name, v.SkuCode, v.AttributeJson })
            .ToListAsync();
        foreach (var (product, row, line) in cells)
        {
            var where = $"Dòng {(row.Line > 0 ? row.Line : line)} «{row.Name}» cột «{OtherSizesHeader}»";
            if (!PosProductTypeRules.CanHaveVariants(product.ProductType))
            {
                warnings.Add($"{where}: chỉ Hàng hóa / Dịch vụ có size — bỏ qua");
                continue;
            }
            var mine = variants.Where(v => v.ProductId == product.Id).ToList();
            if (mine.Any(v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson)))
            {
                warnings.Add($"{where}: hàng có biến thể màu / thuộc tính — sửa size ở sheet BienThe");
                continue;
            }
            var (sizes, errs) = PosProductExcelImportParser.ParseOtherSizes(row.OtherSizes);
            warnings.AddRange(errs.Select(e => $"{where}: {e}"));
            foreach (var (name, price) in sizes)
            {
                if (SameName(name, product.BaseUnitName))
                {
                    warnings.Add($"{where}: «{name}» là size mặc định (cột «Đơn vị») — giá sửa ở cột «Giá bán»");
                    continue;
                }
                var same = mine.FirstOrDefault(v =>
                    SameName(PosVariantStockHelper.UnitNameOf(v.AttributeJson), name));
                result.Add(new PosProductExcelImportParser.VariantImportRow(
                    product.ProductCode,
                    same?.Name ?? name,
                    same?.SkuCode,
                    null,
                    0,
                    price,
                    0,
                    null,
                    PosImportCols.Name | PosImportCols.Price,
                    $"{where} «{name}»"));
            }
        }
        return result;
    }

    /// <summary>Giá trước khi nhập — mỗi sheet chỉ ghi giá khi ô đó khác giá cũ (xem ImportExcelFile).</summary>
    internal sealed class ImportPriceSnapshot
    {
        public Dictionary<Guid, decimal> Product { get; init; } = new();
        public Dictionary<Guid, decimal> Variant { get; init; } = new();
        public Dictionary<Guid, decimal> Unit { get; init; } = new();

        /// <summary>Biến thể mà sheet BienThe đã đổi giá (hoặc vừa tạo) — DonVi không ghi đè giá các size này.</summary>
        public HashSet<Guid> VariantPriceFromSheet { get; } = new();

        public bool ProductPriceChanged(PosProduct p) =>
            !Product.TryGetValue(p.Id, out var old) || old != p.BasePrice;
    }

    static bool SameName(string? a, string? b) =>
        string.Equals(a?.Trim(), b?.Trim(), StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Đồng bộ ĐVT / giá / bán trực tiếp của đơn vị cơ bản cho cả lô hàng vừa nhập (một lượt truy vấn,
    /// một lượt lưu) — sửa tay dùng SyncBaseUnitAsync cho từng hàng, nhập Excel có thể cả nghìn dòng.
    /// Hàng có biến thể «size mặc định» (_unit = ĐVT gốc) thì giá biến thể đó đi theo «Giá bán» khi giá đổi —
    /// máy bán lấy giá biến thể, trước đây sửa «Giá bán» bằng Excel mà bán vẫn giá cũ.
    /// </summary>
    private async Task SyncBaseUnitsBatchAsync(Guid storeId, List<PosProduct> touched, ImportPriceSnapshot? snap = null)
    {
        var products = touched.DistinctBy(p => p.Id).ToList();
        if (products.Count == 0) return;
        var ids = products.Select(p => p.Id).ToList();

        var baseUnits = await dbContext.PosProductUnits
            .AsTracking()
            .Where(u => u.StoreId == storeId && u.Deleted == null && u.IsBaseUnit && ids.Contains(u.ProductId))
            .ToListAsync();
        var byProduct = baseUnits
            .GroupBy(u => u.ProductId)
            .ToDictionary(g => g.Key, g => g.OrderBy(u => u.CreatedAt).First());

        var priceChangedIds = snap == null
            ? []
            : products.Where(snap.ProductPriceChanged).Select(p => p.Id).ToList();
        var baseVariants = priceChangedIds.Count == 0
            ? []
            : await dbContext.PosProductVariants
                .AsTracking()
                .Where(v => v.StoreId == storeId && v.Deleted == null && priceChangedIds.Contains(v.ProductId))
                .ToListAsync();

        var now = DateTime.UtcNow;
        foreach (var p in products)
        {
            if (byProduct.TryGetValue(p.Id, out var unit))
            {
                if (unit.UnitName != p.BaseUnitName || unit.BasePrice != p.BasePrice ||
                    unit.IsDirectSale != p.IsDirectSale)
                {
                    unit.UnitName = p.BaseUnitName;
                    unit.BasePrice = p.BasePrice;
                    unit.IsDirectSale = p.IsDirectSale;
                    unit.UpdatedAt = now;
                    unit.UpdatedBy = CurrentUserEmail;
                }
            }
            else
            {
                dbContext.PosProductUnits.Add(new PosProductUnit
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = p.Id,
                    UnitName = string.IsNullOrWhiteSpace(p.BaseUnitName) ? "Cái" : p.BaseUnitName,
                    ConversionRate = 1,
                    BasePrice = p.BasePrice,
                    IsDirectSale = p.IsDirectSale,
                    IsBaseUnit = true,
                    IsActive = true,
                    CreatedBy = CurrentUserEmail,
                });
            }
            foreach (var v in baseVariants.Where(v => v.ProductId == p.Id))
            {
                if (!PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson)) continue;
                if (!SameName(PosVariantStockHelper.UnitNameOf(v.AttributeJson), p.BaseUnitName)) continue;
                if (PosVariantStockHelper.ParseConversionRate(v.AttributeJson) != 1 || v.BasePrice == p.BasePrice) continue;
                v.BasePrice = p.BasePrice;
                v.UpdatedAt = now;
                v.UpdatedBy = CurrentUserEmail;
            }
        }

        await dbContext.SaveChangesAsync();
    }

    /// <summary>
    /// Sheet «BienThe» → size / biến thể. Hàng hóa và dịch vụ; tồn chỉ ghi khi tạo mới (dịch vụ luôn 0).
    /// Size tạo trong app = biến thể «_unit» + ĐVT cùng tên (giá ở cả hai). Nhập Excel giữ hai bản ghi khớp nhau:
    /// đổi giá / tên size ở đây thì ĐVT cùng tên đổi theo; dòng mới của món chỉ có size (hoặc chưa có biến thể)
    /// được tạo thành size thật — trước đây thành biến thể không thuộc tính, máy bán mất luôn size mặc định.
    /// </summary>
    private async Task<(int Applied, List<string> Errors)> ApplyImportedVariantsAsync(
        Guid storeId,
        List<PosProductExcelImportParser.VariantImportRow> rows,
        bool canViewCost,
        ImportPriceSnapshot? snap = null)
    {
        var errors = new List<string>();
        var applied = 0;

        var products = await dbContext.PosProducts
            .AsTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null)
            .ToListAsync();
        var byCode = products
            .Where(p => !string.IsNullOrWhiteSpace(p.ProductCode))
            .GroupBy(p => p.ProductCode.ToLowerInvariant())
            .ToDictionary(g => g.Key, g => g.OrderBy(x => x.CreatedAt).First());

        var productIds = products.Select(p => p.Id).ToList();
        var existing = await dbContext.PosProductVariants
            .AsTracking()
            .Where(v => v.StoreId == storeId && v.Deleted == null && productIds.Contains(v.ProductId))
            .ToListAsync();
        var units = await dbContext.PosProductUnits
            .AsTracking()
            .Where(u => u.StoreId == storeId && u.Deleted == null && productIds.Contains(u.ProductId))
            .ToListAsync();
        var usedSkus = new HashSet<string>(existing.Select(v => v.SkuCode), StringComparer.OrdinalIgnoreCase);
        var changedProducts = new List<PosProduct>();
        var now = DateTime.UtcNow;

        foreach (var (row, i) in rows.Select((r, idx) => (r, idx + 1)))
        {
            if (!byCode.TryGetValue(row.ProductCode.ToLowerInvariant(), out var product))
            {
                errors.Add($"{row.Origin ?? $"BienThe dòng {i}"}: không tìm thấy mã hàng «{row.ProductCode}»");
                continue;
            }
            if (!PosProductTypeRules.CanHaveVariants(product.ProductType))
            {
                errors.Add($"{row.Origin ?? $"BienThe dòng {i}"} «{row.Name}»: «{product.ProductCode}» không phải Hàng hóa / Dịch vụ — chỉ hai loại này có biến thể");
                continue;
            }
            if (row.Name.Length > 500)
            {
                errors.Add($"{row.Origin ?? $"BienThe dòng {i}"}: tên biến thể dài quá 500 ký tự");
                continue;
            }
            if (row.BasePrice < 0 || row.CostPrice < 0)
            {
                errors.Add($"{row.Origin ?? $"BienThe dòng {i}"} «{row.Name}»: giá âm");
                continue;
            }

            var sku = row.SkuCode?.Trim();
            var entity = !string.IsNullOrEmpty(sku)
                ? existing.FirstOrDefault(v =>
                    v.ProductId == product.Id &&
                    string.Equals(v.SkuCode, sku, StringComparison.OrdinalIgnoreCase))
                : existing.FirstOrDefault(v =>
                    v.ProductId == product.Id &&
                    PosProductNameMatch.ExactKey(v.Name) == PosProductNameMatch.ExactKey(row.Name));

            var isNew = entity == null;
            if (entity == null)
            {
                if (string.IsNullOrEmpty(sku))
                {
                    for (var n = 1; n < 1000; n++)
                    {
                        var candidate = $"{product.ProductCode}-V{n:D2}";
                        if (usedSkus.Contains(candidate)) continue;
                        sku = candidate;
                        break;
                    }
                    sku ??= $"{product.ProductCode}-V{Guid.NewGuid().ToString("N")[..6]}";
                }
                else if (usedSkus.Contains(sku))
                {
                    errors.Add($"{row.Origin ?? $"BienThe dòng {i}"} «{row.Name}»: SKU «{sku}» đã dùng cho biến thể khác");
                    continue;
                }
                // Món chưa có biến thể thuộc tính (màu…) → dòng mới là một SIZE như hộp «Size» trên app tạo.
                // Hàng hóa ghi tồn riêng cho dòng mới thì vẫn là biến thể giữ tồn riêng như trước.
                var hasAttributeVariants = existing.Any(v =>
                    v.ProductId == product.Id && !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson));
                var hasSizes = existing.Any(v =>
                    v.ProductId == product.Id && PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson));
                var ownStock = PosProductTypeRules.TracksInventory(product.ProductType) &&
                               row.Has(PosImportCols.Stock) && row.OnHandQty != 0;
                var asSize = row.Attributes == null && !hasAttributeVariants && (hasSizes || !ownStock);
                if (asSize && SameName(row.Name, product.BaseUnitName))
                {
                    errors.Add($"{row.Origin ?? $"BienThe dòng {i}"} «{row.Name}»: trùng size mặc định của «{product.ProductCode}» — "
                               + "giá size mặc định sửa ở cột «Giá bán» sheet hàng");
                    continue;
                }
                usedSkus.Add(sku);
                entity = new PosProductVariant
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = product.Id,
                    SkuCode = sku,
                    AttributeJson = asSize ? PosVariantStockHelper.UnitOnlyAttributeJson(row.Name)
                        : row.Attributes is { Count: > 0 } attrs
                            ? PosVariantStockHelper.AttributeJson(attrs, product.BaseUnitName) : null,
                    IsActive = true,
                    CreatedBy = CurrentUserEmail,
                };
                dbContext.PosProductVariants.Add(entity);
                existing.Add(entity);
            }

            // Size: đổi tên dòng → đổi luôn tên ĐVT đi kèm (giữ hai bản ghi khớp nhau).
            var sizeUnitName = PosVariantStockHelper.IsUnitOnlyVariant(entity.AttributeJson)
                ? PosVariantStockHelper.UnitNameOf(entity.AttributeJson)
                : null;
            PosProductUnit? mirrorUnit = sizeUnitName == null
                ? null
                : units.FirstOrDefault(u => u.ProductId == product.Id && !u.IsBaseUnit && SameName(u.UnitName, sizeUnitName));
            var isBaseSize = sizeUnitName != null && SameName(sizeUnitName, product.BaseUnitName);
            if (!isNew && sizeUnitName != null && !isBaseSize &&
                SameName(entity.Name, sizeUnitName) && !SameName(row.Name, entity.Name))
            {
                if (units.Any(u => u.ProductId == product.Id && SameName(u.UnitName, row.Name)))
                {
                    errors.Add($"{row.Origin ?? $"BienThe dòng {i}"}: «{product.ProductCode}» đã có size / ĐVT «{row.Name}» — không đổi tên «{entity.Name}»");
                    continue;
                }
                entity.AttributeJson = PosVariantStockHelper.UnitOnlyAttributeJson(
                    row.Name, PosVariantStockHelper.ParseConversionRate(entity.AttributeJson));
                if (mirrorUnit != null)
                {
                    mirrorUnit.UnitName = row.Name.Trim();
                    mirrorUnit.UpdatedAt = now;
                    mirrorUnit.UpdatedBy = CurrentUserEmail;
                }
                sizeUnitName = row.Name.Trim();
            }

            entity.Name = row.Name;
            if (row.Has(PosImportCols.Barcode))
                entity.Barcode = string.IsNullOrWhiteSpace(row.Barcode) ? null : row.Barcode.Trim();
            // Chỉ ghi giá khi ô khác giá cũ: ô không sửa không đè giá vừa đổi ở sheet hàng / DonVi.
            var priceChanged = row.Has(PosImportCols.Price) &&
                               (isNew || snap == null ||
                                row.BasePrice != snap.Variant.GetValueOrDefault(entity.Id, entity.BasePrice));
            if (priceChanged)
            {
                entity.BasePrice = row.BasePrice;
                snap?.VariantPriceFromSheet.Add(entity.Id);
            }
            if (row.Has(PosImportCols.Cost) && (isNew || canViewCost)) entity.CostPrice = row.CostPrice;
            // Tồn biến thể chỉ ghi khi tạo mới — giống hàng hóa, không ghi đè phiếu nhập / bán / kiểm.
            if (isNew && row.Has(PosImportCols.Stock))
                entity.OnHandQty = PosVariantStockHelper.IsUnitOnlyVariant(entity.AttributeJson)
                                   || !PosProductTypeRules.TracksInventory(product.ProductType)
                    ? 0
                    : row.OnHandQty;
            if (row.IsActive is bool act) entity.IsActive = act;
            if (!isNew)
            {
                entity.UpdatedAt = now;
                entity.UpdatedBy = CurrentUserEmail;
            }

            // ĐVT đi kèm size: tạo khi thiếu (size mới), giá theo dòng này khi giá đổi.
            if (sizeUnitName != null && !isBaseSize)
            {
                if (mirrorUnit == null)
                {
                    mirrorUnit = new PosProductUnit
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        ProductId = product.Id,
                        UnitName = sizeUnitName,
                        ConversionRate = PosVariantStockHelper.ParseConversionRate(entity.AttributeJson),
                        BasePrice = entity.BasePrice,
                        IsDirectSale = true,
                        IsBaseUnit = false,
                        IsActive = true,
                        CreatedBy = CurrentUserEmail,
                    };
                    dbContext.PosProductUnits.Add(mirrorUnit);
                    units.Add(mirrorUnit);
                }
                else if (priceChanged && mirrorUnit.BasePrice != entity.BasePrice)
                {
                    mirrorUnit.BasePrice = entity.BasePrice;
                    mirrorUnit.UpdatedAt = now;
                    mirrorUnit.UpdatedBy = CurrentUserEmail;
                }
            }
            else if (isBaseSize && priceChanged && product.BasePrice != entity.BasePrice)
            {
                // Size mặc định có dòng riêng ở BienThe: giá đi theo «Giá bán» + ĐVT gốc.
                product.BasePrice = entity.BasePrice;
                product.UpdatedAt = now;
                product.UpdatedBy = CurrentUserEmail;
                foreach (var bu in units.Where(u => u.ProductId == product.Id && u.IsBaseUnit))
                {
                    bu.BasePrice = entity.BasePrice;
                    bu.UpdatedAt = now;
                    bu.UpdatedBy = CurrentUserEmail;
                }
            }
            if (!changedProducts.Any(p => p.Id == product.Id)) changedProducts.Add(product);
            applied++;
        }

        if (applied > 0)
        {
            // Biến thể mới có tồn (tồn đầu kỳ), cột «Đang bán» ngừng / bật lại biến thể, hàng chuyển sang quản lý tồn theo
            // biến thể → thẻ kho cho phần tồn hàng thay đổi, cùng lượt lưu (CSDL chưa đổi nên chụp «trước» lúc này vẫn đúng).
            // Cả cửa hàng đang được theo dõi (có thể hàng chục nghìn hàng) → dò thay đổi một lần thay vì mỗi lần đọc
            // ChangeTracker; SaveChanges dò lại đầy đủ trước khi lưu.
            dbContext.ChangeTracker.DetectChanges();
            var autoDetect = dbContext.ChangeTracker.AutoDetectChangesEnabled;
            dbContext.ChangeTracker.AutoDetectChangesEnabled = false;
            try
            {
                foreach (var p in changedProducts)
                {
                    var stockBefore = await PosVariantStockHelper.CaptureVariantStockAsync(dbContext, p.Id);
                    await PosVariantStockHelper.RecordVariantMembershipAsync(
                        dbContext, storeId, stockBefore, CurrentUserEmail, "Ngừng biến thể");
                }
            }
            finally
            {
                dbContext.ChangeTracker.AutoDetectChangesEnabled = autoDetect;
            }
            await dbContext.SaveChangesAsync();
            foreach (var p in changedProducts)
                await PosVariantStockHelper.SyncParentStockFromVariantsAsync(dbContext, p);
        }

        return (applied, errors);
    }

    /// <summary>
    /// Sheet «DonVi» → đơn vị bán quy đổi. Dòng đơn vị cơ bản chỉ đổi giá / bán trực tiếp / tên.
    /// ĐVT có biến thể «size» cùng tên: giá đổi ở đây thì biến thể đổi theo (máy bán lấy giá biến thể) — trừ khi
    /// cùng file đã đổi giá size đó ở BienThe (BienThe thắng, có cảnh báo nếu hai ô khác nhau).
    /// </summary>
    private async Task<(int Applied, List<string> Errors)> ApplyImportedUnitsAsync(
        Guid storeId,
        List<PosProductExcelImportParser.UnitImportRow> rows,
        ImportPriceSnapshot? snap = null)
    {
        var errors = new List<string>();
        var applied = 0;

        var products = await dbContext.PosProducts
            .AsTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null)
            .ToListAsync();
        var byCode = products
            .Where(p => !string.IsNullOrWhiteSpace(p.ProductCode))
            .GroupBy(p => p.ProductCode.ToLowerInvariant())
            .ToDictionary(g => g.Key, g => g.OrderBy(x => x.CreatedAt).First());

        var productIds = products.Select(p => p.Id).ToList();
        var existing = await dbContext.PosProductUnits
            .AsTracking()
            .Where(u => u.StoreId == storeId && u.Deleted == null && productIds.Contains(u.ProductId))
            .ToListAsync();
        var sizeVariants = (await dbContext.PosProductVariants
                .AsTracking()
                .Where(v => v.StoreId == storeId && v.Deleted == null && productIds.Contains(v.ProductId))
                .ToListAsync())
            .Where(v => PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
            .ToList();
        var now = DateTime.UtcNow;

        foreach (var (row, i) in rows.Select((r, idx) => (r, idx + 1)))
        {
            var where = row.Origin ?? $"DonVi dòng {i}";
            if (!byCode.TryGetValue(row.ProductCode.ToLowerInvariant(), out var product))
            {
                errors.Add($"{where}: không tìm thấy mã hàng «{row.ProductCode}»");
                continue;
            }
            if (row.UnitName.Length > 100)
            {
                errors.Add($"{where}: tên đơn vị dài quá 100 ký tự");
                continue;
            }
            if (row.BasePrice < 0)
            {
                errors.Add($"{where} «{row.UnitName}»: giá bán âm");
                continue;
            }

            var entity = existing.FirstOrDefault(u =>
                u.ProductId == product.Id &&
                string.Equals(u.UnitName, row.UnitName, StringComparison.OrdinalIgnoreCase));
            var baseUnit = existing.FirstOrDefault(u => u.ProductId == product.Id && u.IsBaseUnit);
            var isBase = entity != null && entity.IsBaseUnit;
            var isNew = entity == null;

            if (entity == null)
            {
                if (row.ConversionRate <= 0)
                {
                    errors.Add($"{where} «{row.UnitName}»: «Quy đổi» phải > 0 (1 {row.UnitName} = mấy {product.BaseUnitName})");
                    continue;
                }
                if (baseUnit == null)
                {
                    errors.Add($"{where} «{row.UnitName}»: hàng «{product.ProductCode}» chưa có đơn vị cơ bản");
                    continue;
                }
                entity = new PosProductUnit
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = product.Id,
                    UnitName = row.UnitName,
                    ConversionRate = row.ConversionRate,
                    IsBaseUnit = false,
                    IsActive = true,
                    CreatedBy = CurrentUserEmail,
                };
                dbContext.PosProductUnits.Add(entity);
                existing.Add(entity);
            }
            else if (!isBase && row.ConversionRate > 0)
            {
                entity.ConversionRate = row.ConversionRate;
            }

            var mirror = isBase
                ? null
                : sizeVariants.FirstOrDefault(v =>
                    v.ProductId == product.Id && SameName(PosVariantStockHelper.UnitNameOf(v.AttributeJson), entity.UnitName));
            if (row.Has(PosImportCols.Price))
            {
                // Ô giá không sửa → giữ giá hiện tại (có thể vừa đổi theo sheet hàng / BienThe).
                var changed = isNew || snap == null ||
                              row.BasePrice != snap.Unit.GetValueOrDefault(entity.Id, entity.BasePrice);
                if (changed && mirror != null && snap != null && snap.VariantPriceFromSheet.Contains(mirror.Id))
                {
                    if (row.BasePrice != mirror.BasePrice)
                        errors.Add($"{where} «{row.UnitName}»: giá khác sheet BienThe — giữ giá BienThe "
                                   + mirror.BasePrice.ToString("#,##0.##", System.Globalization.CultureInfo.GetCultureInfo("vi-VN")));
                }
                else if (changed)
                {
                    entity.BasePrice = row.BasePrice;
                    if (mirror != null && mirror.BasePrice != row.BasePrice)
                    {
                        mirror.BasePrice = row.BasePrice;
                        mirror.UpdatedAt = now;
                        mirror.UpdatedBy = CurrentUserEmail;
                    }
                }
            }
            if (mirror != null && !isNew && row.ConversionRate > 0 &&
                PosVariantStockHelper.ParseConversionRate(mirror.AttributeJson) != row.ConversionRate)
            {
                mirror.AttributeJson = PosVariantStockHelper.UnitOnlyAttributeJson(entity.UnitName, row.ConversionRate);
                mirror.UpdatedAt = now;
                mirror.UpdatedBy = CurrentUserEmail;
            }
            if (row.IsDirectSale is bool direct) entity.IsDirectSale = direct;
            // Đơn vị cơ bản dùng mã vạch của hàng hóa — không gán mã riêng.
            if (!entity.IsBaseUnit && row.Has(PosImportCols.Barcode))
            {
                var code = string.IsNullOrWhiteSpace(row.Barcode) ? null : row.Barcode.Trim();
                if (code != null && !string.Equals(code, entity.Barcode, StringComparison.OrdinalIgnoreCase))
                {
                    var owner = await PosBarcodeUsage.FindOwnerAsync(dbContext, storeId, code, entity.Id);
                    if (owner != null)
                    {
                        errors.Add($"{where} «{row.UnitName}»: mã vạch {code} đã dùng cho {owner}");
                        code = entity.Barcode;
                    }
                }
                entity.Barcode = code;
            }
            if (entity.IsBaseUnit)
            {
                // Giá / tên đơn vị cơ bản phải khớp bản ghi hàng hóa.
                product.BaseUnitName = entity.UnitName;
                if (row.Has(PosImportCols.Price)) product.BasePrice = entity.BasePrice;
                product.UpdatedAt = now;
                product.UpdatedBy = CurrentUserEmail;
            }
            entity.UpdatedAt = now;
            entity.UpdatedBy = CurrentUserEmail;
            applied++;
        }

        if (applied > 0) await dbContext.SaveChangesAsync();
        return (applied, errors);
    }

    private async Task<(int Applied, List<string> Errors)> ApplyImportedComboLinesAsync(
        Guid storeId,
        List<PosProductExcelImportParser.ComboLineImportRow> comboImportRows)
    {
        var errors = new List<string>();
        var applied = 0;

        var productsList = await dbContext.PosProducts
            .AsTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null)
            .ToListAsync();
        var productsByCode = productsList
            .Where(p => !string.IsNullOrWhiteSpace(p.ProductCode))
            .GroupBy(p => p.ProductCode.ToLowerInvariant())
            .ToDictionary(g => g.Key, g => g.OrderBy(x => x.CreatedAt).First());

        var grouped = comboImportRows
            .GroupBy(r => r.ComboProductCode.Trim().ToLower())
            .ToList();

        foreach (var group in grouped)
        {
            if (!productsByCode.TryGetValue(group.Key, out var comboProduct))
            {
                errors.Add($"Combo «{group.First().ComboProductCode}»: không tìm thấy mã combo");
                continue;
            }
            // Không tự đổi hàng thường thành combo (trước đây gán thẳng loại Combo: tồn nằm chết, không ghi thẻ kho).
            if (comboProduct.ProductType != PosProductType.Combo)
            {
                errors.Add($"Combo «{comboProduct.ProductCode}»: hàng này đang là "
                           + $"{PosProductTypeRules.DisplayName(comboProduct.ProductType).ToLowerInvariant()}, không phải combo — "
                           + "đổi «Loại hàng» thành Combo ở sheet hàng rồi nhập lại.");
                continue;
            }

            var lineInputs = new List<(Guid ComponentId, decimal Qty, bool TrackStock)>();
            foreach (var row in group)
            {
                var compKey = row.ComponentProductCode.Trim().ToLower();
                if (!productsByCode.TryGetValue(compKey, out var component))
                {
                    errors.Add(
                        $"Combo «{comboProduct.ProductCode}»: không tìm thấy thành phần «{row.ComponentProductCode}»");
                    continue;
                }
                if (component.Id == comboProduct.Id)
                {
                    errors.Add($"Combo «{comboProduct.ProductCode}»: không thể chứa chính nó");
                    continue;
                }
                if (component.ProductType == PosProductType.Combo)
                {
                    errors.Add(
                        $"Combo «{comboProduct.ProductCode}»: «{component.ProductCode}» là combo — không hợp lệ");
                    continue;
                }
                if (row.Qty <= 0)
                {
                    errors.Add(
                        $"Combo «{comboProduct.ProductCode}» / «{component.ProductCode}»: số lượng phải > 0");
                    continue;
                }
                lineInputs.Add((
                    component.Id,
                    row.Qty,
                    component.TracksOwnStock()));
            }

            if (lineInputs.Count == 0)
            {
                errors.Add($"Combo «{comboProduct.ProductCode}»: không có thành phần hợp lệ");
                continue;
            }

            await PosProductComboLinePersistHelper.ReplaceLinesAsync(
                dbContext, storeId, comboProduct.Id, lineInputs, CurrentUserEmail);

            comboProduct.UpdatedAt = DateTime.UtcNow;
            comboProduct.UpdatedBy = CurrentUserEmail;
            applied++;
        }

        if (applied > 0)
            await dbContext.SaveChangesAsync();

        return (applied, errors);
    }

    static int NextCodeNumber(List<PosProduct> products, string prefix)
    {
        var next = 1;
        foreach (var code in products.Select(p => p.ProductCode))
        {
            if (code.Length <= prefix.Length ||
                !code.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                continue;
            var tail = code[prefix.Length..];
            if (tail.Length == 0 || !tail.All(char.IsDigit)) continue;
            if (int.TryParse(tail, out var n) && n >= next)
                next = n + 1;
        }
        return next;
    }

    private static async Task<Guid?> EnsureMasterAsync(
        string? name,
        Dictionary<string, Guid> cache,
        Func<string, Guid> create)
    {
        if (string.IsNullOrWhiteSpace(name)) return null;
        var key = name.Trim().ToLower();
        if (cache.TryGetValue(key, out var id)) return id;
        id = create(name.Trim());
        cache[key] = id;
        await Task.CompletedTask;
        return id;
    }

    private async Task<Dictionary<Guid, (decimal AvgDaily, DateTime? Stockout)>> GetStockoutMetricsBatchAsync(
        Guid storeId, IEnumerable<Guid> productIds)
    {
        var ids = productIds.ToList();
        if (ids.Count == 0) return [];

        var from = DateTime.UtcNow.Date.AddDays(-30);
        var sales = await dbContext.PosSaleOrderLines
            .AsNoTracking()
            .Where(l => l.StoreId == storeId && ids.Contains(l.ProductId) &&
                        l.CreatedAt >= from && l.Deleted == null)
            .GroupBy(l => l.ProductId)
            .Select(g => new { ProductId = g.Key, Qty = g.Sum(x => x.Qty) })
            .ToDictionaryAsync(x => x.ProductId, x => x.Qty / 30m);

        var result = new Dictionary<Guid, (decimal, DateTime?)>();
        foreach (var id in ids)
        {
            sales.TryGetValue(id, out var avg);
            result[id] = (avg, null);
        }
        return result;
    }

    private static DateTime? ComputeStockoutDate(decimal onHand, decimal avgDaily) =>
        avgDaily > 0 && onHand > 0 ? DateTime.UtcNow.AddDays((double)(onHand / avgDaily)) : null;

    private async Task SyncAttributesAsync(Guid storeId, Guid productId, List<PosProductAttributeInput>? inputs)
    {
        if (inputs == null) return;

        // Gồm cả giá trị đã bỏ: khóa duy nhất (ProductId, AttributeId) tính cả dòng xóa mềm → gắn lại thuộc tính đã
        // bỏ phải dựng lại dòng cũ (thêm dòng mới → lỗi 500).
        var all = await dbContext.PosProductAttributeValues
            .AsTracking()
            .IgnoreQueryFilters()
            .Where(v => v.ProductId == productId && v.StoreId == storeId)
            .ToListAsync();
        var existing = all.Where(v => v.Deleted == null).ToList();

        var keepAttrIds = new HashSet<Guid>();
        var now = DateTime.UtcNow;

        foreach (var input in inputs)
        {
            if (string.IsNullOrWhiteSpace(input.Value)) continue;

            Guid attrId;
            if (input.AttributeId.HasValue)
            {
                attrId = input.AttributeId.Value;
            }
            else if (!string.IsNullOrWhiteSpace(input.AttributeName))
            {
                var name = input.AttributeName.Trim();
                var attr = await dbContext.PosProductAttributes
                    .FirstOrDefaultAsync(a => a.StoreId == storeId && a.Name == name && a.Deleted == null);
                if (attr == null)
                {
                    attr = new PosProductAttribute
                    {
                        Id = Guid.NewGuid(), StoreId = storeId, Name = name,
                        IsActive = true, CreatedBy = CurrentUserEmail,
                    };
                    dbContext.PosProductAttributes.Add(attr);
                    await dbContext.SaveChangesAsync();
                }
                attrId = attr.Id;
            }
            else continue;

            keepAttrIds.Add(attrId);

            var val = existing.FirstOrDefault(v => v.AttributeId == attrId)
                      ?? all.FirstOrDefault(v => v.AttributeId == attrId);
            if (val != null && val.Deleted != null)
            {
                val.Deleted = null;
                val.DeletedBy = null;
                val.IsActive = true;
                existing.Add(val);
            }
            if (val == null)
            {
                val = new PosProductAttributeValue
                {
                    Id = Guid.NewGuid(), StoreId = storeId, ProductId = productId,
                    AttributeId = attrId, Value = input.Value.Trim(),
                    IsActive = true, CreatedBy = CurrentUserEmail,
                };
                dbContext.PosProductAttributeValues.Add(val);
                existing.Add(val);
            }
            else
            {
                val.Value = input.Value.Trim();
                val.UpdatedAt = now;
                val.UpdatedBy = CurrentUserEmail;
            }
        }

        foreach (var val in existing.Where(v => !keepAttrIds.Contains(v.AttributeId)))
        {
            val.Deleted = now;
            val.DeletedBy = CurrentUserEmail;
            val.UpdatedAt = now;
        }

        await dbContext.SaveChangesAsync();
    }
}
