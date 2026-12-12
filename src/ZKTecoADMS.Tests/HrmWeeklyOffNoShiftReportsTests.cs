using System.Security.Claims;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Báo cáo công máy chủ: (1) ngày nghỉ tuần theo thiết lập lương của TỪNG NV (không cố định thứ 7 + CN), báo cáo
/// tháng / phòng ban / chuyên cần / vắng ra cùng số ngày công; (2) NV chưa gán ca không tính trễ / sớm và được liệt kê
/// (noShiftEmployeeCount / noShiftEmployees / storeHasShifts) để báo cho khách biết vì sao.
/// </summary>
public class HrmWeeklyOffNoShiftReportsTests
{
    readonly Guid _store = Guid.NewGuid();
    readonly ServiceProvider _sp;
    readonly ZKTecoDbContext _db;

    public HrmWeeklyOffNoShiftReportsTests()
    {
        var services = new ServiceCollection();
        services.AddDbContext<ZKTecoDbContext>(o => o.UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
        _sp = services.BuildServiceProvider();
        _db = _sp.CreateScope().ServiceProvider.GetRequiredService<ZKTecoDbContext>();
    }

    ControllerContext Context() => new()
    {
        HttpContext = new DefaultHttpContext
        {
            RequestServices = _sp,
            User = new ClaimsPrincipal(new ClaimsIdentity([
                new Claim("id", Guid.NewGuid().ToString()),
                new Claim(ClaimTypes.Role, "Admin"),
                new Claim(ClaimTypeNames.StoreId, _store.ToString()),
            ], "test")),
        },
    };

    ReportsController Ctl() => new(_db, NullLogger<ReportsController>.Instance, null!) { ControllerContext = Context() };

    AttendanceAnalyticsController Analytics() =>
        new(_db, NullLogger<AttendanceAnalyticsController>.Instance) { ControllerContext = Context() };

    static T Data<T>(ActionResult<AppResponse<T>> r) =>
        Assert.IsType<AppResponse<T>>(Assert.IsType<OkObjectResult>(r.Result).Value).Data!;

    static T Data<T>(IActionResult r) =>
        Assert.IsType<AppResponse<T>>(Assert.IsType<OkObjectResult>(r).Value).Data!;

    // Tháng 3/2026: 31 ngày, 5 Chủ nhật (1, 8, 15, 22, 29), 4 thứ 7 (7, 14, 21, 28), không ngày lễ.
    static readonly DateTime Sat7 = new(2026, 3, 7);
    static readonly DateTime MarFrom = new(2026, 3, 1);
    static readonly DateTime MarTo = new(2026, 3, 31);

    Device _device = null!;

    Employee Emp(string code)
    {
        var e = new Employee
        {
            Id = Guid.NewGuid(), StoreId = _store, EmployeeCode = code, FirstName = code, LastName = "NV",
            ApplicationUserId = Guid.NewGuid(), WorkStatus = EmployeeWorkStatus.Active,
        };
        _db.Employees.Add(e);
        return e;
    }

    void Assign(Employee e, Benefit b) => _db.EmployeeBenefits.Add(new EmployeeBenefit
    {
        Id = Guid.NewGuid(), EmployeeId = e.Id, BenefitId = b.Id, EffectiveDate = new DateTime(2025, 1, 1),
    });

    void Punch(string pin, DateTime at, AttendanceStates st) => _db.AttendanceLogs.Add(new Attendance
    {
        Id = Guid.NewGuid(), DeviceId = _device.Id, PIN = pin, AttendanceTime = at, AttendanceState = st,
    });

    ShiftTemplate AddShift()
    {
        var ca = new ShiftTemplate
        {
            Id = Guid.NewGuid(), StoreId = _store, Name = "Ca HC", StartTime = new TimeSpan(8, 0, 0),
            EndTime = new TimeSpan(17, 0, 0), LateGraceMinutes = 5, EarlyLeaveGraceMinutes = 5,
            MaximumAllowedLateMinutes = 15, IsActive = true,
        };
        _db.ShiftTemplates.Add(ca);
        return ca;
    }

    void AddDevice()
    {
        _device = new Device { Id = Guid.NewGuid(), StoreId = _store, SerialNumber = "SN-W", DeviceName = "Máy" };
        _db.Devices.Add(_device);
    }

    /// <summary>
    /// NVA: nghỉ Chủ nhật (WeeklyOffDays), đi làm thứ 7 ngày 07/03. NVB: nghỉ thứ 7 + CN (kiểu nghỉ «sat-sun»).
    /// NVC: chưa có thiết lập lương → nghỉ Chủ nhật.
    /// </summary>
    (Employee a, Employee b, Employee c) SeedWeeklyOff()
    {
        AddDevice();
        AddShift();
        var nghiCn = new Benefit
        {
            Id = Guid.NewGuid(), StoreId = _store, Name = "Nghỉ CN", Description = "shifts:Ca HC",
            RateType = SalaryRateType.Monthly, WeeklyOffDays = "Sunday",
        };
        var nghiT7Cn = new Benefit
        {
            Id = Guid.NewGuid(), StoreId = _store, Name = "Nghỉ T7 + CN", Description = "shifts:Ca HC",
            RateType = SalaryRateType.Monthly, PaidLeaveType = "sat-sun",
        };
        _db.Benefits.AddRange(nghiCn, nghiT7Cn);
        var a = Emp("NVA");
        var b = Emp("NVB");
        var c = Emp("NVC");
        Assign(a, nghiCn);
        Assign(b, nghiT7Cn);
        Punch("NVA", Sat7.AddHours(8), AttendanceStates.CheckIn);
        Punch("NVA", Sat7.AddHours(17), AttendanceStates.CheckOut);
        _db.SaveChanges();
        return (a, b, c);
    }

    [Fact]
    public async Task Bao_cao_thang_ngay_nghi_tuan_theo_thiet_lap_luong_tung_NV()
    {
        SeedWeeklyOff();
        var m = Data(await Ctl().GetMonthlyAttendanceReport(year: 2026, month: 3));
        var items = m.Items.ToDictionary(i => i.EmployeeCode);

        // NVA nghỉ CN: thứ 7 là ngày làm → đi làm 07/03 có mặt, vắng 26 − 1 = 25 ngày.
        Assert.Equal(1, items["NVA"].TotalDaysWorked);
        Assert.Equal(25, items["NVA"].TotalAbsentDays);
        Assert.Equal(Math.Round(100.0 / 26, 2), items["NVA"].AttendanceRate);
        // NVB nghỉ thứ 7 + CN (kiểu nghỉ có lương): thứ 7 không tính vắng → 22 ngày T2–T6.
        Assert.Equal(22, items["NVB"].TotalAbsentDays);
        // NVC chưa có thiết lập lương: chỉ nghỉ Chủ nhật → 26 ngày.
        Assert.Equal(26, items["NVC"].TotalAbsentDays);
        Assert.False(items["NVC"].HasSalaryProfile);
        // Số ngày làm việc cấp cửa hàng = kiểu nghỉ phổ biến nhất (2/3 NV nghỉ CN).
        Assert.Equal(26, m.WorkingDays);
    }

    [Fact]
    public async Task Bao_cao_thang_phong_ban_chuyen_can_vang_ra_cung_so_ngay_cong()
    {
        SeedWeeklyOff();
        var m = Data(await Ctl().GetMonthlyAttendanceReport(year: 2026, month: 3));
        var dept = Data(await Ctl().GetDepartmentSummaryReport(year: 2026, month: 3));
        var comp = Data<ComplianceReportDto>(await Analytics().GetCompliance(year: 2026, month: 3));
        var abs = Data<AbsenceReportDto>(await Analytics().GetAbsence(MarFrom, MarTo));

        var monthly = m.Items.ToDictionary(i => i.EmployeeCode);
        var compliance = comp.Items.ToDictionary(i => i.EmployeeCode);
        foreach (var code in new[] { "NVA", "NVB", "NVC" })
        {
            Assert.Equal(monthly[code].TotalAbsentDays, compliance[code].AbsentDays);
            Assert.Equal(monthly[code].TotalAbsentDays, abs.Items.Count(i => i.EmployeeCode == code));
        }
        Assert.Equal(26, compliance["NVA"].StandardDays);
        Assert.Equal(22, compliance["NVB"].StandardDays);
        Assert.Equal(26, compliance["NVC"].StandardDays);
        Assert.Equal(m.WorkingDays, comp.StandardDays);
        Assert.Equal(m.WorkingDays, dept.WorkingDays);

        // Danh sách vắng: NVB không vắng thứ 7; NVA vắng thứ 7 14/03 (thứ 7 là ngày làm của NVA), không vắng 07/03.
        Assert.DoesNotContain(abs.Items, i => i.EmployeeCode == "NVB" && i.AbsenceDate.DayOfWeek == DayOfWeek.Saturday);
        Assert.Contains(abs.Items, i => i.EmployeeCode == "NVA" && i.AbsenceDate == new DateTime(2026, 3, 14));
        Assert.DoesNotContain(abs.Items, i => i.EmployeeCode == "NVA" && i.AbsenceDate == Sat7);
        Assert.DoesNotContain(abs.Items, i => i.AbsenceDate.DayOfWeek == DayOfWeek.Sunday);

        // Phòng ban: ngày công chuẩn = tổng ngày làm việc từng NV (26 + 22 + 26), NVA đi làm thứ 7 được tính có mặt.
        var row = Assert.Single(dept.Items);
        Assert.Equal(1, row.TotalAttendance);
        Assert.Equal(Math.Round(100.0 / (26 + 22 + 26), 2), row.AttendanceRate);
    }

    [Fact]
    public async Task Bao_cao_ca_nhan_va_bao_cao_ngay_theo_ngay_nghi_tuan_cua_NV()
    {
        var (a, b, _) = SeedWeeklyOff();
        var ra = Data(await Ctl().GetEmployeeAttendanceReport(a.Id, MarFrom, MarTo));
        Assert.Equal(26, ra.TotalWorkingDays);
        Assert.Equal(25, ra.TotalAbsentDays);
        var sat = Assert.Single(ra.DailyRecords, r => r.Date == Sat7);
        Assert.False(sat.IsWeeklyOff);
        Assert.DoesNotContain(ra.DailyRecords, r => r.Date.DayOfWeek == DayOfWeek.Sunday);

        var rb = Data(await Ctl().GetEmployeeAttendanceReport(b.Id, MarFrom, MarTo));
        Assert.Equal(22, rb.TotalWorkingDays);
        Assert.Equal(22, rb.TotalAbsentDays);
        Assert.DoesNotContain(rb.DailyRecords, r => r.Date.DayOfWeek == DayOfWeek.Saturday);

        // Báo cáo ngày thứ 7: NVB (nghỉ thứ 7 theo kiểu nghỉ «sat-sun») là ngày nghỉ, không vắng; NVA đi làm.
        var daily = Data(await Ctl().GetDailyAttendanceReport(date: Sat7));
        var byCode = daily.Items.ToDictionary(i => i.EmployeeCode);
        Assert.Equal(ReportLabels.DayOff, byCode["NVB"].Status);
        Assert.Equal(ReportLabels.OnTime, byCode["NVA"].Status);
        Assert.Equal(0, daily.Absent);
    }

    [Fact]
    public void Ngay_nghi_tuan_mac_dinh_va_pho_bien_nhat()
    {
        var a = Guid.NewGuid();
        var b = Guid.NewGuid();
        var none = Guid.NewGuid();
        var cal = WeeklyOffCalendar.FromRows([
            (a, new DateTime(2025, 1, 1), "Sunday", null),
            // Bản mới nhất thắng: đổi từ nghỉ CN sang nghỉ thứ 7 + CN.
            (b, new DateTime(2025, 1, 1), "Sunday", null),
            (b, new DateTime(2026, 1, 1), null, "sat-sun"),
        ]);
        Assert.True(cal.IsWeeklyOff(none, new DateTime(2026, 3, 8)));    // chưa có thiết lập lương → nghỉ CN
        Assert.False(cal.IsWeeklyOff(none, Sat7));
        Assert.True(cal.IsWeeklyOff(b, Sat7));
        Assert.False(cal.IsWeeklyOff(a, Sat7));
        Assert.Equal(new HashSet<DayOfWeek> { DayOfWeek.Sunday }, cal.MostCommon([a, none, b]));
        Assert.Equal(new HashSet<DayOfWeek> { DayOfWeek.Saturday, DayOfWeek.Sunday }, cal.MostCommon([b]));
        Assert.Equal(26, ReportHelpers.CountWorkingDays(MarFrom, MarTo, [], cal.For(a)));
        Assert.Equal(22, ReportHelpers.CountWorkingDays(MarFrom, MarTo, [], cal.For(b)));
    }

    // ── Chưa gán ca → không tính trễ / sớm và báo cho khách ──────────────────

    [Fact]
    public async Task NV_chua_gan_ca_duoc_dem_va_liet_ke_o_cac_bao_cao()
    {
        AddDevice();
        AddShift();
        var coCa = new Benefit { Id = Guid.NewGuid(), StoreId = _store, Name = "Có ca", Description = "shifts:Ca HC", RateType = SalaryRateType.Monthly };
        var khongCa = new Benefit { Id = Guid.NewGuid(), StoreId = _store, Name = "Không ca", RateType = SalaryRateType.Monthly };
        var tuDo = new Benefit { Id = Guid.NewGuid(), StoreId = _store, Name = "Tự do", AttendanceMode = "free2", RateType = SalaryRateType.Monthly };
        _db.Benefits.AddRange(coCa, khongCa, tuDo);
        var nv1 = Emp("NV1");   // gán ca
        var nv2 = Emp("NV2");   // mẫu lương không gán ca
        Emp("NV3");             // chưa có thiết lập lương
        var nv4 = Emp("NV4");   // chấm tự do — không tính trễ có chủ đích, không thuộc «chưa gán ca»
        Assign(nv1, coCa);
        Assign(nv2, khongCa);
        Assign(nv4, tuDo);
        var mon = new DateTime(2026, 3, 2);
        // NV2 vào 09:00 — không gán ca nên không tính trễ.
        Punch("NV2", mon.AddHours(9), AttendanceStates.CheckIn);
        Punch("NV2", mon.AddHours(17), AttendanceStates.CheckOut);
        _db.SaveChanges();

        var le = Data(await Ctl().GetLateEarlyReport(MarFrom, MarTo));
        Assert.True(le.StoreHasShifts);
        Assert.Equal(2, le.NoShiftEmployeeCount);
        Assert.Equal(["NV2", "NV3"], le.NoShiftEmployees.Select(e => e.EmployeeCode).ToArray());
        Assert.Equal("NV NV2", le.NoShiftEmployees[0].EmployeeName);
        Assert.Empty(le.Items);

        var daily = Data(await Ctl().GetDailyAttendanceReport(date: mon));
        Assert.Equal(2, daily.NoShiftEmployeeCount);
        Assert.Equal(0, daily.Late);
        var monthly = Data(await Ctl().GetMonthlyAttendanceReport(year: 2026, month: 3));
        Assert.Equal(2, monthly.NoShiftEmployeeCount);
        Assert.True(monthly.StoreHasShifts);

        // Endpoint nhẹ cho màn app tự tính trễ / sớm: cùng kết quả.
        var light = Data(await Ctl().GetNoShiftEmployees(MarFrom, MarTo));
        Assert.True(light.StoreHasShifts);
        Assert.Equal(4, light.TotalEmployees);
        Assert.Equal(["NV2", "NV3"], light.NoShiftEmployees.Select(e => e.EmployeeCode).ToArray());

        var msg = NoShiftNotice.Of(le).Message();
        Assert.Equal("2 nhân viên chưa được gán ca trong Thiết lập lương nên không tính đi trễ / về sớm: NV NV2, NV NV3.", msg);
    }

    [Fact]
    public async Task Cua_hang_chua_tao_ca_storeHasShifts_false()
    {
        AddDevice();
        var luong = new Benefit { Id = Guid.NewGuid(), StoreId = _store, Name = "Lương", RateType = SalaryRateType.Monthly };
        _db.Benefits.Add(luong);
        var nv1 = Emp("NV1");
        Assign(nv1, luong);
        Emp("NV2");
        var mon = new DateTime(2026, 3, 2);
        Punch("NV1", mon.AddHours(10), AttendanceStates.CheckIn);
        Punch("NV1", mon.AddHours(17), AttendanceStates.CheckOut);
        _db.SaveChanges();

        var le = Data(await Ctl().GetLateEarlyReport(MarFrom, MarTo));
        Assert.False(le.StoreHasShifts);
        Assert.Equal(2, le.NoShiftEmployeeCount);
        Assert.Equal(0, le.TotalLateCount);
        Assert.StartsWith("Chưa thiết lập ca làm việc", NoShiftNotice.Of(le).Message());
        Assert.False(Data(await Ctl().GetNoShiftEmployees(MarFrom, MarTo)).StoreHasShifts);

        var daily = Data(await Ctl().GetDailyAttendanceReport(date: mon));
        Assert.False(daily.StoreHasShifts);
        Assert.Equal(0, daily.Late);
    }

    [Fact]
    public void Thong_bao_cat_gon_danh_sach_dai()
    {
        var emps = Enumerable.Range(1, 60).Select(i => (Guid.NewGuid(), $"M{i:D2}", $"Tên {i:D2}")).ToList();
        var n = NoShiftNotice.Build(true, emps);
        Assert.Equal(60, n.Count);
        Assert.Equal(NoShiftNotice.MaxListed, n.Employees.Count);
        Assert.Equal(
            "60 nhân viên chưa được gán ca trong Thiết lập lương nên không tính đi trễ / về sớm: "
            + "Tên 01, Tên 02, Tên 03, Tên 04, Tên 05… và 55 người khác.",
            n.Message());
        Assert.Null(NoShiftNotice.Build(true, []).Message());
    }
}
