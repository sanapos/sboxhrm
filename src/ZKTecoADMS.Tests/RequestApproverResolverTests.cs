using Xunit;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Đơn từ tới đúng người duyệt: quản lý trực tiếp (bị khóa thì cấp trên) → trưởng phòng → quản lý chi nhánh → chủ cửa hàng.
/// </summary>
public class RequestApproverResolverTests
{
    readonly NotifyTestStore _s = new();
    readonly Guid _owner;

    public RequestApproverResolverTests()
    {
        _s.GrantDefaults("Leave", "AdvanceRequests");
        _owner = _s.Account(Roles.Admin);
        _s.OwnedBy(_owner);
    }

    RequestApproverResolver Resolver => new(_s.Db, new DataScopeService(_s.Db));

    Task<RequestRoute> Route(Guid employee, string module = "Leave", int levels = 1, Guid? account = null, bool fill = false) =>
        Resolver.RouteAsync(new RequestRouteQuery(_s.Id, employee, account, levels, [module], fill));

    static void Same(IEnumerable<Guid> expected, IEnumerable<Guid> actual) =>
        Assert.Equal(expected.OrderBy(x => x), actual.OrderBy(x => x));

    [Fact]
    public async Task Quan_ly_truc_tiep_duyet_va_chu_duoc_biet()
    {
        var boss = _s.Person(Roles.Manager);
        var staff = _s.Person(Roles.Employee, boss: boss.Employee);

        var route = await Route(staff.Employee);

        Assert.True(route.DirectManager);
        Assert.Equal(boss.User, Assert.Single(route.Steps).AssignedUserId);
        Assert.Equal([boss.User], route.First);
        Same([boss.User, _owner], route.Everyone);
        Assert.Equal([boss.User], route.Approvers); // việc nhiều, lặp hằng ngày: chủ không bị báo từng đơn
    }

    [Fact]
    public async Task Quan_ly_bi_khoa_thi_cap_tren_cua_nguoi_do_duyet()
    {
        var chief = _s.Person(Roles.Manager);
        var boss = _s.Person(Roles.Manager, boss: chief.Employee);
        var staff = _s.Person(Roles.Employee, boss: boss.Employee);
        _s.Lock(boss.User);

        var route = await Route(staff.Employee);

        Assert.Equal(chief.User, route.Steps[0].AssignedUserId);
        Assert.DoesNotContain(boss.User, route.Everyone);
    }

    [Fact]
    public async Task Khai_quan_ly_vong_tron_khong_treo()
    {
        var a = _s.Person(Roles.Employee);
        var b = _s.Person(Roles.Employee, boss: a.Employee);
        _s.Db.ChangeTracker.Clear();
        var employee = _s.Db.Employees.Single(e => e.Id == a.Employee);
        employee.DirectManagerEmployeeId = b.Employee;
        _s.Db.Employees.Update(employee);
        await _s.Db.SaveChangesAsync();
        _s.Db.ChangeTracker.Clear();

        var route = await Route(a.Employee);

        Assert.Equal(_owner, route.Steps[0].AssignedUserId); // nhân viên thường không duyệt được
    }

    [Fact]
    public async Task Chua_khai_quan_ly_thi_quan_ly_chi_nhanh_do_duyet()
    {
        var hq = _s.Branch("Trụ sở", headquarter: true);
        var b = _s.Branch("Chi nhánh 2");
        var managerHq = _s.Person(Roles.Manager, hq);
        var managerB = _s.Person(Roles.Manager, b);
        var staffB = _s.Person(Roles.Employee, b);
        var staffHq = _s.Person(Roles.Employee); // chưa gán chi nhánh = trụ sở

        var route = await Route(staffB.Employee);
        Assert.Equal(managerB.User, route.Steps[0].AssignedUserId);
        Same([managerB.User, _owner], route.Approvers); // chưa có quản lý trực tiếp: báo thêm chủ
        Assert.Equal(managerHq.User, (await Route(staffHq.Employee)).Steps[0].AssignedUserId);
    }

