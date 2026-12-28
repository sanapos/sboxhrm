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
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Hôm nay mà chưa tới giờ vào ca thì chưa phải «vắng» — cùng mốc với Tổng quan cho mọi báo cáo công. Trước đây các báo cáo
/// tính cả hôm nay từ 0 giờ: sáng sớm mở ra thấy cả cửa hàng «Vắng không phép».
/// </summary>
public class HrmNotYetDueReportsTests
{
    readonly Guid _store = Guid.NewGuid();
    readonly ServiceProvider _sp;
    readonly ZKTecoDbContext _db;

    public HrmNotYetDueReportsTests()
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

    Employee Emp(string code, DateTime? join = null)
    {
        var e = new Employee
        {
            Id = Guid.NewGuid(), StoreId = _store, EmployeeCode = code, FirstName = code, LastName = "NV",
            ApplicationUserId = Guid.NewGuid(), WorkStatus = EmployeeWorkStatus.Active, JoinDate = join, Department = "Bếp",
        };
        _db.Employees.Add(e);
        return e;
    }

    void Schedule(Employee e, DateTime day, TimeSpan? start, bool off = false) => _db.WorkSchedules.Add(new WorkSchedule
    {
        Id = Guid.NewGuid(), StoreId = _store, EmployeeUserId = e.Id, Date = day, IsDayOff = off, StartTime = start,
        EndTime = start.HasValue ? new TimeSpan(23, 59, 59) : null,
    });

    [Fact]
    public async Task Bao_cao_hom_nay_chi_goi_la_vang_khi_da_qua_gio_vao_ca()
    {
        var today = VnTimeHelper.NowVn().Date;
        // Vào làm đúng hôm nay để cả tháng chỉ còn một ngày phải xét. Ca 23:59:59 = chưa tới giờ, ca 00:00 = đã qua giờ.
        var chua = Emp("CHUA", today); Schedule(chua, today, new TimeSpan(23, 59, 59));
        var vang = Emp("VANG", today); Schedule(vang, today, TimeSpan.Zero);
        // Ca chưa tới nhưng đã tới sớm và chấm công: có mặt, không bị trừ tỷ lệ.
        var som = Emp("SOM", today); Schedule(som, today, new TimeSpan(23, 59, 59));
        var may = new Device { Id = Guid.NewGuid(), StoreId = _store, SerialNumber = "SN-N", DeviceName = "Máy" };
        _db.Devices.Add(may);
        _db.AttendanceLogs.Add(new Attendance
        {
            Id = Guid.NewGuid(), DeviceId = may.Id, PIN = "SOM", AttendanceTime = today.AddSeconds(1),
            AttendanceState = AttendanceStates.CheckIn,
        });
        await _db.SaveChangesAsync();
        if (VnTimeHelper.NowVn().Date != today) return; // vừa sang ngày mới lúc đang chạy

        var ngay = Data(await Ctl().GetDailyAttendanceReport(today));
        Assert.Equal((1, 1), (ngay.Absent, ngay.NotYetDue));
        Assert.Equal("Vắng không phép", ngay.Items.Single(i => i.EmployeeCode == "VANG").Status);
        Assert.Equal("Chưa tới giờ", ngay.Items.Single(i => i.EmployeeCode == "CHUA").Status);

        var mai = Data(await Ctl().GetDailyAttendanceReport(today.AddDays(1)));
        Assert.Equal(0, mai.Absent);

        var thang = Data(await Ctl().GetMonthlyAttendanceReport(today.Year, today.Month)).Items.ToDictionary(i => i.EmployeeCode);
        Assert.Equal((0, 1, 0), (thang["CHUA"].TotalAbsentDays, thang["VANG"].TotalAbsentDays, thang["SOM"].TotalAbsentDays));
        Assert.Equal(100, thang["SOM"].AttendanceRate);

        var phong = Data(await Ctl().GetDepartmentSummaryReport(today.Year, today.Month)).Items.Single();
        Assert.Equal(50, phong.AttendanceRate); // SOM có mặt, VANG vắng, CHUA chưa tính

        var chuyenCan = Data<ComplianceReportDto>(await Analytics().GetCompliance(today.Year, today.Month)).Items.ToDictionary(i => i.EmployeeCode);
        Assert.Equal((0, 1, 0), (chuyenCan["CHUA"].AbsentDays, chuyenCan["VANG"].AbsentDays, chuyenCan["SOM"].AbsentDays));
        Assert.Equal(100, chuyenCan["SOM"].ComplianceRate);

        var dsVang = Data<AbsenceReportDto>(await Analytics().GetAbsence(today, today)).Items;
        Assert.Equal(["VANG"], dsVang.Select(i => i.EmployeeCode));

        var caNhan = Data(await Ctl().GetEmployeeAttendanceReport(chua.Id, today, today));
        Assert.Equal((0, 0), (caNhan.TotalAbsentDays, caNhan.DailyRecords.Count));
        Assert.Equal(1, Data(await Ctl().GetEmployeeAttendanceReport(vang.Id, today, today)).TotalAbsentDays);
    }

    [Fact]
    public async Task Moc_chua_toi_gio_theo_lich_xep_ca_roi_ca_trong_thiet_lap_luong()
    {
        var day = new DateTime(2026, 3, 4); // thứ 4
        var lich = Emp("LICH"); Schedule(lich, day, new TimeSpan(14, 0, 0)); Schedule(lich, day, new TimeSpan(18, 0, 0));
        var caLuong = Emp("CALUONG");
        var khongCa = Emp("KHONGCA");
        await _db.SaveChangesAsync();
        ShiftMatchHelper.Candidate Ca(int gio) => new(Guid.NewGuid(), new TimeSpan(gio, 0, 0), new TimeSpan(gio + 8, 0, 0), Name: $"Ca {gio}h");
        var shifts = ShiftAssignmentResolver.Create(new() { [caLuong.Id] = [Ca(6), Ca(13)] });
        async Task<string> Luc(int gio, int phut)
        {
            var cal = await WorkDayCalendar.LoadAsync(_db, _store,
                new[] { lich, caLuong, khongCa }.Select(e => new WorkDayCalendar.Person(e.Id, e.EmployeeCode, e.ApplicationUserId)),
                day.AddDays(-1), day.AddDays(1), default, shifts, day.AddHours(gio).AddMinutes(phut));
            Assert.All(new[] { lich, caLuong, khongCa }, e =>
            {
                Assert.True(cal.IsDue(e.Id, day.AddDays(-1)));  // hôm qua: đã tới giờ
                Assert.False(cal.IsDue(e.Id, day.AddDays(1)));  // ngày mai: chưa
                Assert.True(cal.CountsSoFar(e.Id, day, hasPunch: true));
                Assert.False(cal.CountsSoFar(e.Id, day.AddDays(1), hasPunch: false));
            });
            return string.Join(' ', new[] { lich, caLuong, khongCa }.Where(e => cal.IsDue(e.Id, day)).Select(e => e.EmployeeCode));
        }

        Assert.Equal("", await Luc(8, 30));
        Assert.Equal("KHONGCA", await Luc(8, 31));                 // không biết ca nào → 08:30
        Assert.Equal("KHONGCA", await Luc(13, 0));                 // gán hai ca: chờ tới ca muộn nhất
        Assert.Equal("CALUONG KHONGCA", await Luc(13, 1));
        Assert.Equal("LICH CALUONG KHONGCA", await Luc(14, 1));    // xếp hai ca trong ngày: ca sớm nhất
    }
}
