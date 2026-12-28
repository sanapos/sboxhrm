using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>Trên PostgreSQL thật: xóa hóa đơn theo gói giữ đơn còn nợ / còn bảo hành; trợ lý AI tính đúng chủ đơn.</summary>
[Collection("pos-pg")]
public class PackagePermissionPgTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    [Fact]
    public async Task Xoa_hoa_don_cu_giu_don_con_no_va_con_bao_hanh()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var may = await Fx.AddProductAsync(store, "Máy", PosProductType.Goods, 100, 4000, 10000);
        async Task<Guid> Sell() => (await SellAsync(store, (may.Id, 1, 10000, null))).Id;
        Guid xong = await Sell(), noKhach = await Sell(), daTraHet = await Sell(), noKhachLe = await Sell(), conBaoHanh = await Sell(), hetBaoHanh = await Sell();
        Guid[] all = [xong, noKhach, daTraHet, noKhachLe, conBaoHanh, hetBaoHanh];
        var con = Guid.NewGuid();
        var het = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            db.PosCustomers.AddRange(
                new PosCustomer { Id = con, StoreId = store, Name = "Còn nợ", CustomerCode = "N1", CurrentDebt = 4000, IsActive = true },
                new PosCustomer { Id = het, StoreId = store, Name = "Hết nợ", CustomerCode = "N2", CurrentDebt = 0, IsActive = true });
            await db.SaveChangesAsync();
            await db.PosSaleOrders.Where(o => all.Contains(o.Id)).ExecuteUpdateAsync(s => s.SetProperty(o => o.SaleDate, DateTime.UtcNow.AddYears(-2)));
            foreach (var (id, customer) in new (Guid, Guid?)[] { (noKhach, con), (daTraHet, het), (noKhachLe, null) })
                await db.PosSaleOrders.Where(o => o.Id == id)
                    .ExecuteUpdateAsync(s => s.SetProperty(o => o.PaidAmount, 6000m).SetProperty(o => o.CustomerId, customer));
            foreach (var (id, expiry) in new[] { (conBaoHanh, DateTime.UtcNow.AddMonths(3)), (hetBaoHanh, DateTime.UtcNow.AddMonths(-3)) })
            {
                var line = await db.PosSaleOrderLines.Where(l => l.SaleOrderId == id).Select(l => l.Id).FirstAsync();
                db.PosProductWarrantyRegistrations.Add(new PosProductWarrantyRegistration
                {
                    Id = Guid.NewGuid(), StoreId = store, SaleOrderId = id, SaleOrderLineId = line, ProductId = may.Id,
                    SerialNumber = "S" + id.ToString("N")[..6], WarrantyMonths = 24, WarrantyExpiry = expiry, IsActive = true,
                });
            }
            await db.SaveChangesAsync();
        }

        await using (var db = Fx.NewDb())
            Assert.Equal(3, await PackageDataRetentionBackgroundService.DeleteSaleOrdersAsync(
                db, store, DateTime.UtcNow.AddYears(-1), CancellationToken.None, batch: 2));

        await using var check = Fx.NewDb();
        var left = await check.PosSaleOrders.IgnoreQueryFilters().Where(o => o.StoreId == store).Select(o => o.Id).ToListAsync();
        Assert.Equal(new[] { noKhach, noKhachLe, conBaoHanh }.OrderBy(x => x), left.OrderBy(x => x));
    }

    /// <summary>
    /// Quản lý bếp tạo hộ đơn nghỉ + phiếu sửa công cho An (không có tài khoản): đơn mang tài khoản quản lý nhưng là CỦA AN.
    /// Bình ở phòng khác, ngoài phạm vi.
    /// </summary>
    [Fact]
    public async Task Tro_ly_AI_tinh_don_tao_ho_cho_dung_nhan_vien()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        Guid mgr;
        await using (var db = Fx.NewDb()) mgr = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
        var today = AiAssistantVnTime.NowVn().Date;
        Employee Emp(string code, string first, Guid? user) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, ApplicationUserId = user, FirstName = first, LastName = "", EmployeeCode = code, CompanyEmail = code + "@t.vn",
            WorkStatus = EmployeeWorkStatus.Active, ManagerId = mgr, IsActive = true,
        };
        var ql = Emp("QL", "Quan", mgr);
        var an = Emp("NV1", "An", null);
        var binh = Emp("NV2", "Binh", null);
        Leave L(Employee e, LeaveStatus st) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, EmployeeUserId = mgr, EmployeeId = e.Id, ManagerId = mgr, Reason = "Việc nhà",
            StartDate = today, EndDate = today, Status = st, IsActive = true, CreatedAt = DateTime.UtcNow,
            ShiftId = Guid.NewGuid(), // CSDL thử (EnsureCreated) đặt khóa duy nhất trên cột này
        };
        AttendanceCorrectionRequest C(Employee e) => new()
        {
            Id = Guid.NewGuid(), StoreId = store, EmployeeUserId = mgr, EmployeeCode = e.EmployeeCode, EmployeeName = e.FirstName,
            Action = CorrectionAction.Add, NewDate = today, NewTime = new TimeSpan(8, 0, 0), Reason = "Quên chấm",
            Status = CorrectionStatus.Pending, IsActive = true, CreatedAt = DateTime.UtcNow,
        };
        var shift = new ShiftTemplate { Id = Guid.NewGuid(), StoreId = store, Name = "Sáng", StartTime = new TimeSpan(0, 1, 0), EndTime = new TimeSpan(23, 0, 0), ManagerId = mgr, IsActive = true };
        WorkSchedule W(Employee e) => new() { Id = Guid.NewGuid(), StoreId = store, EmployeeUserId = e.Id, ShiftId = shift.Id, Date = today, IsActive = true };
        await using (var db = Fx.NewDb())
        {
            db.AddRange(ql, an, binh, shift);
            await db.SaveChangesAsync();
            db.AddRange(L(an, LeaveStatus.Approved), L(an, LeaveStatus.Pending), L(binh, LeaveStatus.Pending), C(an), C(binh), W(ql), W(an), W(binh));
            await db.SaveChangesAsync();
        }

        var scope = AiAssistantScope.Of(ql.Id, [(ql.Id, mgr), (an.Id, null)], selfOnly: false);
        await using var q = Fx.NewDb();

        // Đơn chờ duyệt: chỉ của An (không phải «đơn của chính quản lý», không lẫn Bình), đứng tên An.
        var perms = new[] { "Leave", "AttendanceCorrection" }.ToDictionary(m => m, m => new ModulePermissionDto { Module = m, CanView = true, CanApprove = true });
        var actions = new AiAssistantActions(q, new MemoryCache(new MemoryCacheOptions()), null!, NullLogger<AiAssistantActions>.Instance);
        var ctx = new AiAssistantActions.Ctx(store, mgr, "Manager", perms, false, null, scope);
        async Task<List<string>> Pending(string args) => JsonSerializer.SerializeToElement(await actions.HandleAsync(
                    "find_pending_requests", JsonDocument.Parse(args).RootElement, ctx, [], default))
                is var r && r.TryGetProperty("ket_qua", out var groups) && groups.ValueKind == JsonValueKind.Array
            ? groups.EnumerateArray().SelectMany(g => g.GetProperty("don").EnumerateArray()
                .Select(d => $"{g.GetProperty("loai").GetString()}:{d.GetProperty("nhan_vien").GetString()}")).OrderBy(x => x).ToList()
            : [];
        Assert.Equal(["attendance_fix:An", "leave:An"], await Pending("{}"));
        Assert.Equal(["attendance_fix:An", "leave:An"], await Pending($$"""{"employee_id":"{{an.Id}}"}"""));
        Assert.Empty(await Pending($$"""{"employee_id":"{{ql.Id}}"}"""));

        // Ngữ cảnh hỏi đáp: An nghỉ CÓ PHÉP; quản lý không có đơn riêng; quản lý có ca hôm nay, vắng không phép.
        var text = await AiAssistantContextBuilder.BuildAsync(q, mgr, store, "Manager", NullLogger.Instance, default, scope: scope, isSuperUser: true);
        Assert.Contains("Sáng: ", text);
        Assert.Contains("Nhân viên có ca hôm nay (theo lịch): 2", text); // Bình ngoài phạm vi
        Assert.Contains("Vắng CÓ PHÉP: 1", text);
        Assert.Contains("Vắng KHÔNG PHÉP (có ca mà không chấm, không đơn duyệt): 1", text);
        Assert.Contains("An", text[text.IndexOf("Nghỉ có phép:", StringComparison.Ordinal)..text.IndexOf("Vắng không phép (", StringComparison.Ordinal)]);

        // Bản tin sáng: hôm nay có 3 người xếp ca, An có phép nên chỉ quản lý và Bình là vắng.
        var brief = await AiMorningBriefCollector.AttendanceAsync(q, store, today, default);
        Assert.Equal(3, brief!.Scheduled);
        Assert.Equal(2, brief.Absent.Count);
    }
}
