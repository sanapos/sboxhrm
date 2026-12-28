using System.Reflection;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Application.Commands.AttendanceCorrections;
using ZKTecoADMS.Application.Commands.ShiftSwaps.ApproveSwap;
using ZKTecoADMS.Application.Commands.WorkSchedules;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Leaves;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Vòng nhân sự: xếp / đăng ký ca ↔ nghỉ phép ↔ đổi ca ↔ chấm công ↔ phạt trễ sớm ↔ tăng ca. Mỗi test giữ lại một lỗi
/// đã gặp khi chạy thật.
/// </summary>
public class HrmScheduleLeaveAttendanceTests
{
    // ── Khung ────────────────────────────────────────────────────────────────
    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    /// <summary>Dịch vụ không liên quan tới test: gọi gì cũng trả mặc định.</summary>
    public class Silent : DispatchProxy
    {
        protected override object? Invoke(MethodInfo? method, object?[]? args)
        {
            var type = method!.ReturnType;
            if (type == typeof(Task)) return Task.CompletedTask;
            if (type.IsGenericType && type.GetGenericTypeDefinition() == typeof(Task<>))
            {
                var t = type.GetGenericArguments()[0];
                return typeof(Task).GetMethod(nameof(Task.FromResult))!.MakeGenericMethod(t)
                    .Invoke(null, [t.IsValueType ? Activator.CreateInstance(t) : null]);
            }
            return type.IsValueType && type != typeof(void) ? Activator.CreateInstance(type) : null;
        }
    }

    static EfRepository<T> Repo<T>(ZKTecoDbContext db) where T : Entity<Guid> =>
        new(db, NullLogger<EfRepository<T>>.Instance, new NoTenant());

    static AttendanceService Attendances(ZKTecoDbContext db) => new(
        Repo<Attendance>(db), Repo<Device>(db), Repo<DeviceUser>(db), Repo<Shift>(db), Repo<WorkSchedule>(db),
        Repo<PenaltySetting>(db), Repo<Employee>(db), Repo<PenaltyTicket>(db), Repo<EmployeeBenefit>(db),
        Repo<ShiftTemplate>(db), Repo<AppSettings>(db), Repo<Leave>(db), Repo<ShiftSalaryLevel>(db), Repo<Holiday>(db),
        NullLogger<AttendanceService>.Instance);

    /// <summary>Dựng handler: kho dữ liệu thật trên DB bộ nhớ, chấm công thật, còn lại im lặng.</summary>
    static T Make<T>(ZKTecoDbContext db)
    {
        var ctor = typeof(T).GetConstructors().Single();
        return (T)ctor.Invoke(ctor.GetParameters().Select(p =>
        {
            var t = p.ParameterType;
            if (t.IsGenericType && t.GetGenericTypeDefinition() == typeof(IRepository<>))
                return typeof(HrmScheduleLeaveAttendanceTests).GetMethod(nameof(Repo), BindingFlags.NonPublic | BindingFlags.Static)!
                    .MakeGenericMethod(t.GetGenericArguments()[0]).Invoke(null, [db]);
            if (t == typeof(IAttendanceService)) return Attendances(db);
            if (t == typeof(UserManager<ApplicationUser>)) return Users(db);
            if (t == typeof(IAttendanceDeletePreparer)) return null;
            return typeof(DispatchProxy).GetMethods().Single(m => m.Name == nameof(DispatchProxy.Create) && m.GetGenericArguments().Length == 2)
                .MakeGenericMethod(t, typeof(Silent)).Invoke(null, null);
        }).ToArray());
    }

    static UserManager<ApplicationUser> Users(ZKTecoDbContext db) => new(
        new Microsoft.AspNetCore.Identity.EntityFrameworkCore.UserStore<ApplicationUser, IdentityRole<Guid>, ZKTecoDbContext, Guid>(db),
        null!, null!, [], [], null!, null!, null!, NullLogger<UserManager<ApplicationUser>>.Instance);

    static readonly Guid Store = Guid.NewGuid();
    static DateTime Today => DateTime.UtcNow.AddHours(7).Date;

