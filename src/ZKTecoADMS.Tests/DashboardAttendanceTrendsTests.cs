using System.Security.Claims;
using System.Text.Encodings.Web;
using System.Text.Json;
using MediatR;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Chuyên cần trên Tổng quan: không bỏ cuối tuần cố định, người nghỉ phép không tính vắng,
/// NV đã nghỉ việc không tính, ngày nghỉ theo thiết lập lương.
/// </summary>
public class DashboardAttendanceTrendsTests
{
    static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    readonly Guid _store = Guid.NewGuid();
    readonly ServiceProvider _sp;
    readonly ZKTecoDbContext _db;

    public DashboardAttendanceTrendsTests()
    {
        var services = new ServiceCollection();
        services.AddDbContext<ZKTecoDbContext>(o => o.UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking));
        _sp = services.BuildServiceProvider();
        _db = _sp.CreateScope().ServiceProvider.GetRequiredService<ZKTecoDbContext>();
    }

    DashboardController Ctl() => new(null!, NullLogger<DashboardController>.Instance, _db)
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

    /// <summary>Tính chuyên cần tại một giờ cố định (kết quả «chưa tới giờ» / «vắng» phụ thuộc giờ xem).</summary>
    async Task<Dictionary<string, OverviewAttendanceBuilder.Day>> At(DateTime nowVn, int days) =>
        (await OverviewAttendanceBuilder.BuildAsync(_db, _store, _db.Employees.Where(e => e.StoreId == _store), nowVn, days))
        .ToDictionary(d => d.Date);

    Employee Nv(string code, Action<Employee>? set = null)
    {
        var e = new Employee
        {
            Id = Guid.NewGuid(), StoreId = _store, EmployeeCode = code, FirstName = code, LastName = "NV",
            WorkStatus = EmployeeWorkStatus.Active,
        };
        set?.Invoke(e);
        _db.Employees.Add(e);
        return e;
    }

    void Pay(Employee e, string? shifts, string weeklyOff = "", DateTime? from = null)
    {
        var b = new Benefit
        {
            Id = Guid.NewGuid(), StoreId = _store, Name = "Lương " + e.EmployeeCode, RateType = SalaryRateType.Monthly,
            PaidLeaveType = "schedule", WeeklyOffDays = weeklyOff, Description = shifts == null ? null : "shifts:" + shifts,
        };
        _db.Benefits.Add(b);
        _db.EmployeeBenefits.Add(new EmployeeBenefit { Id = Guid.NewGuid(), EmployeeId = e.Id, BenefitId = b.Id, EffectiveDate = from ?? new DateTime(2026, 1, 1) });
    }

    void Shift(string name, int start, int end) => _db.ShiftTemplates.Add(new ShiftTemplate
    {
        Id = Guid.NewGuid(), StoreId = _store, Name = name, StartTime = TimeSpan.FromHours(start), EndTime = TimeSpan.FromHours(end),
        LateGraceMinutes = 5, EarlyLeaveGraceMinutes = 5, IsActive = true,
    });

    void Punch(Device d, string pin, DateTime at, AttendanceStates st = AttendanceStates.CheckIn) => _db.AttendanceLogs.Add(new Attendance
    {
        Id = Guid.NewGuid(), DeviceId = d.Id, PIN = pin, AttendanceTime = at, AttendanceState = st,
    });

    Device Machine()
    {
        var d = new Device { Id = Guid.NewGuid(), StoreId = _store, SerialNumber = Guid.NewGuid().ToString("N"), DeviceName = "Máy" };
        _db.Devices.Add(d);
        return d;
    }

    static string St(OverviewAttendanceBuilder.Day d, string code) => d.Employees.Single(e => e.EmployeeCode == code).Status;

    [Fact]
    public async Task Chua_toi_gio_vao_ca_thi_chua_goi_la_vang()
    {
        var day = new DateTime(2026, 12, 23); // thứ Tư
        Shift("Hành chính", 8, 17); Shift("Ca chiều", 14, 22);
        var (hc, chieu, haiCa, khongCa) = (Nv("HC"), Nv("CHIEU"), Nv("HAICA"), Nv("KHONGCA"));
        Pay(hc, "Hành chính"); Pay(chieu, "Ca chiều"); Pay(haiCa, "Hành chính,Ca chiều"); Pay(khongCa, null);
        await _db.SaveChangesAsync();

        var som = (await At(day.AddHours(7), 1))["2026-12-23"];
        Assert.Equal((0, 4, 4, 0.0), (som.Absent, som.NotYet, som.Total, som.AttendanceRate));
        Assert.All(som.Employees, e => Assert.Equal(OverviewAttendanceBuilder.StNotYet, e.Status));

        var trua = (await At(day.AddHours(10), 1))["2026-12-23"];
        Assert.Equal((2, 2), (trua.Absent, trua.NotYet));
        Assert.Equal(("Absent", "Not Yet", "Not Yet", "Absent"), (St(trua, "HC"), St(trua, "CHIEU"), St(trua, "HAICA"), St(trua, "KHONGCA")));

        // Ngày đã qua: không ai còn «chưa tới giờ».
        var qua = (await At(day.AddDays(1).AddHours(7), 2))["2026-12-23"];
        Assert.Equal((4, 0), (qua.Absent, qua.NotYet));
    }

    [Fact]
    public async Task Ca_dem_ngay_le_ngay_vao_lam_va_nghi_viec()
    {
        var day = new DateTime(2026, 12, 23);
        Shift("Ca đêm", 22, 6); Shift("Hành chính", 8, 17);
        var may = Machine();
        var dem = Nv("DEM"); Pay(dem, "Ca đêm");
        var moi = Nv("MOI", e => e.JoinDate = day.AddDays(1)); Pay(moi, "Hành chính");
        var nghi = Nv("NGHI", e => { e.WorkStatus = EmployeeWorkStatus.Resigned; e.ResignationDate = day; }); Pay(nghi, "Hành chính");
        Punch(may, "DEM", day.AddHours(21).AddMinutes(55));
        Punch(may, "DEM", day.AddDays(1).AddHours(6).AddMinutes(5), AttendanceStates.CheckOut);
        _db.Holidays.Add(new Holiday { Id = Guid.NewGuid(), StoreId = _store, Name = "Nghỉ công ty", Date = day.AddDays(2), IsActive = true });
        await _db.SaveChangesAsync();

        var d = await At(day.AddDays(3).AddHours(5), 4);
        // Ca đêm 22h–6h: một ngày công, giờ ra 06:05 không thành ngày có mặt riêng; người chưa vào làm không tính vắng.
        Assert.Equal((1, 1, 2), (d["2026-12-23"].Present, d["2026-12-23"].Absent, d["2026-12-23"].Headcount));
        Assert.Equal((0, 2, 2), (d["2026-12-24"].Present, d["2026-12-24"].Absent, d["2026-12-24"].Headcount));
        // Ngày lễ: không ai vắng.
        Assert.Equal((0, 0, true), (d["2026-12-25"].Absent, d["2026-12-25"].Total, d["2026-12-25"].IsHoliday));
        // Số cá nhân của nhân viên cùng cách tính: 23/12 có mặt, 24/12 vắng, 25/12 lễ, 26/12 ca 22 giờ chưa bắt đầu.
        var toi = await OverviewAttendanceBuilder.StatsForAsync(_db, _store, dem.Id, day.AddDays(3).AddHours(5), "week");
        Assert.Equal((1, "8.2", 0, "week"), (toi.PresentDays, toi.AverageWorkHours, toi.LateCheckIns, toi.Period));
        var vao = await OverviewAttendanceBuilder.StatsForAsync(_db, _store, moi.Id, day.AddDays(3).AddHours(5), "month");
        Assert.Equal((1, 0, 1, 0.0, "month"), (vao.TotalWorkDays, vao.PresentDays, vao.AbsentDays, vao.AttendanceRate, vao.Period));
        // Ngày cũ kèm tên người vắng để bấm cột biểu đồ xem được.
        Assert.Equal(["DEM", "MOI"], d["2026-12-24"].Employees.Select(e => e.EmployeeCode).OrderBy(x => x));
    }

    [Fact]
    public async Task Doi_ky_xem_khong_doi_so_cua_cung_mot_ngay()
    {
        var day = new DateTime(2026, 12, 23);
        Shift("Hành chính", 8, 17);
        var nv = Nv("NV1"); Pay(nv, "Hành chính");
        // Chỉ xếp lịch 3 tuần trước: tuần này không xếp → theo thiết lập lương, xem kỳ nào cũng là vắng.
        _db.WorkSchedules.Add(new WorkSchedule { Id = Guid.NewGuid(), StoreId = _store, EmployeeUserId = nv.Id, Date = day.AddDays(-20), IsActive = true });
        await _db.SaveChangesAsync();
        foreach (var n in new[] { 1, 7, 30 })
            Assert.Equal(1, (await At(day.AddHours(20), n))["2026-12-23"].Absent);
    }

    [Fact]
    public async Task Hai_may_trung_ma_khong_tinh_nham_nguoi()
    {
        var day = new DateTime(2026, 12, 23);
        Shift("Hành chính", 8, 17);
        var (a, b) = (Nv("A"), Nv("B")); Pay(a, "Hành chính"); Pay(b, "Hành chính");
        var (m1, m2) = (Machine(), Machine());
        _db.DeviceUsers.Add(new DeviceUser { Id = Guid.NewGuid(), DeviceId = m1.Id, Pin = "1", Name = "A", EmployeeId = a.Id });
        _db.DeviceUsers.Add(new DeviceUser { Id = Guid.NewGuid(), DeviceId = m2.Id, Pin = "1", Name = "B", EmployeeId = b.Id });
        Punch(m2, "1", day.AddHours(8).AddMinutes(20));
        await _db.SaveChangesAsync();

        var d = (await At(day.AddHours(12), 1))["2026-12-23"];
        Assert.Equal(("Absent", "Late"), (St(d, "A"), St(d, "B")));
        Assert.Equal(20, d.Employees.Single(e => e.EmployeeCode == "B").LateMinutes);

        // Người xem chỉ quản lý A: lượt chấm của B (trùng mã 1) không được tính thành của A.
        var chiA = (await OverviewAttendanceBuilder.BuildAsync(_db, _store, _db.Employees.Where(e => e.Id == a.Id), day.AddHours(12), 1)).Single();
        Assert.Equal((0, 1), (chiA.Present, chiA.Absent));
    }

    [Fact]
    public async Task Hom_nay_tinh_ca_cuoi_tuan_nghi_phep_khong_tinh_vang()
    {
        // Giờ chấm công trong DB là giờ tường VN, đọc ra Kind=Unspecified.
        var today = DateTime.SpecifyKind(DateTime.UtcNow.AddHours(7).Date, DateTimeKind.Unspecified);
        var device = new Device { Id = Guid.NewGuid(), StoreId = _store, SerialNumber = "SN1", DeviceName = "Máy" };
        _db.Devices.Add(device);
        // Thiết lập lương «theo lịch phân ca» → không có thứ nghỉ cố định: hôm nay (kể cả thứ 7 / CN) phải đi làm.
        // Lương tháng: lương giờ (giá trị mặc định của RateType) không tính «phải đi làm» khi chưa xếp ca.
        var profile = new Benefit
        {
            Id = Guid.NewGuid(), StoreId = _store, Name = "Lương", PaidLeaveType = "schedule", RateType = SalaryRateType.Monthly,
        };
        _db.Benefits.Add(profile);
        Employee E(string code, EmployeeWorkStatus st = EmployeeWorkStatus.Active) => new()
        {
            Id = Guid.NewGuid(), StoreId = _store, EmployeeCode = code, FirstName = code, LastName = "NV",
            ApplicationUserId = Guid.NewGuid(), WorkStatus = st,
        };
        var present = E("NV1");
        var onLeave = E("NV2");
        var absent = E("NV3");
        var resigned = E("NV4", EmployeeWorkStatus.Resigned);
        _db.Employees.AddRange(present, onLeave, absent, resigned);
        foreach (var e in new[] { present, onLeave, absent, resigned })
            _db.EmployeeBenefits.Add(new EmployeeBenefit
            {
                Id = Guid.NewGuid(), EmployeeId = e.Id, BenefitId = profile.Id, EffectiveDate = today.AddDays(-60),
            });
        _db.AttendanceLogs.Add(new Attendance
        {
            Id = Guid.NewGuid(), DeviceId = device.Id, PIN = "NV1", AttendanceTime = today.AddHours(8),
            AttendanceState = AttendanceStates.CheckIn,
        });
        // Máy không ghi loại vào/ra: lần chấm cuối ngày = giờ ra.
        _db.AttendanceLogs.Add(new Attendance
        {
            Id = Guid.NewGuid(), DeviceId = device.Id, PIN = "NV1", AttendanceTime = today.AddHours(17).AddMinutes(5),
            AttendanceState = AttendanceStates.CheckIn,
        });
        _db.Leaves.Add(new Leave
        {
            Id = Guid.NewGuid(), StoreId = _store, EmployeeUserId = onLeave.ApplicationUserId!.Value,
            StartDate = today, EndDate = today, Status = LeaveStatus.Approved, Type = LeaveType.AnnualLeave,
        });
        await _db.SaveChangesAsync();

        // Xem lúc 23 giờ: chạy kiểm thử vào sáng sớm thì NV3 còn «chưa tới giờ».
        var row = JsonDocument.Parse(JsonSerializer.Serialize(
            (await At(today.AddHours(23), 3))[today.ToString("yyyy-MM-dd")], Json)).RootElement;

        Assert.Equal(1, row.GetProperty("present").GetInt32());
        Assert.Equal(1, row.GetProperty("onTime").GetInt32());
        Assert.Equal(1, row.GetProperty("onLeave").GetInt32());   // nghỉ phép không tính vắng
        Assert.Equal(1, row.GetProperty("absent").GetInt32());    // NV3; NV4 đã nghỉ việc không tính
        Assert.Equal(3, row.GetProperty("total").GetInt32());

        // «Nhân viên hôm nay» theo chấm công thực tế (gồm NV không có ca kiểu cũ).
        var emps = row.GetProperty("employees").EnumerateArray()
            .ToDictionary(e => e.GetProperty("employeeCode").GetString()!);
        Assert.Equal(3, emps.Count);
        Assert.Equal("Present", emps["NV1"].GetProperty("status").GetString());
        Assert.Equal("08:00", emps["NV1"].GetProperty("checkIn").GetString());
        Assert.Equal("17:05", emps["NV1"].GetProperty("checkOut").GetString());
        Assert.Equal("On Leave", emps["NV2"].GetProperty("status").GetString());
        Assert.Equal("Absent", emps["NV3"].GetProperty("status").GetString());
        Assert.False(emps.ContainsKey("NV4"));
        // Cửa hàng chưa tạo ca: không ai được tính trễ — báo lý do (NV4 đã nghỉ việc không tính).
        Assert.False(row.GetProperty("storeHasShifts").GetBoolean());
        Assert.Equal(3, row.GetProperty("noShiftEmployeeCount").GetInt32());
    }

    [Fact]
    public async Task Di_tre_chi_theo_ca_thiet_lap_luong_tinh_du_phut()
    {
        // Giờ chấm công trong DB là giờ tường VN, đọc ra Kind=Unspecified.
        var today = DateTime.SpecifyKind(DateTime.UtcNow.AddHours(7).Date, DateTimeKind.Unspecified);
        var device = new Device { Id = Guid.NewGuid(), StoreId = _store, SerialNumber = "SN2", DeviceName = "Máy" };
        _db.Devices.Add(device);
        var caSang = new ShiftTemplate
        {
            Id = Guid.NewGuid(), StoreId = _store, Name = "Ca sáng", StartTime = new TimeSpan(7, 0, 0),
            EndTime = new TimeSpan(16, 0, 0), LateGraceMinutes = 5, EarlyLeaveGraceMinutes = 5, IsActive = true,
        };
        _db.ShiftTemplates.Add(caSang);
        // NV1: mẫu lương gán «Ca sáng». NV2: mẫu lương không gán ca nhưng CÓ lịch xếp ca 07:00 — không tính trễ.
        var coCa = new Benefit { Id = Guid.NewGuid(), StoreId = _store, Name = "Có ca", Description = "shifts:Ca  SÁNG|x:1", WeeklyOffDays = "" };
        var khongCa = new Benefit { Id = Guid.NewGuid(), StoreId = _store, Name = "Không ca" };
        _db.Benefits.AddRange(coCa, khongCa);
        Employee E(string code) => new()
        {
            Id = Guid.NewGuid(), StoreId = _store, EmployeeCode = code, FirstName = code, LastName = "NV",
            ApplicationUserId = Guid.NewGuid(), WorkStatus = EmployeeWorkStatus.Active,
        };
        var nv1 = E("NV1");
        var nv2 = E("NV2");
        _db.Employees.AddRange(nv1, nv2);
        _db.EmployeeBenefits.AddRange(
            new EmployeeBenefit { Id = Guid.NewGuid(), EmployeeId = nv1.Id, BenefitId = coCa.Id, EffectiveDate = today.AddDays(-60) },
            new EmployeeBenefit { Id = Guid.NewGuid(), EmployeeId = nv2.Id, BenefitId = khongCa.Id, EffectiveDate = today.AddDays(-60) });
        _db.WorkSchedules.Add(new WorkSchedule
        {
            Id = Guid.NewGuid(), StoreId = _store, EmployeeUserId = nv2.Id, Date = today, ShiftId = caSang.Id,
            IsActive = true,
        });
        foreach (var (pin, at) in new[] { ("NV1", today.AddHours(7).AddMinutes(7)), ("NV2", today.AddHours(7).AddMinutes(30)) })
            _db.AttendanceLogs.Add(new Attendance
            {
                Id = Guid.NewGuid(), DeviceId = device.Id, PIN = pin, AttendanceTime = at,
                AttendanceState = AttendanceStates.CheckIn,
            });
        await _db.SaveChangesAsync();

        var res = Assert.IsType<OkObjectResult>(await Ctl().GetAttendanceTrends(days: 1));
        var row = JsonDocument.Parse(JsonSerializer.Serialize(res.Value, Json)).RootElement
            .GetProperty("data").EnumerateArray().Single();
        Assert.Equal(2, row.GetProperty("present").GetInt32());
        Assert.Equal(1, row.GetProperty("late").GetInt32());
        // Ca 7:00, ân hạn 5 phút, vào 7:07 → trễ 7 phút (không trừ ân hạn).
        var late = row.GetProperty("lateEmployees").EnumerateArray().Single();
        Assert.Equal("NV1", late.GetProperty("pin").GetString());
        Assert.Equal(7, late.GetProperty("lateMinutes").GetInt32());
        var emps = row.GetProperty("employees").EnumerateArray().ToDictionary(e => e.GetProperty("employeeCode").GetString()!);
        Assert.Equal("Late", emps["NV1"].GetProperty("status").GetString());
        Assert.Equal(7, emps["NV1"].GetProperty("lateMinutes").GetInt32());
        Assert.Equal("Present", emps["NV2"].GetProperty("status").GetString());
        Assert.Equal("Chưa gán ca", emps["NV2"].GetProperty("shiftName").GetString());
        // Báo cho khách: NV2 chưa gán ca trong thiết lập lương nên không tính trễ.
        Assert.True(row.GetProperty("storeHasShifts").GetBoolean());
        Assert.Equal(1, row.GetProperty("noShiftEmployeeCount").GetInt32());
        var noShift = row.GetProperty("noShiftEmployees").EnumerateArray().Single();
        Assert.Equal("NV2", noShift.GetProperty("employeeCode").GetString());
    }

    [Theory]
    [InlineData("Saturday,Sunday", null, new[] { DayOfWeek.Saturday, DayOfWeek.Sunday })]
    [InlineData(null, "sunday", new[] { DayOfWeek.Sunday })]
    [InlineData(null, "sat-sun", new[] { DayOfWeek.Saturday, DayOfWeek.Sunday })]
    [InlineData(null, "schedule", new DayOfWeek[0])]
    [InlineData(null, null, new[] { DayOfWeek.Sunday })]
    public void Ngay_nghi_tuan_tu_thiet_lap_luong(string? weekly, string? paidLeave, DayOfWeek[] expected)
    {
        Assert.Equal(expected.ToHashSet(), WeeklyOffCalendar.ParseWeeklyOff(weekly, paidLeave));
    }
}
