using System.Reflection;
using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.Identity.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Application.Commands.Leaves.CancelLeave;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests;

/// <summary>Hủy đơn nghỉ: mọi người đang chờ duyệt đều được báo «không cần duyệt nữa», không chỉ quản lý trực tiếp.</summary>
public class LeaveCancelNotifyTests
{
    public class Sent : DispatchProxy
    {
        public readonly List<(List<Guid> To, string Message)> Items = [];

        protected override object? Invoke(MethodInfo? m, object?[]? args)
        {
            if (m?.Name == nameof(ISystemNotificationService.CreateAndSendToUsersAsync))
                Items.Add((((IEnumerable<Guid>)args![0]!).ToList(), (string)args[3]!));
            else if (m?.Name == nameof(ISystemNotificationService.CreateAndSendAsync))
                Items.Add((args![0] is Guid id ? [id] : [], (string)args[3]!));
            return Task.CompletedTask;
        }
    }

    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    readonly NotifyTestStore _s = new();
    readonly Guid _owner;
    readonly Guid _branchB;

    public LeaveCancelNotifyTests()
    {
        _s.GrantDefaults("Leave");
        _owner = _s.Account(Roles.Admin);
        _s.OwnedBy(_owner);
        _s.Branch("Trụ sở", headquarter: true);
        _branchB = _s.Branch("Chi nhánh B");
    }

    EfRepository<T> Repo<T>() where T : Domain.Entities.Base.Entity<Guid> => new(_s.Db, NullLogger<EfRepository<T>>.Instance, new NoTenant());

    async Task<List<(List<Guid> To, string Message)>> CancelAsync(NotifyTestStore.Staff staff, Guid by, bool isManager = false)
    {
        var leave = new Leave
        {
            Id = Guid.NewGuid(), StoreId = _s.Id, EmployeeId = staff.Employee, EmployeeUserId = staff.User,
            StartDate = new DateTime(2027, 1, 5), EndDate = new DateTime(2027, 1, 5), Status = LeaveStatus.Pending, Reason = "Việc nhà",
        };
        _s.Db.Leaves.Add(leave);
        await _s.Db.SaveChangesAsync();
        _s.Db.ChangeTracker.Clear();

        var notifications = DispatchProxy.Create<ISystemNotificationService, Sent>();
        var users = new UserManager<ApplicationUser>(
            new UserStore<ApplicationUser, IdentityRole<Guid>, ZKTecoDbContext, Guid>(_s.Db),
            null!, null!, null!, null!, null!, null!, null!, NullLogger<UserManager<ApplicationUser>>.Instance);
        var handler = new CancelLeaveHandler(Repo<Leave>(), Repo<LeaveApprovalRecord>(), notifications, users,
            new RequestApproverResolver(_s.Db, new DataScopeService(_s.Db)), NullLogger<CancelLeaveHandler>.Instance);

        var result = await handler.Handle(new CancelLeaveCommand(_s.Id, leave.Id, by, isManager), default);
        Assert.True(result.IsSuccess, result.Message);
        return ((Sent)(object)notifications).Items;
    }

    [Fact]
    public async Task Chua_khai_quan_ly_thi_bao_quan_ly_chi_nhanh_va_chu()
    {
        var manager = _s.Person(Roles.Manager, _branchB);
        _s.Person(Roles.Manager, _s.Branch("Chi nhánh C"));
        var staff = _s.Person(Roles.Employee, _branchB);

        var sent = Assert.Single(await CancelAsync(staff, by: staff.User));

        Assert.Equal(new[] { manager.User, _owner }.OrderBy(x => x), sent.To.OrderBy(x => x));
        Assert.Contains("Không cần duyệt nữa", sent.Message);
    }

    [Fact]
    public async Task Nguoi_vua_huy_ho_khong_tu_nhan_con_nhan_vien_thi_co()
    {
        var manager = _s.Person(Roles.Manager, _branchB);
        var staff = _s.Person(Roles.Employee, _branchB, boss: manager.Employee);

        var sent = await CancelAsync(staff, by: manager.User, isManager: true);

        Assert.Equal([_owner], sent[0].To);
        Assert.Equal([staff.User], sent[1].To);
    }
}
