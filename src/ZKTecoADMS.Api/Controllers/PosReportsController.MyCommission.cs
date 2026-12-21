using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// App SBOX Nhân Viên — «Doanh số & hoa hồng của tôi»: doanh số bán (đơn có người bán = hồ sơ nhân viên của người gọi),
/// số đơn và hoa hồng trong kỳ. CHỈ dữ liệu của chính người gọi, không nhận tham số nhân viên — nên không đòi quyền báo
/// cáo hoa hồng (nhân viên bán không có quyền đó vẫn xem được của mình). Không lọc chi nhánh: là doanh số cá nhân ở mọi
/// chi nhánh. Hoa hồng tính đúng như báo cáo hoa hồng (<see cref="LoadStaffCommissionRowsAsync"/>: trừ phần khách trả).
/// </summary>
public partial class PosReportsController
{
    public const string MyCommissionNotLinkedMessage = "Tài khoản chưa gắn hồ sơ nhân viên";

    [HttpGet("staff-commission/me")]
    public async Task<ActionResult<AppResponse<object>>> GetMyStaffCommission(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        CancellationToken ct = default)
    {
        var storeId = RequiredStoreId;
        var uid = CurrentUserId;
        // Theo hồ sơ đang gắn với tài khoản (không tin mã nhân viên trong token: hồ sơ có thể đã gắn / bỏ gắn sau khi đăng nhập).
        var me = await dbContext.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null && e.ApplicationUserId == uid)
            .OrderByDescending(e => e.IsActive)
            .Select(e => new { e.Id, e.LastName, e.FirstName })
            .FirstOrDefaultAsync(ct);
        if (me == null)
            return Ok(AppResponse<object>.Success(new { linked = false, message = MyCommissionNotLinkedMessage }));

        var hour = await ResolveReportDayStartHourAsync(storeId, null);
        var (fromUtc, toUtc, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        // Doanh số: đơn đã chốt do mình bán (ngày bán trong kỳ), trừ tiền khách trả hàng của các đơn đó.
        var orders = await dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive
                        && o.Status == PosSaleOrderStatus.Completed
                        && o.SoldByEmployeeId == me.Id
                        && (o.SaleDate ?? o.CreatedAt) >= fromUtc && (o.SaleDate ?? o.CreatedAt) < toUtc)
            .Select(o => new { o.Id, At = o.SaleDate ?? o.CreatedAt, o.Total })
            .ToListAsync(ct);
        var returned = orders.Count == 0
            ? new Dictionary<Guid, (decimal Refund, decimal Cost)>()
            : await PosSaleReturnLedger.ReturnedByOrderAsync(dbContext, storeId, orders.Select(o => o.Id).ToList());

        // Dữ liệu cá nhân: mọi chi nhánh, như doanh số phía trên — trước đây app gửi X-Branch-Id nên hoa hồng chỉ còn
        // chi nhánh đang chọn trong khi doanh số tính mọi chi nhánh.
        var lines = await LoadStaffCommissionRowsAsync(storeId, fromUtc, toUtc, me.Id, null, ct, allBranches: true);

        DateTime BizDay(DateTime utc) => VnTimeHelper.ResolveBusinessDate(VnTimeHelper.UtcToVn(utc), hour).Date;
        var days = orders.Select(o => BizDay(o.At))
            .Concat(lines.Select(l => BizDay(l.SaleAt)))
            .Distinct()
            .OrderByDescending(d => d)
            .Select(d => new
            {
                date = d.ToString("yyyy-MM-dd"),
                // Total đã giảm theo trả hàng (ReturnSaleCoreAsync) — trước đây trừ thêm tiền trả lần nữa:
                // đơn 100.000 trả 40.000 hiện doanh số 20.000.
                revenue = orders.Where(o => BizDay(o.At) == d).Sum(o => o.Total),
                orderCount = orders.Count(o => BizDay(o.At) == d),
                commission = lines.Where(l => BizDay(l.SaleAt) == d).Sum(l => l.CommissionAmount),
            })
            .ToList();

        var refund = orders.Sum(o => returned.GetValueOrDefault(o.Id).Refund);
        var netRevenue = orders.Sum(o => o.Total);
        var grossRevenue = netRevenue + refund;
        return Ok(AppResponse<object>.Success(new
        {
            linked = true,
            employeeId = me.Id,
            employeeName = $"{me.LastName} {me.FirstName}".Trim(),
            from = fromVn.ToString("yyyy-MM-dd"),
            to = toVnEx.AddDays(-1).ToString("yyyy-MM-dd"),
            orderCount = orders.Count,
            grossRevenue,
            refund,
            revenue = netRevenue,
            commissionRevenue = lines.Sum(l => l.RevenueAmount),
            commission = lines.Sum(l => l.CommissionAmount),
            byDay = days,
            byProduct = lines
                .GroupBy(l => l.ProductId)
                .Select(g => new
                {
                    productId = g.Key,
                    productName = g.OrderByDescending(x => x.SaleAt).First().ProductName,
                    qty = g.Sum(x => x.Qty),
                    revenue = g.Sum(x => x.RevenueAmount),
                    commission = g.Sum(x => x.CommissionAmount),
                })
                .OrderByDescending(x => x.commission)
                .Take(30)
                .ToList(),
        }));
    }
}
