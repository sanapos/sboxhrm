using System.Reflection;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Xunit;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Api.Middlewares;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests;

/// <summary>Việc của chi nhánh nào báo người trông chi nhánh đó và có quyền xem việc đó.</summary>
public class NotifyRecipientsTests
{
    static readonly NotifyRecipients.Need SeeOrders = new("PosSaleOrders");

    static void Same(IEnumerable<Guid> expected, IEnumerable<Guid> actual) =>
        Assert.Equal(expected.OrderBy(x => x), actual.OrderBy(x => x));

    [Fact]
    public void Vai_tro_thay_moi_chi_nhanh_giong_bo_loc_chi_nhanh() =>
        Assert.Equal(BranchContextMiddleware.AllBranchRoles.OrderBy(r => r), NotifyRecipients.AllBranchRoles.OrderBy(r => r));

    [Fact]
    public async Task Viec_cua_chi_nhanh_nao_bao_quan_ly_chi_nhanh_do()
    {
        var s = new NotifyTestStore();
        s.GrantDefaults("PosSaleOrders");
        var a = s.Branch("A", headquarter: true);
        var b = s.Branch("B");
        var owner = s.Account(Roles.Admin);
        s.OwnedBy(owner);
        var director = s.Account(Roles.Director);
        var managerA = s.Person(Roles.Manager, a);
        var managerB = s.Person(Roles.Manager, b);
        s.Person(Roles.DepartmentHead, a); // không có quyền xem đơn bán → không thấy số tiền
        s.Person(Roles.Cashier, a);

        Task<List<Guid>> Pick(Guid? branch, Guid? exclude = null) =>
            NotifyRecipients.PickAsync(s.Db, s.Id, branch, NotifyRecipients.ManagerRoles, SeeOrders, exclude: exclude);

        Same([owner, director, managerA.User], await Pick(a));
        Same([owner, director, managerB.User], await Pick(b));
        Same([owner, director, managerA.User], await Pick(null)); // việc chưa gắn chi nhánh = trụ sở
        Same([owner, director], await Pick(b, exclude: managerB.User));
    }

    /// <summary>Hai phòng cùng chi nhánh, mỗi phòng một trưởng phòng; nhân viên thuộc Bếp, quản lý trực tiếp là «boss».</summary>
    static (NotifyTestStore S, Guid Owner, NotifyTestStore.Staff Head, NotifyTestStore.Staff OtherHead, NotifyTestStore.Staff Boss,
        NotifyTestStore.Staff OtherBoss, NotifyTestStore.Staff Cook) TwoDepartments()
    {
        var s = new NotifyTestStore();
        var owner = s.Account(Roles.Admin);
        s.OwnedBy(owner);
        var head = s.Person(Roles.DepartmentHead);
        var otherHead = s.Person(Roles.DepartmentHead);
        var kitchen = s.Department("Bếp", head: head.Employee);
        s.Department("Bán hàng", head: otherHead.Employee);
        var boss = s.Person(Roles.Manager);
        var otherBoss = s.Person(Roles.Manager);
        return (s, owner, head, otherHead, boss, otherBoss, s.Person(Roles.Employee, boss: boss.Employee, department: kitchen));
    }

    [Fact]
    public async Task Khieu_nai_phieu_luong_chi_bao_cap_tren_cua_nguoi_do()
    {
        var (s, owner, head, _, boss, otherBoss, cook) = TwoDepartments();
        s.GrantDefaults("Payroll");
        var director = s.Account(Roles.Director);
        var accountant = s.Account(Roles.Accountant);
        var slip = new Payslip { Id = Guid.NewGuid(), StoreId = s.Id, EmployeeId = cook.Employee, EmployeeUserId = cook.User };
        Task<List<Guid>> To() => PayslipFeedbackHelper.RecipientsAsync(s.Db, s.Id, slip, cook.User);

        Same([owner, director, accountant, head.User, boss.User], await To());

        // Người quản lý ghi ở tài khoản cũng xem được phiếu lương của người đó.
        s.Db.Users.AsTracking().Single(u => u.Id == cook.User).ManagerId = otherBoss.User;
        await s.Db.SaveChangesAsync();
        Same([owner, director, accountant, head.User, boss.User, otherBoss.User], await To());
    }