    [Fact]
    public async Task Nguoi_ghi_la_quan_ly_chi_nhanh_thang_va_khong_tu_duyet_don_minh()
    {
        _s.Branch("Trụ sở", headquarter: true);
        var b = _s.Branch("Chi nhánh 2");
        _s.Person(Roles.Manager, b);
        var recorded = _s.Person(Roles.Manager, b);
        _s.ManagedBy(b, recorded.Employee);
        var staff = _s.Person(Roles.Employee, b);

        Assert.Equal(recorded.User, (await Route(staff.Employee)).Steps[0].AssignedUserId);
        var own = await Route(recorded.Employee);
        Assert.Equal(_owner, own.Steps[0].AssignedUserId); // đơn của chính quản lý → chủ duyệt
        Assert.DoesNotContain(recorded.User, own.Everyone);
    }

    [Fact]
    public async Task Hai_quan_ly_cung_chi_nhanh_thi_ai_duyet_cung_duoc()
    {
        _s.Branch("Trụ sở", headquarter: true);
        var b = _s.Branch("Chi nhánh 2");
        var one = _s.Person(Roles.Manager, b);
        var two = _s.Person(Roles.Manager, b);
        var staff = _s.Person(Roles.Employee, b);

        var route = await Route(staff.Employee);

        Assert.Null(route.Steps[0].AssignedUserId);
        Assert.Equal("Quản lý Chi nhánh 2", route.Steps[0].AssignedUserName);
        Same([one.User, two.User], route.First);
    }

    [Fact]
    public async Task Khong_co_quan_ly_nao_thi_chu_duyet()
    {
        var staff = _s.Person(Roles.Employee);
        var route = await Route(staff.Employee, levels: 2);
        Assert.Equal([_owner, _owner], route.Steps.Select(s => s.AssignedUserId!.Value));
        Assert.Equal([_owner], route.Everyone);
        Assert.False(route.DirectManager);
    }

    [Fact]
    public async Task Truong_phong_khong_duyet_duoc_ung_luong_thi_chi_duoc_biet()
    {
        var head = _s.Person(Roles.DepartmentHead);
        var staff = _s.Person(Roles.Employee, department: _s.Department("Kho", head.Employee));

        var leave = await Route(staff.Employee);
        Assert.Equal(head.User, leave.Steps[0].AssignedUserId);
        var advance = await Route(staff.Employee, "AdvanceRequests");
        Assert.Equal(_owner, advance.Steps[0].AssignedUserId); // trước đây giao cho trưởng phòng → đơn kẹt
        Assert.Contains(head.User, advance.Upper);
    }

    [Fact]
    public async Task Don_hai_cap_truong_phong_lap_cap_con_thieu()
    {
        var head = _s.Person(Roles.DepartmentHead);
        var boss = _s.Person(Roles.Manager);
        var staff = _s.Person(Roles.Employee, boss: boss.Employee, department: _s.Department("Kho", head.Employee));

        Assert.Equal([boss.User, head.User], (await Route(staff.Employee, levels: 2, fill: true)).Steps.Select(s => s.AssignedUserId!.Value));
        Assert.Equal([boss.User, _owner], (await Route(staff.Employee, levels: 2)).Steps.Select(s => s.AssignedUserId!.Value));
    }

    [Fact]
    public async Task Don_tao_ho_theo_nhan_vien_khong_theo_nguoi_tao()
    {
        var boss = _s.Person(Roles.Manager);
        var noAccount = _s.Profile(user: null, boss: boss.Employee);

        // Quản lý tạo hộ nhân viên chưa có tài khoản: đơn mang tài khoản của quản lý, vẫn là đơn của nhân viên.
        var route = await Route(noAccount, account: boss.User);

        Assert.Equal(boss.User, route.Steps[0].AssignedUserId);
    }

    [Fact]
    public async Task Cap_tiep_theo_bi_khoa_hoac_khong_gan_ai_thi_bao_chu_va_giam_doc()
    {
        var director = _s.Account(Roles.Director);
        var boss = _s.Person(Roles.Manager);
        var staff = _s.Person(Roles.Employee, boss: boss.Employee);
        var query = new RequestRouteQuery(_s.Id, staff.Employee, staff.User, ApproveModules: ["Leave"]);

        Assert.Equal([boss.User], await Resolver.NextApproversAsync(boss.User, query));
        Same([_owner, director], await Resolver.NextApproversAsync(null, query));
        _s.Lock(boss.User);
        Same([_owner, director], await Resolver.NextApproversAsync(boss.User, query));
    }
}
