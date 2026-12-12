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
/// Báo cáo công máy chủ (/api/Reports/*): trễ / sớm CHỈ theo ca gán trong thiết lập lương và khớp nhau giữa
/// báo cáo ngày / tháng / đi trễ về sớm; NV vào làm / nghỉ việc giữa kỳ; ngày lễ lặp lại hằng năm; chấm trùng.
/// </summary>
public class HrmAttendanceReportsTests
{
    readonly Guid _store = Guid.NewGuid();
    readonly ServiceProvider _sp;
    readonly ZKTecoDbContext _db;

    public HrmAttendanceReportsTests()
    {
        var services = new ServiceCollection();
        services.AddDbContext<ZKTecoDbContext>(o => o.UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
        _sp = services.BuildServiceProvider();
        _db = _sp.CreateScope().ServiceProvider.GetRequiredService<ZKTecoDbContext>();
    }

    ReportsController Ctl() => new(_db, NullLogger<ReportsController>.Instance, null!)
    {
        ControllerContext = new ControllerContext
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
        },
    };

    static T Data<T>(ActionResult<AppResponse<T>> r) =>
        Assert.IsType<AppResponse<T>>(Assert.IsType<OkObjectResult>(r.Result).Value).Data!;

    // Tháng 3/2026: 01/03 là Chủ nhật → 22 ngày T2–T6; 26/03 (thứ 5) là ngày lễ lặp lại tạo từ năm 2025.
    static readonly DateTime Mar2 = new(2026, 3, 2);

    (Employee nv1, Employee nv2, Employee nv3, Employee nv4) Seed()
    {
        var device = new Device { Id = Guid.NewGuid(), StoreId = _store, SerialNumber = "SN-R", DeviceName = "Máy" };
        _db.Devices.Add(device);
        var ca = new ShiftTemplate
        {
            Id = Guid.NewGuid(), StoreId = _store, Name = "Ca hành chính", StartTime = new TimeSpan(8, 0, 0),
            EndTime = new TimeSpan(17, 0, 0), LateGraceMinutes = 5, EarlyLeaveGraceMinutes = 5,
            MaximumAllowedLateMinutes = 15, IsActive = true,
        };
        _db.ShiftTemplates.Add(ca);
        var coCa = new Benefit
        {
            Id = Guid.NewGuid(), StoreId = _store, Name = "Có ca", Description = "shifts:Ca hành chính",
            RateType = SalaryRateType.Monthly, WeeklyOffDays = "Saturday,Sunday",
        };
        var khongCa = new Benefit { Id = Guid.NewGuid(), StoreId = _store, Name = "Không ca", RateType = SalaryRateType.Monthly };
        _db.Benefits.AddRange(coCa, khongCa);
        Employee E(string code, DateTime? join = null, DateTime? resign = null,
            EmployeeWorkStatus st = EmployeeWorkStatus.Active) => new()
        {
            Id = Guid.NewGuid(), StoreId = _store, EmployeeCode = code, FirstName = code, LastName = "NV",
            ApplicationUserId = Guid.NewGuid(), WorkStatus = st, JoinDate = join, ResignationDate = resign,
        };
        var nv1 = E("NV1");                                   // gán ca qua mẫu lương
        var nv2 = E("NV2");                                   // mẫu lương không gán ca, có lịch xếp ca 08:00
        var nv3 = E("NV3", join: new DateTime(2026, 3, 16));   // vào làm giữa tháng
        var nv4 = E("NV4", resign: new DateTime(2026, 2, 28), st: EmployeeWorkStatus.Resigned);
        _db.Employees.AddRange(nv1, nv2, nv3, nv4);
        _db.EmployeeBenefits.AddRange(
            new EmployeeBenefit { Id = Guid.NewGuid(), EmployeeId = nv1.Id, BenefitId = coCa.Id, EffectiveDate = new DateTime(2025, 1, 1) },
            new EmployeeBenefit { Id = Guid.NewGuid(), EmployeeId = nv2.Id, BenefitId = khongCa.Id, EffectiveDate = new DateTime(2025, 1, 1) },
            new EmployeeBenefit { Id = Guid.NewGuid(), EmployeeId = nv3.Id, BenefitId = coCa.Id, EffectiveDate = new DateTime(2025, 1, 1) },
            new EmployeeBenefit { Id = Guid.NewGuid(), EmployeeId = nv4.Id, BenefitId = coCa.Id, EffectiveDate = new DateTime(2025, 1, 1) });
        _db.WorkSchedules.Add(new WorkSchedule
        {
            Id = Guid.NewGuid(), StoreId = _store, EmployeeUserId = nv2.Id, Date = Mar2, ShiftId = ca.Id, IsActive = true,
        });
        _db.Holidays.Add(new Holiday
        {
            Id = Guid.NewGuid(), StoreId = _store, Name = "Lễ lặp lại", Date = new DateTime(2025, 3, 26),
            IsRecurring = true, IsActive = true,
        });
        void P(string pin, DateTime at, AttendanceStates st) => _db.AttendanceLogs.Add(new Attendance
        {
            Id = Guid.NewGuid(), DeviceId = device.Id, PIN = pin, AttendanceTime = at, AttendanceState = st,
        });
        // NV1 02/03: vào 08:20 (trễ 20 phút, quá «giới hạn đi trễ» 15 vẫn tính đủ), quẹt trùng 08:20:30, ra 17:00.
        P("NV1", Mar2.AddHours(8).AddMinutes(20), AttendanceStates.CheckIn);
        P("NV1", Mar2.AddHours(8).AddMinutes(20).AddSeconds(30), AttendanceStates.CheckIn);
        P("NV1", Mar2.AddHours(17), AttendanceStates.CheckOut);
        // NV1 03/03: đúng giờ.
        P("NV1", Mar2.AddDays(1).AddHours(8), AttendanceStates.CheckIn);
        P("NV1", Mar2.AddDays(1).AddHours(17), AttendanceStates.CheckOut);
        // NV2 02/03: vào 08:30 — có lịch 08:00 nhưng mẫu lương không gán ca → không tính trễ.
        P("NV2", Mar2.AddHours(8).AddMinutes(30), AttendanceStates.CheckIn);
        P("NV2", Mar2.AddHours(17), AttendanceStates.CheckOut);
        _db.SaveChanges();
        return (nv1, nv2, nv3, nv4);
    }