    [Fact]
    public async Task Phieu_phat_khong_bao_truong_phong_khac()
    {
        var (s, owner, head, otherHead, boss, otherBoss, cook) = TwoDepartments();
        // Chủ cấp thêm quyền tạo phiếu cho trưởng phòng (mặc định chỉ xem).
        s.Grant(nameof(Roles.DepartmentHead), "BonusPenalty", create: true);
        s.Grant(nameof(Roles.Manager), "BonusPenalty", create: true);
        var service = DispatchProxy.Create<ISystemNotificationService, TaskNotifyTests.Inbox>();
        var inbox = (TaskNotifyTests.Inbox)(object)service;

        async Task<List<Guid>> To(PaymentTransaction tx)
        {
            inbox.Sent.Clear();
            await PaymentTransactionNotificationHelper.NotifyCreatedAsync(s.Db, service, tx, owner, s.Id);
            return inbox.Sent[^1].To;
        }
        PaymentTransaction Penalty(Guid? employee, Guid? user) => new()
        {
            Id = Guid.NewGuid(), EmployeeId = employee, EmployeeUserId = user, Type = "Penalty", Amount = 200_000,
        };

        Same([head.User, boss.User, otherBoss.User], await To(Penalty(cook.Employee, cook.User)));
        Same([head.User, boss.User, otherBoss.User], await To(Penalty(null, cook.User))); // phiếu cũ chỉ ghi tài khoản
        // Người chưa có tài khoản, chưa xếp phòng: quản lý vẫn nhận, trưởng phòng nào cũng không.
        Same([boss.User, otherBoss.User], await To(Penalty(s.Profile(null), null)));
        Assert.DoesNotContain(otherHead.User, inbox.Sent.SelectMany(x => x.To));
    }

    [Fact]
    public async Task Quan_ly_chi_nhanh_cha_va_nguoi_duoc_phan_quyen_chi_nhanh()
    {
        var s = new NotifyTestStore();
        s.Branch("Trụ sở", headquarter: true);
        var region = s.Branch("Miền Nam");
        var child = s.Branch("Quận 1", parent: region);
        var regional = s.Person(Roles.Manager, region);
        var unassigned = s.Account(Roles.Manager); // chưa gán chi nhánh nào = trụ sở
        var everywhere = s.Account(Roles.Manager);
        var onlyRegion = s.Account(Roles.Manager);
        var withChildren = s.Account(Roles.Manager);
        var recorded = s.Person(Roles.Manager); // ghi là quản lý của chi nhánh con
        s.ManagedBy(child, recorded.Employee);
        s.Db.BranchPermissions.AddRange(
            new BranchPermission { Id = Guid.NewGuid(), StoreId = s.Id, UserId = everywhere, BranchId = null, IsActive = true },
            new BranchPermission { Id = Guid.NewGuid(), StoreId = s.Id, UserId = onlyRegion, BranchId = region, IncludeChildren = false, IsActive = true },
            new BranchPermission { Id = Guid.NewGuid(), StoreId = s.Id, UserId = withChildren, BranchId = region, IncludeChildren = true, IsActive = true });
        await s.Db.SaveChangesAsync();

        Task<List<Guid>> Pick(Guid? branch) => NotifyRecipients.PickAsync(s.Db, s.Id, branch, [nameof(Roles.Manager)]);

        Same([regional.User, everywhere, withChildren, recorded.User], await Pick(child));
        Same([regional.User, everywhere, onlyRegion, withChildren], await Pick(region));
        Same([unassigned, everywhere], await Pick(null));
    }

