using System.Security.Claims;
using System.Text.Encodings.Web;
using System.Text.Json;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Api.Services.EInvoice;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Chốt 27/12/2026: Trưởng phòng chỉ xem nhân viên phòng mình — ở mọi danh sách và báo cáo nhân sự, không riêng màn Nhân viên.
/// </summary>
[Collection("pos-pg")]
public class DepartmentHeadScopePgTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static readonly JsonSerializerOptions Raw = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    internal static T As<T>(T controller, ZKTecoDbContext db, Guid store, Guid user, string role, IBranchContext? branch = null) where T : ControllerBase
    {
        var services = new ServiceCollection();
        services.AddSingleton<IDataScopeService>(new DataScopeService(db));
        services.AddSingleton<IModulePermissionService>(new ModulePermissionService(db, new MemoryCache(new MemoryCacheOptions())));
        services.AddSingleton(db);
        if (branch != null) services.AddSingleton(branch);
        controller.ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                RequestServices = ServiceCollectionContainerBuilderExtensions.BuildServiceProvider(services),
                User = new ClaimsPrincipal(new ClaimsIdentity(
                [
                    new Claim(ClaimTypeNames.StoreId, store.ToString()),
                    new Claim("id", user.ToString()),
                    new Claim(ClaimTypes.Role, role),
                ], "test")),
            },
        };
        return controller;
    }

    /// <summary>Tài khoản thứ hai của cửa hàng — làm người quản lý trực tiếp, để không ai tình cờ thành cấp dưới của người xem.</summary>
    async Task<Guid> OtherUserAsync(Guid store)
    {
        var id = Guid.NewGuid();
        var name = "u" + id.ToString("N")[..10];
        await using var db = Fx.NewDb();
        db.Users.Add(new ApplicationUser { Id = id, StoreId = store, UserName = name, Email = name + "@t.vn", FirstName = "Chu", LastName = "" });
        await db.SaveChangesAsync();
        return id;
    }

    [Fact]
    public async Task Truong_phong_khong_thay_nguoi_phong_khac_o_moi_bao_cao()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        Guid head;
        await using (var db = Fx.NewDb()) head = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
        var chu = await OtherUserAsync(store);
        var today = DateTime.UtcNow.AddHours(7).Date;
        var deptA = new Department { Id = Guid.NewGuid(), StoreId = store, Name = "Bếp", Code = "A", IsActive = true };
        var deptB = new Department { Id = Guid.NewGuid(), StoreId = store, Name = "Bàn", Code = "B", IsActive = true };
        Employee Emp(string code, string first, Department dept, Guid? user = null) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, ApplicationUserId = user, ManagerId = chu, DepartmentId = dept.Id, Department = dept.Name, FirstName = first, LastName = "",
            EmployeeCode = code, CompanyEmail = code + "@t.vn", WorkStatus = EmployeeWorkStatus.Active, IsActive = true,
        };
        var truong = Emp("TP", "Truong", deptA, head);
        var an = Emp("NV1", "AnTrong", deptA);
        var binh = Emp("NV2", "BinhNgoai", deptB);
        PenaltyTicket P(Employee e) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, EmployeeId = e.Id, TicketCode = "PP-" + e.EmployeeCode, Amount = 50000,
            ViolationDate = today, Status = PenaltyTicketStatus.Approved, IsActive = true,
        };
        await using (var db = Fx.NewDb())
        {
            db.AddRange(deptA, deptB);
            await db.SaveChangesAsync();
            db.AddRange(truong, an, binh);
            await db.SaveChangesAsync();
            await db.Departments.Where(d => d.Id == deptA.Id).ExecuteUpdateAsync(s => s.SetProperty(d => d.ManagerId, truong.Id));
            db.AddRange(P(an), P(binh));
            await db.SaveChangesAsync();
        }

        Task<Dictionary<string, string>> CallAsync(string role) => ReportsAsync(store, head, role, today);

        // Trưởng phòng: có người phòng mình, tuyệt đối không có người phòng khác.
        foreach (var (name, json) in await CallAsync("DepartmentHead"))
        {
            Assert.True(json.Contains("AnTrong"), $"{name}: thiếu người phòng mình — {json[..Math.Min(300, json.Length)]}");
            Assert.False(json.Contains("BinhNgoai") || json.Contains(binh.Id.ToString()), $"{name}: lộ người phòng khác");
        }
        // Vai trò khác giữ nguyên: Kế toán vẫn thấy cả hai.
        foreach (var (name, json) in await CallAsync("Accountant"))
            Assert.True(json.Contains("AnTrong") && json.Contains("BinhNgoai"), $"{name}: kế toán phải thấy cả cửa hàng");
    }

    /// <summary>
    /// Quản lý chi nhánh: cùng luật màn Nhân viên. Trước đây quản lý chi nhánh A đọc được phiếu phạt, chuyên cần, phép,
    /// vị trí của nhân viên chi nhánh B.
    /// </summary>
    [Fact]
    public async Task Quan_ly_chi_nhanh_khong_thay_nguoi_chi_nhanh_khac_o_moi_bao_cao()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var chu = await OtherUserAsync(store);
        var today = DateTime.UtcNow.AddHours(7).Date;
        Guid quanLy, hq = Guid.NewGuid(), a = Guid.NewGuid(), b = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            quanLy = await db.Users.Where(u => u.StoreId == store && u.Id != chu).Select(u => u.Id).FirstAsync();
            Branch Br(Guid id, string code, bool chinh = false) => new() { Id = id, StoreId = store, Code = code, Name = code, IsHeadquarter = chinh, IsActive = true };
            db.AddRange(Br(hq, "HQ", true), Br(a, "CNA"), Br(b, "CNB"));
            await db.SaveChangesAsync();
            Employee Emp(string code, string first, Guid branch, Guid? user = null) => new()
            {
                Id = Guid.NewGuid(), StoreId = store, BranchId = branch, ApplicationUserId = user, ManagerId = chu, FirstName = first, LastName = "",
                EmployeeCode = code, CompanyEmail = code + "@t.vn", WorkStatus = EmployeeWorkStatus.Active, IsActive = true,
            };
            Employee ql = Emp("QL", "QuanLy", a, quanLy), an = Emp("NV1", "AnTrong", a), binh = Emp("NV2", "BinhNgoai", b);
            db.AddRange(ql, an, binh);
            await db.SaveChangesAsync();
            foreach (var e in new[] { an, binh })
                db.Add(new PenaltyTicket
                {
                    Id = Guid.NewGuid(), StoreId = store, EmployeeId = e.Id, TicketCode = "PP-" + e.EmployeeCode, Amount = 50000,
                    ViolationDate = today, Status = PenaltyTicketStatus.Approved, IsActive = true,
                });
            await db.SaveChangesAsync();
        }
        BranchContext Ctx(HashSet<Guid>? allowed) => new() { StoreUsesBranches = true, HeadquarterBranchId = hq, AllowedBranchIds = allowed };

        foreach (var (name, json) in await ReportsAsync(store, quanLy, "Manager", today, Ctx([a])))
        {
            Assert.True(json.Contains("AnTrong"), $"{name}: thiếu người chi nhánh mình — {json[..Math.Min(300, json.Length)]}");
            Assert.False(json.Contains("BinhNgoai"), $"{name}: lộ người chi nhánh khác");
        }
        // Chủ, và quản lý được giao cả hai chi nhánh: vẫn thấy đủ.
        foreach (var (role, ctx) in new[] { ("Admin", Ctx(null)), ("Manager", Ctx([a, b])) })
            foreach (var (name, json) in await ReportsAsync(store, quanLy, role, today, ctx))
                Assert.True(json.Contains("AnTrong") && json.Contains("BinhNgoai"), $"{role} · {name}: phải thấy cả hai chi nhánh");
    }

    /// <summary>Gọi các báo cáo nhân sự dưới một vai trò, trả nội dung từng báo cáo.</summary>
    async Task<Dictionary<string, string>> ReportsAsync(Guid store, Guid user, string role, DateTime today, IBranchContext? branch = null)
    {
        await using var db = Fx.NewDb();
        var from = today.AddDays(-1);
        var to = today.AddDays(1);
        C Get<C>(C c) where C : ControllerBase => As(c, db, store, user, role, branch);
        var att = Get(new AttendanceAnalyticsController(db, NullLogger<AttendanceAnalyticsController>.Instance));
        var fin = Get(new FinanceAnalyticsController(db, NullLogger<FinanceAnalyticsController>.Instance));
        var hr = Get(new HrFinanceController(db, null!, null!, NullLogger<HrFinanceController>.Instance));
        var pen = Get(new PenaltyTicketsController(db, null!, null!));
        var map = Get(new StaffMapController(db, new MemoryCache(new MemoryCacheOptions())));
        static string J(object? r) => JsonSerializer.Serialize(r switch
        {
            ObjectResult o => o.Value,
            Microsoft.AspNetCore.Mvc.Infrastructure.IConvertToActionResult c => (c.Convert() as ObjectResult)?.Value,
            _ => r,
        }, Raw);
        return new()
        {
            ["phiếu phạt"] = J(await pen.GetPenaltyTickets(pageSize: 100, includeManual: true)),
            ["tổng hợp phạt"] = J(await fin.GetPenaltySummary(from: from, to: to)),
            ["tổng quan tiền"] = J(await hr.Summary(today.Year, today.Month)),
            ["chi tiết phạt"] = J(await hr.DrillSummary("penalty", today.Year, today.Month)),
            ["cộng trừ lương"] = J(await hr.PayrollAdjustments(from, to)),
            ["chuyên cần"] = J(await att.GetCompliance()),
            ["vắng"] = J(await att.GetAbsence()),
            ["ngày phép"] = J(await Get(new LeaveShiftReportsController(db, NullLogger<LeaveShiftReportsController>.Instance)).GetLeaveBalance()),
            ["bản đồ"] = J(await map.GetLive(default)),
            ["máy chưa đăng ký"] = J(await Get(new MobileDeviceHubController(db, null!)).Unregistered()),
        };
    }

    [Fact]
    public async Task Tong_quan_khong_lo_phan_anh_gui_rieng_cho_chu()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        Guid user;
        await using (var db = Fx.NewDb()) user = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
        var quanLy = await OtherUserAsync(store);
        Employee Emp(string code, Guid? u = null) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, ManagerId = quanLy, ApplicationUserId = u, FirstName = code, LastName = "", EmployeeCode = code, CompanyEmail = code + "@t.vn",
            WorkStatus = EmployeeWorkStatus.Active, IsActive = true,
        };
        var toi = Emp("TOI", user);
        var chu = Emp("CHU");
        var khac = Emp("KHAC");
        Feedback F(string title, Employee sender, Employee? to) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, Title = title, Content = "x", SenderEmployeeId = sender.Id, RecipientEmployeeId = to?.Id,
            Status = "Pending", IsActive = true, CreatedAt = DateTime.UtcNow,
        };
        await using (var db = Fx.NewDb())
        {
            db.AddRange(toi, chu, khac);
            await db.SaveChangesAsync();
            db.AddRange(F("RIENG_CHO_CHU", khac, chu), F("HOM_THU_CHUNG", khac, null), F("CUA_TOI", toi, chu));
            await db.SaveChangesAsync();
        }
        async Task<string> See(string role)
        {
            await using var db = Fx.NewDb();
            var r = await As(new OverviewController(db), db, store, user, role).Highlights(default);
            return JsonSerializer.Serialize(((ObjectResult)r.Result!).Value, Raw);
        }

        var nv = await See("Employee");
        Assert.DoesNotContain("RIENG_CHO_CHU", nv);
        Assert.DoesNotContain("HOM_THU_CHUNG", nv);
        // Quản lý chưa được cấp màn «Phản ánh» thì khối này trống; cấp rồi mới thấy hòm thư chung.
        Assert.DoesNotContain("HOM_THU_CHUNG", await See("Manager"));
        await using (var db = Fx.NewDb())
        {
            var quyen = await db.Permissions.FirstOrDefaultAsync(p => p.Module == "Feedback");
            if (quyen == null) db.Permissions.Add(quyen = new Permission { Id = Guid.NewGuid(), Module = "Feedback", ModuleDisplayName = "Phản ánh" });
            db.RolePermissions.Add(new RolePermission { Id = Guid.NewGuid(), StoreId = store, RoleName = "Manager", PermissionId = quyen.Id, CanView = true, IsActive = true });
            await db.SaveChangesAsync();
        }
        var ql = await See("Manager");
        Assert.DoesNotContain("RIENG_CHO_CHU", ql);
        Assert.Contains("HOM_THU_CHUNG", ql);
        Assert.Contains("RIENG_CHO_CHU", await See("Admin"));
    }

    /// <summary>Màn thiết lập gọi 2 API cùng lúc ở cửa hàng chưa có dòng nào: trước đây một cái trả 500 (trùng khóa).</summary>
    [Fact]
    public async Task Thiet_lap_hoa_don_dien_tu_mo_cung_luc_khong_loi()
    {
        if (NoDb) return;
        for (var round = 0; round < 5; round++)
        {
            var store = await Fx.NewStoreAsync();
            var ids = await Task.WhenAll(Enumerable.Range(0, 6).Select(async _ =>
            {
                await using var db = Fx.NewDb();
                return (await new PosEInvoiceService(db, null!, null!, null!, null!, NullLogger<PosEInvoiceService>.Instance)
                    .GetOrCreateSettingsAsync(store)).Id;
            }));
            Assert.Single(ids.Distinct());
        }
    }
}