    static ZKTecoDbContext NewDb()
    {
        var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString()).Options);
        db.ChangeTracker.QueryTrackingBehavior = QueryTrackingBehavior.NoTracking;
        return db;
    }

    static ShiftTemplate Shift(string name, int from, int to) => new()
    {
        Id = Guid.NewGuid(), StoreId = Store, Name = name, StartTime = TimeSpan.FromHours(from), EndTime = TimeSpan.FromHours(to),
        LateGraceMinutes = 5, EarlyLeaveGraceMinutes = 5, MaximumAllowedLateMinutes = 15, IsActive = true,
    };

    static Employee Staff(string code, bool account = true) => new()
    {
        Id = Guid.NewGuid(), StoreId = Store, EmployeeCode = code, FirstName = code, LastName = "NV", IsActive = true,
        ApplicationUserId = account ? Guid.NewGuid() : null, WorkStatus = EmployeeWorkStatus.Active,
    };

    static Leave Approved(Employee e, DateTime day, Guid? creator = null) => new()
    {
        Id = Guid.NewGuid(), StoreId = Store, EmployeeId = e.Id, EmployeeUserId = creator ?? e.ApplicationUserId!.Value,
        ManagerId = Guid.NewGuid(), StartDate = day, EndDate = day, Reason = "x", Status = LeaveStatus.Approved, IsActive = true,
    };

    static WorkSchedule Row(Employee e, DateTime day, ShiftTemplate? shift) => new()
    {
        Id = Guid.NewGuid(), StoreId = Store, EmployeeUserId = e.Id, Date = day, ShiftId = shift?.Id, IsDayOff = shift == null, IsActive = true,
    };

    // ── Lượt vào đầu / ra cuối ───────────────────────────────────────────────
    static readonly ShiftPunchRoles.Slot Sang = new(TimeSpan.FromHours(6), TimeSpan.FromHours(14));
    static readonly ShiftPunchRoles.Slot Chieu = new(TimeSpan.FromHours(14), TimeSpan.FromHours(22));
    static readonly ShiftPunchRoles.Slot Dem = new(TimeSpan.FromHours(22), TimeSpan.FromHours(6));

    static DateTime At(string t) => DateTime.Parse("2026-12-" + t);

    static (ShiftPunchRoles.Slot?, ShiftPunchRoles.Slot?) Near(DateTime at, params ShiftPunchRoles.Slot[] slots)
    {
        static double D(TimeSpan a, TimeSpan b) { var d = Math.Abs((a - b).TotalMinutes); return Math.Min(d, 1440 - d); }
        ShiftPunchRoles.Slot? Pick(Func<ShiftPunchRoles.Slot, TimeSpan> f) => slots
            .Where(s => D(at.TimeOfDay, f(s)) <= 180).OrderBy(s => D(at.TimeOfDay, f(s))).Select(s => (ShiftPunchRoles.Slot?)s).FirstOrDefault();
        return (Pick(s => s.Start), Pick(s => s.End));
    }

    [Fact]
    public void Chi_luot_dau_la_vao_luot_cuoi_la_ra()
    {
        var r = ShiftPunchRoles.Classify([At("07 05:55"), At("07 06:40"), At("07 12:00"), At("07 14:03")], at => Near(at, Sang));
        Assert.Equal([At("07 05:55")], r.Arrivals);
        Assert.Equal([At("07 14:03")], r.Departures);
    }

    [Fact]
    public void Hai_ca_lien_nhau_luot_ra_ca_truoc_khong_tinh_la_vao_ca_sau()
    {
        var r = ShiftPunchRoles.Classify([At("07 05:55"), At("07 14:10"), At("07 14:40"), At("07 22:01")], at => Near(at, Sang, Chieu));
        Assert.Equal([At("07 05:55"), At("07 14:40")], r.Arrivals.Order());
        Assert.Equal([At("07 14:10"), At("07 22:01")], r.Departures.Order());
    }

    [Fact]
    public void Ca_dem_ghep_dung_qua_nua_dem()
    {
        var r = ShiftPunchRoles.Classify([At("07 21:55"), At("08 00:30"), At("08 05:00"), At("08 06:01"), At("08 21:50")], at => Near(at, Dem));
        Assert.Equal([At("07 21:55"), At("08 21:50")], r.Arrivals.Order());
        Assert.Equal([At("08 06:01")], r.Departures);
    }

    // ── Phạt trễ / sớm ───────────────────────────────────────────────────────
    static async Task<(ZKTecoDbContext Db, Device Device, DeviceUser User, Employee Nv)> PunchLabAsync()
    {
        var db = NewDb();
        var device = new Device { Id = Guid.NewGuid(), StoreId = Store, SerialNumber = "M1", DeviceName = "Máy" };
        var nv = Staff("NV1");
        var benefit = new Benefit { Id = Guid.NewGuid(), StoreId = Store, Name = "VP", Description = "shifts:Ca hành chính", RateType = SalaryRateType.Monthly };
        var user = new DeviceUser { Id = Guid.NewGuid(), DeviceId = device.Id, Pin = "1", Name = "1", EmployeeId = nv.Id };
        db.AddRange(device, nv, benefit, user, Shift("Ca hành chính", 8, 17),
            new PenaltySetting { Id = Guid.NewGuid(), StoreId = Store },
            new EmployeeBenefit { Id = Guid.NewGuid(), EmployeeId = nv.Id, BenefitId = benefit.Id, EffectiveDate = At("01 00:00").AddMonths(-2) });
        await db.SaveChangesAsync();
        db.ChangeTracker.Clear();
        return (db, device, user, nv);
    }

    static async Task PunchAsync((ZKTecoDbContext Db, Device Device, DeviceUser User, Employee Nv) lab, string at)
    {
        var a = new Attendance
        {
            Id = Guid.NewGuid(), DeviceId = lab.Device.Id, EmployeeId = lab.User.Id, PIN = "1", AttendanceTime = At(at), AttendanceState = AttendanceStates.CheckIn,
        };
        lab.Db.AttendanceLogs.Add(a);
        await lab.Db.SaveChangesAsync();
        lab.Db.ChangeTracker.Clear();
        await Attendances(lab.Db).UpdateShiftAttendancesAsync([a], lab.Device);
        lab.Db.ChangeTracker.Clear();
    }

    static Task<List<PenaltyTicket>> TicketsAsync(ZKTecoDbContext db) => db.PenaltyTickets.AsNoTracking()
        .Where(t => t.Type == PenaltyTicketType.Late || t.Type == PenaltyTicketType.EarlyLeave).ToListAsync();

    [Fact]
    public async Task Vao_dung_gio_roi_quet_lai_khong_bi_phat_tre()
    {
        var lab = await PunchLabAsync();
        foreach (var t in new[] { "09 07:55", "09 08:30", "09 17:05" }) await PunchAsync(lab, t);
        Assert.Empty(await TicketsAsync(lab.Db));
    }

    [Fact]
    public async Task Ra_giua_ca_roi_lam_tiep_toi_het_ca_thi_huy_phieu_ve_som()
    {
        var lab = await PunchLabAsync();
        await PunchAsync(lab, "09 07:55");
        await PunchAsync(lab, "09 15:00");
        var early = Assert.Single(await TicketsAsync(lab.Db));
        Assert.Equal((PenaltyTicketType.EarlyLeave, 120, PenaltyTicketStatus.Pending), (early.Type, early.MinutesLateOrEarly ?? 0, early.Status));

        await PunchAsync(lab, "09 17:03");
        early = Assert.Single(await TicketsAsync(lab.Db));
        Assert.Equal(PenaltyTicketStatus.Cancelled, early.Status);
        Assert.StartsWith(AutoPenaltyTickets.SystemCancelPrefix, early.CancellationReason);
    }

    [Fact]
    public async Task May_gui_bu_luot_som_hon_thi_huy_phieu_tre()
    {
        var lab = await PunchLabAsync();
        await PunchAsync(lab, "09 08:40");
        Assert.Equal(40, Assert.Single(await TicketsAsync(lab.Db)).MinutesLateOrEarly);
        await PunchAsync(lab, "09 07:58");
        Assert.All(await TicketsAsync(lab.Db), t => Assert.Equal(PenaltyTicketStatus.Cancelled, t.Status));
    }

    // ── Sửa công: duyệt rồi hoàn duyệt ───────────────────────────────────────
    [Fact]
    public async Task Duyet_doi_gio_roi_hoan_duyet_tra_lai_dung_gio_va_tinh_lai_phat()
    {
        var lab = await PunchLabAsync();
        await PunchAsync(lab, "09 08:40");
        await PunchAsync(lab, "09 17:05");
        var db = lab.Db;
        var log = await db.AttendanceLogs.AsNoTracking().OrderBy(a => a.AttendanceTime).FirstAsync();
        var approver = new ApplicationUser { Id = Guid.NewGuid(), UserName = "ql", Email = "ql@x.test", FirstName = "QL", LastName = "" };
        var fix = new AttendanceCorrectionRequest
        {
            Id = Guid.NewGuid(), StoreId = Store, EmployeeUserId = lab.Nv.ApplicationUserId!.Value, EmployeeCode = "NV1", EmployeeName = "NV1",
            Action = CorrectionAction.Edit, AttendanceId = log.Id, OldDate = At("09 00:00"), OldTime = new TimeSpan(8, 40, 0),
            NewDate = At("09 00:00"), NewTime = new TimeSpan(7, 58, 0), NewPunchType = "0", Reason = "máy hỏng", IsActive = true,
        };
        db.AddRange(approver, fix, new ApplicationUser { Id = lab.Nv.ApplicationUserId.Value, UserName = "nv", Email = "nv@x.test", FirstName = "NV", LastName = "" },
            new ApprovalRecord { Id = Guid.NewGuid(), CorrectionRequestId = fix.Id, StepOrder = 1, AssignedUserId = approver.Id, StoreId = Store });
        await db.SaveChangesAsync();
        db.ChangeTracker.Clear();

        async Task<string> State() => string.Join(",", (await db.AttendanceLogs.AsNoTracking().OrderBy(a => a.AttendanceTime).ToListAsync())
                .Select(a => a.AttendanceTime.ToString("HH:mm")))
            + " trễ:" + (await TicketsAsync(db)).Count(t => t.Type == PenaltyTicketType.Late && t.Status != PenaltyTicketStatus.Cancelled);
        Assert.Equal("08:40,17:05 trễ:1", await State());

        var ok = await Make<ApproveAttendanceCorrectionHandler>(db).Handle(
            new ApproveAttendanceCorrectionCommand(Store, fix.Id, approver.Id, true, null), default);
        Assert.True(ok.IsSuccess, ok.Message);
        db.ChangeTracker.Clear();
        Assert.Equal("07:58,17:05 trễ:0", await State());

        var again = await Make<ApproveAttendanceCorrectionHandler>(db).Handle(
            new ApproveAttendanceCorrectionCommand(Store, fix.Id, approver.Id, true, null), default);
        Assert.False(again.IsSuccess);
        db.ChangeTracker.Clear();

        var undo = await Make<UndoApproveAttendanceCorrectionHandler>(db).Handle(
            new UndoApproveAttendanceCorrectionCommand(Store, fix.Id, approver.Id), default);
        Assert.True(undo.IsSuccess, undo.Message);
        db.ChangeTracker.Clear();
        Assert.Equal("08:40,17:05 trễ:1", await State());
    }

    // ── Đơn nghỉ là của ai, có xếp ca được không ─────────────────────────────
    [Fact]
    public void Don_tao_ho_nguoi_khong_co_tai_khoan_khong_phai_don_cua_quan_ly()
    {
        var manager = Staff("QL");
        var nv = Staff("NV", account: false);
        var leave = Approved(nv, Today, manager.ApplicationUserId);
        Assert.True(LeaveOwner.Is(leave, nv.Id, null));
        Assert.False(LeaveOwner.Is(leave, manager.Id, manager.ApplicationUserId));
        Assert.True(ScheduleEligibility.OnLeave([leave], nv, Today, Guid.NewGuid()));
        Assert.False(ScheduleEligibility.OnLeave([leave], manager, Today, Guid.NewGuid()));
    }

    [Fact]
    public void Nghi_nua_ca_hoac_nghi_ca_khac_van_xep_duoc()
    {
        var nv = Staff("NV");
        var half = Approved(nv, Today); half.IsHalfShift = true;
        Assert.False(ScheduleEligibility.OnLeave([half], nv, Today, Guid.NewGuid()));
        Guid off = Guid.NewGuid(), other = Guid.NewGuid();
        var oneShift = Approved(nv, Today); oneShift.ShiftIds = [off];
        Assert.True(ScheduleEligibility.OnLeave([oneShift], nv, Today, off));
        Assert.False(ScheduleEligibility.OnLeave([oneShift], nv, Today, other));
    }

    [Fact]
    public void Nguoi_nghi_viec_chi_xep_duoc_toi_ngay_lam_cuoi()
    {
        var nv = Staff("NV");
        Assert.Null(ScheduleEligibility.LeftMessage(nv, Today));
        nv.WorkStatus = EmployeeWorkStatus.Resigned;
        nv.ResignationDate = Today;
        Assert.Null(ScheduleEligibility.LeftMessage(nv, Today));
        Assert.Contains("đã nghỉ việc", ScheduleEligibility.LeftMessage(nv, Today.AddDays(1)));
    }

    // ── Xếp ca ───────────────────────────────────────────────────────────────
    [Fact]
    public async Task Xep_hang_loat_noi_ro_ngay_bi_bo_qua()
    {
        var db = NewDb();
        var ca = Shift("Ca sáng", 6, 14);
        Employee onLeave = Staff("A"), left = Staff("B"), fine = Staff("C");
        left.WorkStatus = EmployeeWorkStatus.Resigned;
        var d1 = Today.AddDays(3);
        db.AddRange(ca, onLeave, left, fine, Approved(onLeave, d1));
        await db.SaveChangesAsync();
        db.ChangeTracker.Clear();

        var r = await Make<BulkCreateWorkSchedulesHandler>(db).Handle(new BulkCreateWorkSchedulesCommand(
            Store, [onLeave.Id, left.Id, fine.Id], ca.Id, d1, d1.AddDays(1), [.. Enum.GetValues<DayOfWeek>()]), default);

        Assert.True(r.IsSuccess, r.Message);
        Assert.Equal(3, r.Data!.Count); // C hai ngày, A ngày sau
        Assert.Equal(2, r.Warnings!.Count);
        Assert.Contains(r.Warnings, w => w.StartsWith("NV A:") && w.Contains("nghỉ phép đã duyệt"));
        Assert.Contains(r.Warnings, w => w.StartsWith("NV B:") && w.Contains("đã nghỉ việc"));
    }

    [Fact]
    public async Task Doi_ca_tren_lich_khong_vuot_duoc_dinh_muc()
    {
        var db = NewDb();
        ShiftTemplate sang = Shift("Ca sáng", 6, 14), chieu = Shift("Ca chiều", 14, 22);
        Employee a = Staff("A"), b = Staff("B");
        var day = Today.AddDays(3);
        var rowB = Row(b, day, chieu);
        db.AddRange(sang, chieu, a, b, Row(a, day, sang), rowB,
            new Store { Id = Store, Name = "CH", Code = "ch" },
            new ShiftStaffingQuota { Id = Guid.NewGuid(), StoreId = Store, ShiftTemplateId = sang.Id, MinEmployees = 1, MaxEmployees = 1, IsActive = true });
        await db.SaveChangesAsync();
        db.ChangeTracker.Clear();

        var r = await Make<UpdateWorkScheduleHandler>(db).Handle(
            new UpdateWorkScheduleCommand(Store, rowB.Id, sang.Id, null, null, false, null), default);

        Assert.False(r.IsSuccess);
        Assert.Contains("định mức", r.Message);
        Assert.Equal(chieu.Id, (await db.WorkSchedules.AsNoTracking().SingleAsync(x => x.Id == rowB.Id)).ShiftId);
    }

    // ── Đổi ca ───────────────────────────────────────────────────────────────
    static async Task<(ZKTecoDbContext Db, ShiftSwapRequest Swap, Employee A, Employee B)> SwapLabAsync(Action<ZKTecoDbContext, Employee, Employee, DateTime, DateTime>? extra = null)
    {
        var db = NewDb();
        ShiftTemplate sang = Shift("Ca sáng", 6, 14), chieu = Shift("Ca chiều", 14, 22);
        Employee a = Staff("A"), b = Staff("B");
        DateTime d1 = Today.AddDays(2), d2 = Today.AddDays(3);
        var swap = new ShiftSwapRequest
        {
            Id = Guid.NewGuid(), StoreId = Store, RequesterUserId = a.ApplicationUserId!.Value, TargetUserId = b.ApplicationUserId!.Value,
            RequesterDate = d1, RequesterShiftId = sang.Id, TargetDate = d2, TargetShiftId = chieu.Id,
            Status = ShiftSwapStatus.TargetAccepted, TargetAccepted = true, IsActive = true,
        };
        db.AddRange(sang, chieu, a, b, Row(a, d1, sang), Row(a, d2, null), Row(b, d2, chieu), swap);
        extra?.Invoke(db, a, b, d1, d2);
        await db.SaveChangesAsync();
        db.ChangeTracker.Clear();
        return (db, swap, a, b);
    }

    [Fact]
    public async Task Doi_ca_vao_ngay_nghi_thi_ngay_nghi_chuyen_sang_ngay_nhuong_ca()
    {
        var (db, swap, a, b) = await SwapLabAsync();
        var r = await Make<ApproveSwapHandler>(db).Handle(new ApproveSwapCommand(Store, swap.Id, Guid.NewGuid(), true, null, null), default);
        Assert.True(r.IsSuccess, r.Message);

        async Task<string> Week(Employee e) => string.Join(" ", (await db.WorkSchedules.AsNoTracking()
            .Where(x => x.EmployeeUserId == e.Id).OrderBy(x => x.Date).ToListAsync())
            .Select(x => $"{(x.Date - Today).Days}:{(x.IsDayOff ? "nghỉ" : "ca")}"));
        Assert.Equal("2:nghỉ 3:ca", await Week(a)); // trước đây ngày 3 vừa «nghỉ» vừa có ca, ngày 2 trống → tính vắng
        Assert.Equal("2:ca 3:nghỉ", await Week(b));
    }

    [Fact]
    public async Task Khong_doi_ca_cho_nguoi_da_duyet_nghi_phep_ngay_do()
    {
        var (db, swap, _, _) = await SwapLabAsync((x, _, b, d1, _) => x.Add(Approved(b, d1)));
        var r = await Make<ApproveSwapHandler>(db).Handle(new ApproveSwapCommand(Store, swap.Id, Guid.NewGuid(), true, null, null), default);
        Assert.False(r.IsSuccess);
        Assert.Contains("nghỉ phép", r.Message);
        Assert.Equal(ShiftSwapStatus.TargetAccepted, (await db.ShiftSwapRequests.AsNoTracking().SingleAsync()).Status);
    }

    // ── Tăng ca ──────────────────────────────────────────────────────────────
    [Theory]
    [InlineData("18:00", "21:00", 3, null)]
    [InlineData("22:00", "02:00", 4, null)]     // qua đêm: trước đây báo «giờ kết thúc phải sau giờ bắt đầu»
    [InlineData("18:00", "18:00", 0, "khác giờ")]
    [InlineData("20:00", "19:00", 23, "23 giờ")] // gõ nhầm
    public void Gio_tang_ca(string from, string to, int hours, string? error)
    {
        TimeSpan a = TimeSpan.Parse(from), b = TimeSpan.Parse(to);
        Assert.Equal(hours, OvertimesController.PlannedHours(a, b));
        if (error == null) Assert.Null(OvertimesController.HoursError(a, b));
        else Assert.Contains(error, OvertimesController.HoursError(a, b));
    }

    // ── Ngày phải đi làm ─────────────────────────────────────────────────────
    [Fact]
    public async Task Lich_xep_ca_thang_ngay_nghi_tuan()
    {
        var db = NewDb();
        var nv = Staff("A");
        var ca = Shift("Ca sáng", 6, 14);
        var sunday = At("13 00:00");
        db.AddRange(nv, ca, Row(nv, sunday, ca), Row(nv, sunday.AddDays(1), null));
        await db.SaveChangesAsync();

        var cal = await WorkDayCalendar.LoadAsync(db, Store, [new(nv.Id, nv.EmployeeCode, nv.ApplicationUserId)], sunday.AddDays(-7), sunday.AddDays(7));
        Assert.True(cal.IsWorkingDay(nv.Id, sunday));             // Chủ nhật có xếp ca → phải đi làm
        Assert.False(cal.IsWorkingDay(nv.Id, sunday.AddDays(1))); // thứ 2 ghi «Nghỉ» trên lịch
        Assert.True(cal.IsWorkingDay(nv.Id, sunday.AddDays(2)));
        Assert.False(cal.IsWorkingDay(nv.Id, sunday.AddDays(7))); // Chủ nhật chưa xếp lịch → nghỉ tuần
    }
}