    [Fact]
    public async Task Cua_hang_khong_dung_chi_nhanh_thi_khong_loc()
    {
        var s = new NotifyTestStore();
        var a = s.Person(Roles.Manager);
        var b = s.Account(Roles.Manager);
        Same([a.User, b], await NotifyRecipients.PickAsync(s.Db, s.Id, Guid.NewGuid(), [nameof(Roles.Manager)]));
    }

    [Fact]
    public async Task Tai_khoan_khoa_khong_nhan_va_chu_dang_dung_cua_hang_khac()
    {
        var s = new NotifyTestStore();
        s.Account(Roles.Manager, active: false);
        var owner = s.Account(Roles.Admin, store: Guid.NewGuid());
        s.OwnedBy(owner);

        Assert.Empty(await NotifyRecipients.PickAsync(s.Db, s.Id, null, NotifyRecipients.ManagerRoles));
        Same([owner], await NotifyRecipients.PickAsync(s.Db, s.Id, null, NotifyRecipients.ManagerRoles, ownerAnywhere: true));
        s.Lock(owner);
        Assert.Empty(await NotifyRecipients.PickAsync(s.Db, s.Id, null, NotifyRecipients.ManagerRoles, ownerAnywhere: true));
    }

    [Fact]
    public async Task Chi_chu_moi_la_chu()
    {
        var s = new NotifyTestStore();
        var director = s.Account(Roles.Director);
        var named = s.Account(Roles.Manager);
        s.OwnedBy(named);
        Assert.True(await NotifyRecipients.IsOwnerAsync(s.Db, s.Id, Guid.NewGuid(), nameof(Roles.Admin)));
        Assert.True(await NotifyRecipients.IsOwnerAsync(s.Db, s.Id, named, nameof(Roles.Manager)));
        Assert.False(await NotifyRecipients.IsOwnerAsync(s.Db, s.Id, director, nameof(Roles.Director)));
    }

    [Fact]
    public async Task Ten_chi_nhanh_chi_ghi_khi_co_tu_hai_chi_nhanh()
    {
        var s = new NotifyTestStore();
        Assert.Null(await NotifyRecipients.BranchLabelAsync(s.Db, s.Id, null));
        s.Branch("Trụ sở", headquarter: true);
        Assert.Null(await NotifyRecipients.BranchLabelAsync(s.Db, s.Id, null));
        var b = s.Branch("Chi nhánh 2");
        Assert.Equal("Chi nhánh 2", await NotifyRecipients.BranchLabelAsync(s.Db, s.Id, b));
        Assert.Equal("Trụ sở", await NotifyRecipients.BranchLabelAsync(s.Db, s.Id, null));
    }

