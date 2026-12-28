using System.Text.Encodings.Web;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Infrastructure;
using Microsoft.EntityFrameworkCore;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Filters;
using ZKTecoADMS.Application.DTOs.Tasks;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Quản lý bị giới hạn ở chi nhánh A từng thấy (và sửa, xóa được) việc của nhân viên chi nhánh B, lượt hủy món / trả hàng
/// của chi nhánh B, và lịch sử thao tác của chủ lẫn chi nhánh B. Chủ cửa hàng vẫn phải thấy đủ.
/// </summary>
[Collection("pos-pg")]
public class BranchManagerScopePgTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static readonly JsonSerializerOptions Raw = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    static string J(object? r) => JsonSerializer.Serialize(r switch
    {
        ObjectResult o => o.Value,
        IConvertToActionResult x => (x.Convert() as ObjectResult)?.Value,
        _ => r,
    }, Raw);

    sealed record World(Guid Store, Guid Manager, Guid Owner, Guid Hq, Guid A, Guid TaskA, Guid TaskB, Guid TaskMine, Guid EmpB);

    async Task<World> SeedAsync()
    {
        var store = await Fx.NewStoreAsync();
        Guid manager, owner = Guid.NewGuid(), hq = Guid.NewGuid(), a = Guid.NewGuid(), b = Guid.NewGuid(), binhUser = Guid.NewGuid();
        await using var db = Fx.NewDb();
        manager = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
        ApplicationUser User(Guid id, string ten) => new() { Id = id, StoreId = store, UserName = id.ToString("N")[..12], Email = id.ToString("N")[..12] + "@t.vn", FirstName = ten, LastName = "" };
        db.AddRange(User(owner, "Chu"), User(binhUser, "Binh"));
        Branch Br(Guid id, string code, bool chinh = false) => new() { Id = id, StoreId = store, Code = code, Name = code, IsHeadquarter = chinh, IsActive = true };
        db.AddRange(Br(hq, "HQ", true), Br(a, "CNA"), Br(b, "CNB"));
        await db.SaveChangesAsync();
        Employee Emp(string code, string ten, Guid branch, Guid? tk = null) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, BranchId = branch, ApplicationUserId = tk, ManagerId = owner, FirstName = ten, LastName = "",
            EmployeeCode = code, CompanyEmail = code + "@t.vn", WorkStatus = EmployeeWorkStatus.Active, IsActive = true,
        };
        Employee ql = Emp("QL", "QuanLy", a, manager), an = Emp("NV1", "AnTrong", a), binh = Emp("NV2", "BinhNgoai", b, binhUser);
        db.AddRange(ql, an, binh);
        await db.SaveChangesAsync();
        WorkTask Task(string ma, string ten, Guid giao, Guid? nhan) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, TaskCode = $"{ma}{Guid.NewGuid():N}"[..14], Title = ten, AssignedById = giao, AssigneeId = nhan,
            Status = WorkTaskStatus.InProgress, DueDate = DateTime.UtcNow.AddDays(2), CreatedAt = DateTime.UtcNow, IsActive = true,
        };
        WorkTask viecA = Task("VA", "ViecCuaAn", owner, an.Id), viecB = Task("VB", "ViecCuaBinh", owner, binh.Id),
            toiGiao = Task("VQ", "ToiGiaoBinh", manager, binh.Id), chuaGiao = Task("V0", "ViecChuaGiao", owner, null);
        db.AddRange(viecA, viecB, toiGiao, chuaGiao);

        PosSaleOrder Don(string so, Guid? cn) => new() { Id = Guid.NewGuid(), StoreId = store, BranchId = cn, OrderNo = so, Status = PosSaleOrderStatus.Cancelled, Total = 1000, SubTotal = 1000 };
        PosSaleOrder donA = Don("HD-A", a), donB = Don("HD-B", b);
        db.AddRange(donA, donB);
        await db.SaveChangesAsync();
        var khu = new PosServiceArea { Id = Guid.NewGuid(), StoreId = store, Name = "KhuB", IsActive = true };
        var khuB = new PosServiceResource { Id = Guid.NewGuid(), StoreId = store, AreaId = khu.Id, BranchId = b, Name = "BanB", Code = "BB", IsActive = true };
        db.AddRange(khu, khuB);
        await db.SaveChangesAsync();
        PosCancelReturnAudit Huy(string mon, Guid? don, Guid? ban) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, ActionType = "KitchenVoid", ProductName = mon, SaleOrderId = don, ServiceResourceId = ban,
            Amount = 1000, Qty = 1, OccurredAt = DateTime.UtcNow, Actor = "x@t.vn",
        };
        db.AddRange(Huy("MonA", donA.Id, null), Huy("MonB", donB.Id, null), Huy("MonBanB", null, khuB.Id), Huy("MonTruSo", null, null));

        AuditLog Nk(string viec, Guid? ai, string ten) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, UserId = ai, UserName = ten, Action = "Update", EntityType = "Task", EntityName = viec,
            Details = $"{{\"source\":\"{ActivityAuditFilter.Source}\",\"changes\":[]}}", Timestamp = DateTime.UtcNow,
        };
        db.AddRange(Nk("NkQuanLy", manager, "QuanLy"), Nk("NkBinh", binhUser, "BinhNgoai"), Nk("NkChu", owner, "Chu"), Nk("NkMay", null, ""));
        await db.SaveChangesAsync();
        return new World(store, manager, owner, hq, a, viecA.Id, viecB.Id, toiGiao.Id, binh.Id);
    }

    static BranchContext Ctx(World w, bool gioiHan) =>
        new() { StoreUsesBranches = true, HeadquarterBranchId = w.Hq, AllowedBranchIds = gioiHan ? [w.A] : null };

    static T As<T>(T c, Infrastructure.ZKTecoDbContext db, World w, bool chu) where T : ControllerBase =>
        DepartmentHeadScopePgTests.As(c, db, w.Store, chu ? w.Owner : w.Manager, chu ? "Admin" : "Manager", Ctx(w, !chu));

    [Fact]
    public async Task Khong_xem_quy_phep_nam_cua_nguoi_chi_nhanh_khac()
    {
        if (NoDb) return;
        var w = await SeedAsync();
        await using var db = Fx.NewDb();
        var kq = await As(new LeavesController(null!, null!, db), db, w, chu: false).GetAnnualLeaveBalance(w.EmpB);
        Assert.Equal(403, (kq.Result as ObjectResult)?.StatusCode);
    }

    [Fact]
    public async Task Cong_viec_chi_cua_nguoi_chi_nhanh_minh()
    {
        if (NoDb) return;
        var w = await SeedAsync();
        async Task<Dictionary<string, string>> CallAsync(bool chu)
        {
            await using var db = Fx.NewDb();
            var c = As(new TasksController(db, null!), db, w, chu);
            return new()
            {
                ["danh sách"] = J(await c.GetTasks()),
                ["bảng việc"] = J(await c.GetKanbanBoard()),
                ["dòng thời gian"] = J(await c.GetTimeline()),
            };
        }
        foreach (var (ten, json) in await CallAsync(chu: false))
        {
            Assert.True(json.Contains("ViecCuaAn"), $"{ten}: thiếu việc của chi nhánh A — {json[..Math.Min(400, json.Length)]}");
            Assert.False(json.Contains("ViecCuaBinh"), $"{ten}: lộ việc của chi nhánh B");
            // Việc chính mình giao cho người chi nhánh khác, việc chưa giao ai: vẫn thấy.
            Assert.True(json.Contains("ToiGiaoBinh"), $"{ten}: mất việc mình giao");
            Assert.True(json.Contains("ViecChuaGiao"), $"{ten}: mất việc chưa giao ai");
        }
        foreach (var (ten, json) in await CallAsync(chu: true))
            Assert.True(json.Contains("ViecCuaAn") && json.Contains("ViecCuaBinh"), $"{ten}: chủ phải thấy đủ");

        await using (var db = Fx.NewDb())
        {
            var c = As(new TasksController(db, null!), db, w, chu: false);
            var tk = Data(await c.GetStatistics());
            Assert.Equal(3, tk.TotalTasks);
            Assert.Equal(2, tk.ByAssignee.Sum(x => x.TotalTasks));
            // Mở, sửa, xóa thẳng bằng mã việc của chi nhánh B cũng không được.
            Assert.Contains("không có quyền", J(await c.GetTaskById(w.TaskB)));
            Assert.Contains("không có quyền", J(await c.GetComments(w.TaskB)));
            Assert.DoesNotContain("không có quyền", J(await c.GetComments(w.TaskA)));
            Assert.DoesNotContain("không có quyền", J(await c.GetComments(w.TaskMine)));
            Assert.Equal(1, Data(await c.BatchUpdateStatus(new BatchUpdateStatusDto { TaskIds = [w.TaskA, w.TaskB], Status = WorkTaskStatus.OnHold })));
            await c.DeleteTask(w.TaskB);
        }
        await using (var db = Fx.NewDb())
        {
            var b = await db.WorkTasks.AsNoTracking().IgnoreQueryFilters().FirstAsync(t => t.Id == w.TaskB);
            Assert.True(b.IsActive);
            Assert.Equal(WorkTaskStatus.InProgress, b.Status);
            Assert.Equal(WorkTaskStatus.OnHold, (await db.WorkTasks.AsNoTracking().FirstAsync(t => t.Id == w.TaskA)).Status);
        }
    }

    [Fact]
    public async Task Lich_su_huy_tra_va_thao_tac_chi_cua_chi_nhanh_minh()
    {
        if (NoDb) return;
        var w = await SeedAsync();
        async Task<(string Huy, string Nk, string Loc)> CallAsync(bool chu)
        {
            await using var db = Fx.NewDb();
            var sell = As(new PosSellIndustryController(db, null!, null!, null!), db, w, chu);
            var log = As(new ActivityLogsController(db), db, w, chu);
            return (J(await sell.ListCancelReturnAudits()), J(await log.List(null, null, null, null, null, null)), J(await log.Filters(null, null, default)));
        }
        var ql = await CallAsync(chu: false);
        Assert.Contains("MonA", ql.Huy);
        foreach (var mon in new[] { "MonB", "MonBanB", "MonTruSo" }) Assert.DoesNotContain(mon, ql.Huy);
        Assert.Contains("NkQuanLy", ql.Nk);
        foreach (var nk in new[] { "NkBinh", "NkChu", "NkMay" }) Assert.DoesNotContain(nk, ql.Nk);
        Assert.DoesNotContain("BinhNgoai", ql.Loc);

        var chu = await CallAsync(chu: true);
        foreach (var mon in new[] { "MonA", "MonB", "MonBanB", "MonTruSo" }) Assert.Contains(mon, chu.Huy);
        foreach (var nk in new[] { "NkQuanLy", "NkBinh", "NkChu", "NkMay" }) Assert.Contains(nk, chu.Nk);

        // Mở thẳng chi tiết bằng mã thao tác của chi nhánh khác: không thấy.
        await using (var db = Fx.NewDb())
        {
            var ma = await db.AuditLogs.AsNoTracking().Where(x => x.StoreId == w.Store && x.EntityName == "NkBinh").Select(x => x.Id).FirstAsync();
            Assert.IsType<NotFoundObjectResult>((await As(new ActivityLogsController(db), db, w, chu: false).Detail(ma, default)).Result);
            Assert.IsType<OkObjectResult>((await As(new ActivityLogsController(db), db, w, chu: true).Detail(ma, default)).Result);
        }
    }
}