    [Fact]
    public async Task Bao_cao_ngay_tre_chi_theo_ca_thiet_lap_luong_va_bo_NV_ngoai_thoi_gian_lam()
    {
        Seed();
        var r = Data(await Ctl().GetDailyAttendanceReport(date: Mar2));
        var byCode = r.Items.ToDictionary(i => i.EmployeeCode);

        Assert.False(byCode.ContainsKey("NV3"));   // chưa vào làm
        Assert.False(byCode.ContainsKey("NV4"));   // đã nghỉ việc
        Assert.Equal(2, r.TotalEmployees);

        Assert.Equal(20, byCode["NV1"].LateMinutes);
        Assert.Equal(ReportLabels.Late, byCode["NV1"].Status);
        Assert.Equal(0, byCode["NV2"].LateMinutes);
        Assert.Equal(ReportLabels.OnTime, byCode["NV2"].Status);
        Assert.Equal(1, r.Late);
        Assert.Equal(1, r.OnTime);
        Assert.Equal(2, r.Present);
    }

    [Fact]
    public async Task Bao_cao_thang_khop_bao_cao_di_tre_ve_som_va_tinh_dung_ngay_le_NV_moi()
    {
        Seed();
        var ctl = Ctl();
        var m = Data(await ctl.GetMonthlyAttendanceReport(year: 2026, month: 3));
        var le = Data(await Ctl().GetLateEarlyReport(new DateTime(2026, 3, 1), new DateTime(2026, 3, 31)));

        // Mẫu lương «Có ca» nghỉ thứ 7 + CN (phổ biến nhất): 22 ngày T2–T6 trừ ngày lễ lặp lại 26/03.
        Assert.Equal(21, m.WorkingDays);
        var items = m.Items.ToDictionary(i => i.EmployeeCode);
        Assert.False(items.ContainsKey("NV4"));

        // NV3 vào làm 16/03: chỉ vắng từ 16/03 (5 + 4 + 2 ngày), không phải cả tháng.
        Assert.Equal(11, items["NV3"].TotalAbsentDays);
        Assert.Equal(0, items["NV3"].TotalDaysWorked);

        // Ngày đi muộn của tháng khớp số lần trễ của báo cáo đi trễ về sớm.
        Assert.Equal(1, items["NV1"].TotalLateDays);
        Assert.Equal(0, items["NV2"].TotalLateDays);
        var nv1Le = Assert.Single(le.Items);
        Assert.Equal("NV1", nv1Le.EmployeeCode);
        Assert.Equal(1, nv1Le.LateCount);
        Assert.Equal(20, nv1Le.TotalLateMinutes);
        Assert.Equal(m.Items.Sum(i => i.TotalLateDays), le.TotalLateCount);

        // Có mặt 2 ngày; vắng 21 − 2 = 19 ngày; giờ làm 8h40 + 9h (lượt quẹt trùng không làm lệch cặp).
        Assert.Equal(2, items["NV1"].TotalDaysWorked);
        Assert.Equal(19, items["NV1"].TotalAbsentDays);
        Assert.Equal(17.67, items["NV1"].TotalWorkedHours, 2);
    }

