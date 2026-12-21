using ClosedXML.Excel;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosReportsController
{
    public sealed record StaffCommissionRow(
        Guid Id, Guid SaleOrderId, string OrderNo, DateTime SaleAt,
        Guid EmployeeId, string EmployeeName, Guid ProductId, string ProductName,
        Guid? ParentComboProductId, string? ComboName,
        decimal Qty, decimal RevenueAmount, string CommissionMode,
        decimal CommissionPercent, decimal CommissionFixed, decimal CommissionAmount,
        decimal ReturnedQty);

    /// <summary>
    /// Dòng hoa hồng trong kỳ. Hàng khách đã trả lại → hoa hồng / doanh thu / SL giảm theo tỷ lệ SL trả của dòng bán
    /// (hủy phiếu trả thì tự hồi lại vì tính từ sổ trả hàng). Hoa hồng «mỗi buổi» của liệu trình giữ nguyên — buổi đã làm.
    /// </summary>
    async Task<List<StaffCommissionRow>> LoadStaffCommissionRowsAsync(
        Guid storeId, DateTime fromUtc, DateTime toUtc, Guid? employeeId, Guid? productId, CancellationToken ct,
        bool allBranches = false)
    {
        var q = dbContext.PosSaleCommissionLines.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null
                        && x.SaleOrder != null
                        && x.SaleOrder.Deleted == null && x.SaleOrder.IsActive
                        && x.SaleOrder.Status == PosSaleOrderStatus.Completed
                        && (x.PerformedAt ?? x.SaleOrder.SaleDate ?? x.SaleOrder.CreatedAt) >= fromUtc
                        && (x.PerformedAt ?? x.SaleOrder.SaleDate ?? x.SaleOrder.CreatedAt) < toUtc);
        if (employeeId.HasValue) q = q.Where(x => x.EmployeeId == employeeId);
        if (productId.HasValue) q = q.Where(x => x.ProductId == productId);
        // Theo chi nhánh của đơn bán: trước đây quản lý chi nhánh A (hoặc chọn lọc chi nhánh A) thấy cả hoa hồng
        // nhân viên bán ở chi nhánh B.
        if (!allBranches && BranchRefundOrderIds(storeId) is { } branchOrderIds)
            q = q.Where(x => branchOrderIds.Contains(x.SaleOrderId));

        var raw = await q
            .Select(x => new
            {
                x.Id,
                x.SaleOrderId,
                OrderNo = x.SaleOrder != null ? x.SaleOrder.OrderNo : "",
                // Cùng mốc với điều kiện lọc kỳ: ngày bán (SaleDate) — không phải lúc tạo phiếu nháp.
                SaleAt = x.PerformedAt ?? (x.SaleOrder != null ? x.SaleOrder.SaleDate ?? x.SaleOrder.CreatedAt : x.CreatedAt),
                x.EmployeeId,
                x.EmployeeName,
                x.ProductId,
                x.ProductName,
                x.ParentComboProductId,
                ComboName = x.ParentComboProductId != null && x.SaleOrderLine != null
                    ? x.SaleOrderLine.ProductName
                    : (string?)null,
                x.Qty,
                x.RevenueAmount,
                x.CommissionMode,
                x.CommissionPercent,
                x.CommissionFixed,
                x.CommissionAmount,
                x.SaleOrderLineId,
                LineQty = x.SaleOrderLine != null ? x.SaleOrderLine.Qty : 0m,
                x.SessionTransactionId,
            })
            .OrderBy(x => x.EmployeeName)
            .ThenBy(x => x.SaleAt)
            .ToListAsync(ct);

        var orderIds = raw.Where(x => x.SessionTransactionId == null).Select(x => x.SaleOrderId).Distinct().ToList();
        var returned = orderIds.Count == 0
            ? new Dictionary<Guid, decimal>()
            : await PosSaleReturnLedger.ReturnedQtyByLineAsync(dbContext, storeId, orderIds);

        return raw.Select(x =>
        {
            decimal ret = 0, keep = 1;
            if (x.SessionTransactionId == null && x.SaleOrderLineId is Guid lid
                && x.LineQty > 0 && returned.TryGetValue(lid, out var r) && r > 0)
            {
                ret = Math.Min(r, x.LineQty);
                keep = Math.Max(0, (x.LineQty - ret) / x.LineQty);
            }
            return new StaffCommissionRow(
                x.Id, x.SaleOrderId, x.OrderNo, x.SaleAt, x.EmployeeId, x.EmployeeName,
                x.ProductId, x.ProductName, x.ParentComboProductId, x.ComboName,
                Math.Round(x.Qty * keep, 4), Math.Round(x.RevenueAmount * keep, 0),
                x.CommissionMode.ToString(), x.CommissionPercent, x.CommissionFixed,
                Math.Round(x.CommissionAmount * keep, 0), Math.Round(x.Qty * (1 - keep), 4));
        }).ToList();
    }

    /// <summary>
    /// Chủ / quản lý (hoặc người được quyền Sửa / Duyệt báo cáo hoa hồng) xem hoa hồng mọi người; nhân viên chỉ xem của
    /// chính mình — trước đây ai được mở báo cáo cũng thấy hoa hồng của cả cửa hàng.
    /// </summary>
    async Task<bool> CanViewAllCommissionAsync(CancellationToken ct)
    {
        if (IsAdmin || IsManager) return true;
        foreach (var action in new[] { ModulePermissionAction.Edit, ModulePermissionAction.Approve })
            if (await modulePermissionService.HasPermissionAsync(
                    CurrentUserId, CurrentUserRole, CurrentStoreId, "PosReportStaffCommission", action, ct))
                return true;
        return false;
    }

    static string CommissionModeVi(string mode) => mode switch
    {
        nameof(PosCommissionMode.PercentOfLine) => "% doanh thu",
        nameof(PosCommissionMode.FixedPerUnit) => "Cố định / đơn vị",
        nameof(PosCommissionMode.PercentOfCatalog) => "% giá niêm yết",
        _ => "Không",
    };

    [HttpGet("staff-commission")]
    [RequireModulePermission("PosReportStaffCommission", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetStaffCommission(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] Guid? employeeId,
        [FromQuery] Guid? productId,
        CancellationToken ct = default)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, null);
        var (fromUtc, toUtc, _, _) = ResolvePosRange(from, to, hour, defaultLookbackDays: 7);
        var canAll = await CanViewAllCommissionAsync(ct);
        var rows = canAll
            ? await LoadStaffCommissionRowsAsync(storeId, fromUtc, toUtc, employeeId, productId, ct)
            : EmployeeId is Guid self
                ? await LoadStaffCommissionRowsAsync(storeId, fromUtc, toUtc, self, productId, ct)
                : [];

        // Nhóm theo MÃ nhân viên / mã hàng (tên lưu kèm từng dòng là bản chụp lúc bán): đổi tên nhân viên / hàng giữa kỳ
        // trước đây tách một người thành 2 dòng, chọn một dòng chỉ ra một phần chi tiết.
        var byStaff = rows
            .GroupBy(x => x.EmployeeId)
            .Select(g => new
            {
                employeeId = g.Key,
                employeeName = g.OrderByDescending(x => x.SaleAt).First().EmployeeName,
                orderCount = g.Select(x => x.SaleOrderId).Distinct().Count(),
                qty = g.Sum(x => x.Qty),
                revenue = g.Sum(x => x.RevenueAmount),
                commission = g.Sum(x => x.CommissionAmount),
            })
            .OrderByDescending(x => x.commission)
            .ToList();

        var byProduct = rows
            .GroupBy(x => x.ProductId)
            .Select(g => new
            {
                productId = g.Key,
                productName = g.OrderByDescending(x => x.SaleAt).First().ProductName,
                qty = g.Sum(x => x.Qty),
                revenue = g.Sum(x => x.RevenueAmount),
                commission = g.Sum(x => x.CommissionAmount),
            })
            .OrderByDescending(x => x.commission)
            .ToList();

        return Ok(AppResponse<object>.Success(new
        {
            from = fromUtc,
            to = toUtc,
            onlySelf = !canAll,
            totalRevenue = rows.Sum(x => x.RevenueAmount),
            totalCommission = rows.Sum(x => x.CommissionAmount),
            staffCount = byStaff.Count,
            lineCount = rows.Count,
            byStaff,
            byProduct,
            lines = rows,
        }));
    }

    [HttpGet("staff-commission/excel")]
    [RequireModulePermission("PosReportStaffCommission", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportStaffCommissionExcel(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] Guid? employeeId,
        [FromQuery] Guid? productId,
        CancellationToken ct = default)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, null);
        var (fromUtc, toUtc, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 7);
        var canAll = await CanViewAllCommissionAsync(ct);
        var rows = canAll
            ? await LoadStaffCommissionRowsAsync(storeId, fromUtc, toUtc, employeeId, productId, ct)
            : EmployeeId is Guid self
                ? await LoadStaffCommissionRowsAsync(storeId, fromUtc, toUtc, self, productId, ct)
                : [];

        using var wb = new XLWorkbook();
        var ws = wb.AddWorksheet("Hoa hong NV");
        var headers = new[]
        {
            "Số HĐ", "Thời gian", "Nhân viên", "Hàng / DV", "Trong combo",
            "SL", "Doanh thu phân bổ", "Cách tính", "%", "Cố định", "Hoa hồng", "SL khách trả"
        };
        // Tiêu đề, kỳ, bộ lọc + dòng tổng như các file báo cáo khác (trước đây chỉ có bảng trần, không biết kỳ nào).
        var filters = new List<string>();
        if (!canAll) filters.Add("Chỉ hoa hồng của bạn");
        else if (employeeId.HasValue)
            filters.Add("Nhân viên: " + (rows.FirstOrDefault()?.EmployeeName ?? employeeId.ToString()));
        if (productId.HasValue)
            filters.Add("Hàng / DV: " + (rows.FirstOrDefault()?.ProductName ?? productId.ToString()));
        var meta = ReportExcelMeta.FromUser(
            User, "HOA HỒNG NHÂN VIÊN",
            $"{fromVn:dd/MM/yyyy} - {toVnEx.AddDays(-1):dd/MM/yyyy}" + (hour > 0 ? $" (qua đêm từ {hour:00}:00)" : ""),
            filters.Count == 0 ? null : string.Join(" · ", filters),
            new[]
            {
                $"Tổng hoa hồng: {rows.Sum(x => x.CommissionAmount):#,##0}",
                $"Doanh thu tính HH: {rows.Sum(x => x.RevenueAmount):#,##0}",
                $"Số nhân viên: {rows.Select(x => x.EmployeeId).Distinct().Count()}",
            },
            rows.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);
        var r = dataStartRow;
        foreach (var x in rows)
        {
            ws.Cell(r, 1).Value = x.OrderNo;
            ws.Cell(r, 2).Value = VnTimeHelper.UtcToVn(x.SaleAt); // trước đây ghi giờ UTC (lệch 7 tiếng)
            ws.Cell(r, 2).Style.DateFormat.Format = "dd/MM/yyyy HH:mm";
            ws.Cell(r, 3).Value = x.EmployeeName;
            ws.Cell(r, 4).Value = x.ProductName;
            ws.Cell(r, 5).Value = x.ComboName ?? "";
            ws.Cell(r, 6).Value = x.Qty;
            ws.Cell(r, 7).Value = x.RevenueAmount;
            ws.Cell(r, 8).Value = CommissionModeVi(x.CommissionMode);
            ws.Cell(r, 9).Value = x.CommissionPercent;
            ws.Cell(r, 10).Value = x.CommissionFixed;
            ws.Cell(r, 11).Value = x.CommissionAmount;
            ws.Cell(r, 12).Value = x.ReturnedQty;
            r++;
        }
        if (rows.Count > 0)
        {
            ws.Cell(r, 1).Value = "TỔNG CỘNG";
            ws.Cell(r, 6).Value = rows.Sum(x => x.Qty);
            ws.Cell(r, 7).Value = rows.Sum(x => x.RevenueAmount);
            ws.Cell(r, 11).Value = rows.Sum(x => x.CommissionAmount);
            ws.Cell(r, 12).Value = rows.Sum(x => x.ReturnedQty);
            ws.Range(r, 1, r, headers.Length).Style.Font.Bold = true;
        }
        ReportExcelLayout.FinishSheet(ws, headerRow);
        using var stream = new MemoryStream();
        wb.SaveAs(stream);
        return File(
            stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            $"POS_HoaHongNV_{DateTime.Now:yyyyMMdd}.xlsx");
    }
}
