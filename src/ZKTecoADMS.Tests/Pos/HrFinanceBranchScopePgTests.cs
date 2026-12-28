using System.Text.Encodings.Web;
using System.Text.Json;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Tests.Pos;

/// <summary>
/// Tài chính nhân sự theo chi nhánh: quản lý chi nhánh A từng thấy khoản ứng, phiếu phạt, công tác phí của chi nhánh B
/// (tên ghi «—» nhưng vẫn có nút «Chi / thu»), và số tổng cộng cả hai chi nhánh.
/// </summary>
[Collection("pos-pg")]
public class HrFinanceBranchScopePgTests(PosPgFixture fx) : PosFlowTestBase(fx)
{
    static readonly JsonSerializerOptions Raw = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    [Fact]
    public async Task Quan_ly_chi_nhanh_chi_thay_tien_cua_nguoi_chi_nhanh_minh()
    {
        if (NoDb) return;
        var store = await Fx.NewStoreAsync();
        var today = DateTime.UtcNow.AddHours(7).Date;
        Guid user, hq = Guid.NewGuid(), a = Guid.NewGuid(), b = Guid.NewGuid();
        await using (var db = Fx.NewDb())
        {
            user = await db.Users.Where(u => u.StoreId == store).Select(u => u.Id).FirstAsync();
            Branch Br(Guid id, string code, bool chinh = false) => new() { Id = id, StoreId = store, Code = code, Name = code, IsHeadquarter = chinh, IsActive = true };
            db.AddRange(Br(hq, "HQ", true), Br(a, "CNA"), Br(b, "CNB"));
            await db.SaveChangesAsync();
            Employee Emp(string code, string first, Guid branch, Guid? tk = null) => new()
            {
                Id = Guid.NewGuid(), StoreId = store, BranchId = branch, ApplicationUserId = tk, ManagerId = user, FirstName = first, LastName = "",
                EmployeeCode = code, CompanyEmail = code + "@t.vn", WorkStatus = EmployeeWorkStatus.Active, IsActive = true,
            };
            var ql = Emp("QL", "QuanLy", a, user);
            Employee an = Emp("NV1", "AnTrong", a), binh = Emp("NV2", "BinhNgoai", b);
            db.AddRange(ql, an, binh);
            await db.SaveChangesAsync();
            foreach (var (e, he) in new[] { (an, 1m), (binh, 10m) })
            {
                AdvanceRequest Ung(decimal tien, bool duyet, bool chi) => new()
                {
                    Id = Guid.NewGuid(), StoreId = store, EmployeeId = e.Id, Amount = tien * he, Reason = "UNG-" + e.FirstName, RequestDate = today,
                    Status = duyet ? AdvanceRequestStatus.Approved : AdvanceRequestStatus.Pending, IsPaid = chi, PaidDate = chi ? today : null,
                    ForMonth = today.Month, ForYear = today.Year, IsActive = true,
                };
                PenaltyTicket Phat(string ma, decimal tien, PenaltyTicketStatus tt) => new()
                {
                    Id = Guid.NewGuid(), StoreId = store, EmployeeId = e.Id, TicketCode = ma + e.EmployeeCode, Amount = tien * he, ViolationDate = today,
                    Status = tt, Description = "PHAT-" + e.FirstName, IsActive = true,
                };
                var ct = new BusinessTripCase { Id = Guid.NewGuid(), StoreId = store, EmployeeId = e.Id, CaseCode = "CT-" + e.EmployeeCode, Title = "CT-" + e.FirstName, IsActive = true };
                db.AddRange(Ung(1000, false, false), Ung(2000, true, false), Ung(3000, true, true),
                    Phat("PC", 100, PenaltyTicketStatus.Pending), Phat("PD", 200, PenaltyTicketStatus.Approved), ct);
                await db.SaveChangesAsync();
                db.Add(new BusinessTripAdvanceClaim { Id = Guid.NewGuid(), StoreId = store, CaseId = ct.Id, Amount = 500 * he, Reason = "x", RequestDate = today, IsActive = true });
                await db.SaveChangesAsync();
            }
        }

        async Task<Dictionary<string, string>> CallAsync(string role, BranchContext branch)
        {
            await using var db = Fx.NewDb();
            var c = DepartmentHeadScopePgTests.As(new HrFinanceController(db, null!, null!, NullLogger<HrFinanceController>.Instance), db, store, user, role, branch);
            static string J(object? r) => JsonSerializer.Serialize(r switch
            {
                ObjectResult o => o.Value,
                Microsoft.AspNetCore.Mvc.Infrastructure.IConvertToActionResult x => (x.Convert() as ObjectResult)?.Value,
                _ => r,
            }, Raw);
            return new()
            {
                ["ứng lương"] = J(await c.Advances(today.Year, today.Month)),
                ["cần xử lý"] = J(await c.Inbox()),
                ["thưởng phạt"] = J(await c.Rewards(today.Year, today.Month, null, null)),
                ["chi tiết đã ứng"] = J(await c.DrillSummary("advancePaid", today.Year, today.Month)),
                ["chi tiết phạt"] = J(await c.DrillSummary("penalty", today.Year, today.Month)),
                ["tổng quan"] = J(await c.Summary(today.Year, today.Month)),
            };
        }
        BranchContext Ctx(HashSet<Guid>? allowed, Guid? filter = null) =>
            new() { StoreUsesBranches = true, HeadquarterBranchId = hq, AllowedBranchIds = allowed, FilterBranchId = filter };

        // Quản lý bị giới hạn ở chi nhánh A, và chủ đang chọn chi nhánh A trên đầu app: chỉ người chi nhánh A.
        foreach (var (role, ctx) in new[] { ("Manager", Ctx([a])), ("Admin", Ctx(null, a)) })
        {
            var r = await CallAsync(role, ctx);
            foreach (var (name, json) in r.Where(x => x.Key != "tổng quan"))
            {
                Assert.True(json.Contains("AnTrong"), $"{role} · {name}: thiếu người chi nhánh A — {json[..Math.Min(400, json.Length)]}");
                Assert.False(json.Contains("BinhNgoai"), $"{role} · {name}: lộ người chi nhánh B");
            }
            Assert.Contains("\"advancePaid\":3000", r["tổng quan"]);
            Assert.Contains("\"ticketPenalty\":200", r["tổng quan"]);
            Assert.Contains("\"inboxCount\":4", r["tổng quan"]);
        }
        // Chủ xem tất cả: vẫn đủ hai chi nhánh như trước.
        var all = await CallAsync("Admin", Ctx(null));
        foreach (var (name, json) in all.Where(x => x.Key != "tổng quan"))
            Assert.True(json.Contains("AnTrong") && json.Contains("BinhNgoai"), $"{name}: chủ phải thấy cả cửa hàng");
        Assert.Contains("\"advancePaid\":33000", all["tổng quan"]);
        Assert.Contains("\"inboxCount\":8", all["tổng quan"]);
    }
}