    [Fact]
    public async Task Bao_cao_ky_nguoc_bi_tu_choi()
    {
        Seed();
        var res = await Ctl().GetLateEarlyReport(new DateTime(2026, 3, 31), new DateTime(2026, 3, 1));
        Assert.IsType<BadRequestObjectResult>(res.Result);
        var month = await Ctl().GetMonthlyAttendanceReport(year: 2026, month: 13);
        Assert.IsType<BadRequestObjectResult>(month.Result);
    }

    // ── Quy tắc thuần ───────────────────────────────────────────────────────

    static readonly ShiftMatchHelper.Candidate Ca = new(
        Guid.NewGuid(), new TimeSpan(8, 0, 0), new TimeSpan(17, 0, 0),
        LateGraceMinutes: 5, EarlyLeaveGraceMinutes: 5, MaximumAllowedLateMinutes: 15);

    [Fact]
    public void Quet_trung_khong_lam_lech_cap_vao_ra()
    {
        // Máy không ghi loại vào / ra: 08:10, 08:10:20 (trùng), 16:50 → một cặp 08:10–16:50.
        var day = new DateTime(2026, 3, 2);
        var punches = new[]
        {
            (day.AddHours(8).AddMinutes(10), AttendanceStates.CheckIn),
            (day.AddHours(8).AddMinutes(10).AddSeconds(20), AttendanceStates.CheckIn),
            (day.AddHours(16).AddMinutes(50), AttendanceStates.CheckIn),
        };
        var pairs = AttendanceReportRules.PairPunches(punches);
        Assert.Single(pairs);
        var r = AttendanceReportRules.ComputeDay([Ca], punches);
        Assert.Equal(10, r.LateMinutes);
        Assert.Equal(10, r.EarlyMinutes);
        Assert.Equal(1, r.LateCount);
        Assert.Equal(1, r.EarlyCount);
    }

    [Fact]
    public void Chua_gan_ca_khong_tinh_tre()
    {
        var day = new DateTime(2026, 3, 2);
        var r = AttendanceReportRules.ComputeDay([],
            [(day.AddHours(10), AttendanceStates.CheckIn), (day.AddHours(17), AttendanceStates.CheckOut)]);
        Assert.Equal(default, r);
    }

    [Fact]
    public void Ngay_le_lap_lai_va_ngay_le_rieng_NV()
    {
        var emp = Guid.NewGuid();
        var cal = HolidayCalendar.FromRows([
            (new DateTime(2025, 9, 2), true, null),
            (new DateTime(2026, 5, 1), false, $"[\"{emp}\"]"),
        ]);
        Assert.True(cal.IsHoliday(new DateTime(2026, 9, 2)));
        Assert.False(cal.IsHoliday(new DateTime(2024, 9, 2)));     // lặp lại chỉ từ năm tạo trở đi
        Assert.False(cal.IsHoliday(new DateTime(2026, 5, 1)));     // ngày lễ riêng không phải ngày lễ chung
        Assert.True(cal.IsHolidayFor(new DateTime(2026, 5, 1), emp, null));
        Assert.False(cal.IsHolidayFor(new DateTime(2026, 5, 1), Guid.NewGuid(), "X"));
    }

    [Fact]
    public void Nghi_nua_ca_tinh_nua_ngay_trong_ky()
    {
        var from = new DateTime(2026, 3, 1);
        var to = new DateTime(2026, 3, 31);
        Assert.Equal(0.5, AttendanceReportRules.LeaveDaysInRange(new DateTime(2026, 3, 2), new DateTime(2026, 3, 2), true, from, to));
        // Đơn vắt từ 28/02 tới 03/03 chỉ tính phần trong tháng 3.
        Assert.Equal(3, AttendanceReportRules.LeaveDaysInRange(new DateTime(2026, 2, 28), new DateTime(2026, 3, 3), false, from, to));
    }

    [Theory]
    [InlineData(null, null, EmployeeWorkStatus.Active, true)]
    [InlineData("2026-03-16", null, EmployeeWorkStatus.Active, false)]
    [InlineData(null, "2026-03-01", EmployeeWorkStatus.Resigned, false)]
    [InlineData(null, "2026-03-02", EmployeeWorkStatus.Resigned, true)]
    [InlineData(null, null, EmployeeWorkStatus.Resigned, false)]
    public void Trong_thoi_gian_lam_viec(string? join, string? resign, EmployeeWorkStatus st, bool expected)
    {
        static DateTime? D(string? s) => s == null ? null : DateTime.Parse(s);
        Assert.Equal(expected, AttendanceReportRules.IsEmployedOn(D(join), D(resign), st, new DateTime(2026, 3, 2)));
    }
}