    /// <summary>
    /// Lọc quyền một lần cho cả danh sách phải khớp dịch vụ phân quyền từng người. Người duyệt đơn phải khớp đúng (thiếu thì đơn
    /// dồn về chủ); còn lại được chặt hơn, không bao giờ được rộng hơn (báo cho người bấm vào không mở được).
    /// </summary>
    [Fact]
    public async Task Loc_quyen_khop_dich_vu_phan_quyen()
    {
        var exact = new NotifyRecipients.Need[]
        {
            new("AdvanceRequests", ModulePermissionAction.Approve), new("Leave", ModulePermissionAction.Approve),
            new("Overtime", ModulePermissionAction.Approve), new("BusinessTripExpense", ModulePermissionAction.Approve),
            new("AttendanceApproval", ModulePermissionAction.Approve, ["AttendanceCorrection"]),
            new("AttendanceApproval", ModulePermissionAction.Approve, ["MobileAttendanceApproval"]),
            new("ScheduleApproval", ModulePermissionAction.Approve, ["WorkSchedule"]),
            new("ShiftSwap", ModulePermissionAction.Approve, ["ScheduleApproval"]),
            new("CashTransaction"), new("PosSaleOrders"), new("PosCashierShift"), new("PosPurchaseReceipts"), new("PosQuotes"),
            new("PosBooking", Or: ["PosSell"]), new("PosQrOrder", Or: ["PosSell", "PosKds"]), new("PosSell", ModulePermissionAction.Approve),
            new("Feedback"), new("Payroll"), new("Communication", ModulePermissionAction.Approve), new("Communication", ModulePermissionAction.Edit),
        };
        var stricter = new NotifyRecipients.Need[]
        {
            new("PosProducts"), new("Attendance"), new("Employee"), new("Department"), new("Device"), new("SalarySettings"),
            new("BonusPenalty", ModulePermissionAction.Create, ["Transaction"]),
        };
        var modules = exact.Concat(stricter).SelectMany(n => new[] { n.Module }.Concat(n.Or ?? []))
            .Concat(["BankAccount", "MobileAttendance", "MobileDeviceRegistration", "ShiftSetup", "Shift", "AttendanceSummary", "SettingsHub"])
            .Distinct().ToArray();
        Roles[] roles = [Roles.Director, Roles.Manager, Roles.DepartmentHead, Roles.Accountant, Roles.Cashier, Roles.Waiter];
        var random = new Random(20261227);
        bool Coin(int percent) => random.Next(100) < percent;

        for (var round = 0; round < 12; round++)
        {
            var s = new NotifyTestStore();
            var people = new List<(Guid Id, string Role)> { (s.Account(Roles.Admin), nameof(Roles.Admin)) };
            foreach (var role in roles)
            {
                // Một nửa có chức danh riêng; «Đã xóa» không còn bảng quyền → dùng lại quyền của vai trò.
                people.Add((s.Account(role, title: Coin(50) ? Coin(50) ? "Trưởng ca" : "Đã xóa" : null), role.ToString()));
                people.Add((s.Account(role), role.ToString()));
            }
            foreach (var module in modules)
            {
                foreach (var key in roles.Select(r => r.ToString()).Append("Trưởng ca"))
                {
                    if (Coin(45)) s.Grant(key, module, Coin(40), Coin(40), Coin(40), Coin(40), active: !Coin(10));
                    if (Coin(20)) s.Grant(key, module, Coin(50), Coin(50), Coin(50), Coin(50), common: true);
                }
                if (Coin(25))
                    s.Db.DepartmentPermissions.Add(new DepartmentPermission
                    {
                        Id = Guid.NewGuid(), StoreId = Coin(70) ? s.Id : null, UserId = people[random.Next(people.Count)].Id,
                        PermissionId = s.ModuleId(module), CanView = Coin(50), CanApprove = Coin(50), CanCreate = Coin(50), CanEdit = Coin(50),
                        IsActive = !Coin(10),
                    });
            }
            await s.Db.SaveChangesAsync();
            var everyone = await NotifyRecipients.PeopleAsync(s.Db, s.Id);
            Assert.Equal(people.Count, everyone.Count);

            foreach (var need in exact.Concat(stricter))
            {
                var picked = (await NotifyRecipients.WithPermissionAsync(s.Db, s.Id, everyone, need)).Select(p => p.Id).ToHashSet();
                foreach (var (id, role) in people)
                {
                    var service = new ModulePermissionService(s.Db, new MemoryCache(new MemoryCacheOptions()));
                    var allowed = false;
                    foreach (var module in new[] { need.Module }.Concat(need.Or ?? []))
                        allowed |= await service.HasPermissionAsync(id, role, s.Id, module, need.Action);
                    if (exact.Contains(need)) Assert.True(allowed == picked.Contains(id), $"{need} · {role} · vòng {round}");
                    else Assert.True(allowed || !picked.Contains(id), $"{need} · {role} · vòng {round}: rộng hơn quyền thật");
                }
            }
        }
    }
}
