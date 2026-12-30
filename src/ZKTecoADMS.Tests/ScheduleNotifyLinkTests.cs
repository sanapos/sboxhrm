using System.Reflection;
using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.Identity.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Application.Commands.Leaves.RejectLeave;
using ZKTecoADMS.Application.Commands.WorkSchedules;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Entities.Base;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Tin về lịch gửi chính nhân viên kèm ngày để app mở đúng tuần: trước đây luôn mở tuần hiện tại, ca của tuần sau đọc thành
/// «Chưa có ca». Tin nhờ duyệt không kèm ngày: người duyệt cần màn «Cần duyệt», không phải lịch của mình.
/// </summary>
public class ScheduleNotifyLinkTests
{
    public class Sent : DispatchProxy
    {
        public readonly List<(string Title, string? Url)> Items = [];

        protected override object? Invoke(MethodInfo? m, object?[]? args)
        {
            if (m?.Name is nameof(ISystemNotificationService.CreateAndSendAsync) or nameof(ISystemNotificationService.CreateAndSendToUsersAsync))
                Items.Add(((string)args![2]!, args[4] as string));
            return Task.CompletedTask;
        }
    }

    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    readonly NotifyTestStore _s = new();
    readonly ISystemNotificationService _notify = DispatchProxy.Create<ISystemNotificationService, Sent>();
    readonly DateTime _day = VnTimeHelper.NowVn().Date.AddDays(9);
    readonly NotifyTestStore.Staff _manager;
    readonly NotifyTestStore.Staff _staff;

    public ScheduleNotifyLinkTests()
    {
        _s.GrantDefaults("ScheduleApproval", "WorkSchedule", "Leave");
        _s.OwnedBy(_s.Account(Roles.Admin));
        var branch = _s.Branch("Trụ sở", headquarter: true);
        _manager = _s.Person(Roles.Manager, branch);
        _staff = _s.Person(Roles.Employee, branch, boss: _manager.Employee);
    }

    EfRepository<T> Repo<T>() where T : Entity<Guid> => new(_s.Db, NullLogger<EfRepository<T>>.Instance, new NoTenant());

    RequestApproverResolver Resolver => new(_s.Db, new DataScopeService(_s.Db));

    UserManager<ApplicationUser> Users => new(
        new UserStore<ApplicationUser, IdentityRole<Guid>, ZKTecoDbContext, Guid>(_s.Db),
        null!, null!, null!, null!, null!, null!, null!, NullLogger<UserManager<ApplicationUser>>.Instance);

    /// <summary>Tin vừa gửi (lấy xong thì xóa).</summary>
    (string Title, string? Url) Only()
    {
        _s.Db.ChangeTracker.Clear();
        var items = ((Sent)(object)_notify).Items;
        var one = Assert.Single(items);
        items.Clear();
        return one;
    }

    Guid Shift()
    {
        var shift = new ShiftTemplate
        {
            Id = Guid.NewGuid(), StoreId = _s.Id, Name = "Ca Sáng", ManagerId = _manager.Employee, IsActive = true,
            StartTime = new TimeSpan(7, 0, 0), EndTime = new TimeSpan(11, 0, 0),
        };
        _s.Db.Set<ShiftTemplate>().Add(shift);
        _s.Db.SaveChanges();
        _s.Db.ChangeTracker.Clear();
        return shift.Id;
    }

    [Theory]
    [InlineData(9, null, 9)]
    [InlineData(-3, null, -3)]
    [InlineData(4, 8, 4)]
    [InlineData(-2, 3, 0)]
    [InlineData(-8, -5, -5)]
    public void Tin_nhieu_ngay_mo_hom_nay_hoac_ngay_gan_nhat(int from, int? to, int opens)
    {
        var today = VnTimeHelper.NowVn().Date;
        Assert.Equal($"/workschedule?date={today.AddDays(opens):yyyy-MM-dd}",
            ScheduleNotifyText.Link(today.AddDays(from).AddHours(7), to is int t ? today.AddDays(t) : null));
    }

    [Fact]
    public async Task Quan_ly_xep_ca_tuan_sau_thi_tin_mo_dung_ngay_do()
    {
        var result = await new CreateWorkScheduleHandler(Repo<WorkSchedule>(), Repo<Employee>(), Repo<ShiftTemplate>(), _notify, null!,
                Repo<ShiftStaffingQuota>(), Repo<Leave>(), NullLogger<CreateWorkScheduleHandler>.Instance)
            .Handle(new CreateWorkScheduleCommand(_s.Id, _staff.Employee, Shift(), _day, null, null, false, null), default);

        Assert.True(result.IsSuccess, result.Message);
        Assert.Equal(($"Lịch mới ngày {_day:dd/MM}", $"/workschedule?date={_day:yyyy-MM-dd}"), Only());
    }

    [Theory]
    [InlineData(true, "đã duyệt")]
    [InlineData(false, "bị từ chối")]
    public async Task Dang_ky_lich_tin_nho_duyet_khong_kem_ngay_tin_ket_qua_thi_co(bool approve, string outcome)
    {
        var made = await new CreateScheduleRegistrationHandler(Repo<ScheduleRegistration>(), Repo<ScheduleApprovalRecord>(),
                Repo<AppSettings>(), Repo<Employee>(), Resolver, _notify, Repo<WorkSchedule>(), Repo<ShiftTemplate>(), Repo<Leave>(),
                NullLogger<CreateScheduleRegistrationHandler>.Instance)
            .Handle(new CreateScheduleRegistrationCommand(_s.Id, _staff.User, _day, Shift(), false, null), default);
        Assert.True(made.IsSuccess, made.Message);
        Assert.Equal(("Cần duyệt đăng ký lịch", null), Only());

        var done = await new ApproveScheduleRegistrationHandler(Repo<ScheduleRegistration>(), Repo<ScheduleApprovalRecord>(),
                Repo<WorkSchedule>(), Repo<ShiftStaffingQuota>(), Repo<Employee>(), Users, _notify, Resolver, Repo<ShiftTemplate>(), null!, Repo<Leave>(),
                NullLogger<ApproveScheduleRegistrationHandler>.Instance)
            .Handle(new ApproveScheduleRegistrationCommand(_s.Id, made.Data!.Id, _manager.User, approve, approve ? null : "Đủ người"), default);
        Assert.True(done.IsSuccess, done.Message);
        Assert.Equal(($"Đăng ký lịch {_day:dd/MM} {outcome}", $"/workschedule?date={_day:yyyy-MM-dd}"), Only());
    }

    [Fact]
    public async Task Don_nghi_bi_tu_choi_thi_tin_mo_ngay_xin_nghi()
    {
        var leave = new Leave
        {
            Id = Guid.NewGuid(), StoreId = _s.Id, EmployeeId = _staff.Employee, EmployeeUserId = _staff.User,
            StartDate = _day, EndDate = _day.AddDays(2), Status = LeaveStatus.Pending, Reason = "Việc nhà",
        };
        _s.Db.Leaves.Add(leave);
        await _s.Db.SaveChangesAsync();
        _s.Db.ChangeTracker.Clear();

        var result = await new RejectLeaveHandler(Repo<Leave>(), Repo<LeaveApprovalRecord>(), Users, _notify, NullLogger<RejectLeaveHandler>.Instance)
            .Handle(new RejectLeaveCommand(_s.Id, leave.Id, _manager.User, "Đủ người"), default);

        Assert.True(result.IsSuccess, result.Message);
        Assert.Equal(("Đơn nghỉ phép bị từ chối", $"/leaves?date={_day:yyyy-MM-dd}"), Only());
    }
}
