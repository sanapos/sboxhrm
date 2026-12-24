using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Trợ lý AI thiết lập thay người dùng: nói giờ mở cửa → chia ca (mã chia, AI chỉ trích giờ), giờ mở cửa theo thứ của chi
/// nhánh, tạo / sửa hồ sơ lương, gán hồ sơ, tạo / sửa phụ cấp.
/// </summary>
public class AiAssistantSetupTests
{
    static readonly AiAssistantActions Catalog = new(null!, null!, null!, NullLogger<AiAssistantActions>.Instance);

    static string Json(object o) => JsonSerializer.Serialize(o,
        new JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });

    static ModulePermissionDto P(string m, bool create = false, bool edit = false) =>
        new() { Module = m, CanView = true, CanCreate = create, CanEdit = edit };

    static readonly Guid Store = Guid.NewGuid();
    static readonly Guid HeadUser = Guid.NewGuid(), HeadEmp = Guid.NewGuid();
    static readonly Guid AUser = Guid.NewGuid(), AEmp = Guid.NewGuid();
    static readonly Guid Morning = Guid.NewGuid(), Cashier = Guid.NewGuid(), Lunch = Guid.NewGuid(), Branch = Guid.NewGuid();

    static AiAssistantScope Team => AiAssistantScope.Of(HeadEmp, [(HeadEmp, HeadUser), (AEmp, AUser)], selfOnly: false);
    static AiAssistantScope Self => AiAssistantScope.Of(AEmp, [(AEmp, AUser)], selfOnly: true);

    static AiAssistantActions.Ctx Ctx(AiAssistantScope scope, Guid user, params ModulePermissionDto[] perms) =>
        new(Store, user, "Custom", perms.ToDictionary(p => p.Module), false, null, scope);

    static AiAssistantActions.Ctx Manager => Ctx(Team, HeadUser, P("ShiftSetup", create: true), P("WorkSchedule", edit: true),
        P("Branch", edit: true), P("SalarySettings", create: true, edit: true), P("Allowance", create: true, edit: true));

    static List<DayHours> Week(params (int From, int To, string? Open, string? Close)[] parts)
    {
        var map = new Dictionary<int, DayHours>();
        foreach (var (f, t, o, c) in parts)
            for (var d = f; d <= t; d++)
                map[d] = new DayHours(d, BranchWeeklyHours.ParseTime(o), BranchWeeklyHours.ParseTime(c));
        return Enumerable.Range(1, 7).Select(d => map.TryGetValue(d, out var h) ? h : new DayHours(d, null, null)).ToList();
    }

    static string Hm(TimeSpan t) => BranchWeeklyHours.Hm(t);

    static ZKTecoDbContext Seed()
    {
        var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString())
            .UseQueryTrackingBehavior(QueryTrackingBehavior.NoTracking).Options);
        db.Employees.AddRange(
            new Employee { Id = HeadEmp, StoreId = Store, ApplicationUserId = HeadUser, FirstName = "Trần", LastName = "Chủ", EmployeeCode = "NV001", WorkStatus = EmployeeWorkStatus.Active, IsActive = true },
            new Employee { Id = AEmp, StoreId = Store, ApplicationUserId = AUser, FirstName = "Lê", LastName = "An", EmployeeCode = "NV002", WorkStatus = EmployeeWorkStatus.Active, IsActive = true });
        db.ShiftTemplates.Add(new ShiftTemplate
        {
            Id = Morning, StoreId = Store, Name = "Ca sáng", StartTime = new TimeSpan(6, 0, 0), EndTime = new TimeSpan(14, 0, 0), IsActive = true,
        });
        db.Benefits.Add(new Benefit
        {
            Id = Cashier, StoreId = Store, Name = "Thu ngân", RateType = SalaryRateType.Monthly, Rate = 8_000_000,
            StandardWorkMode = StandardWorkMode.Fixed26, FixedStandardWorkDays = 26, OTRateWeekday = 1.5m, IsActive = true, Currency = "VND",
        });
        db.EmployeeBenefits.Add(new EmployeeBenefit { Id = Guid.NewGuid(), EmployeeId = AEmp, BenefitId = Cashier, EffectiveDate = DateTime.UtcNow.AddMonths(-3), IsActive = true });
        db.Allowances.Add(new Allowance { Id = Lunch, StoreId = Store, Name = "Ăn trưa", Type = AllowanceType.Daily, Amount = 30_000, IsActive = true });
        db.Branches.Add(new Branch
        {
            Id = Branch, StoreId = Store, Code = "CN1", Name = "Quận 1", IsHeadquarter = true, IsActive = true,
            OpenTime = new TimeSpan(8, 0, 0), CloseTime = new TimeSpan(21, 0, 0),
        });
        db.SaveChanges();
        return db;
    }

    static AiAssistantActions Actions(ZKTecoDbContext db) =>
        new(db, new MemoryCache(new MemoryCacheOptions()), null!, NullLogger<AiAssistantActions>.Instance);

    static async Task<(string Res, List<AiAssistantActions.Pending> Proposed)> Run(ZKTecoDbContext db, string tool, object args,
        AiAssistantActions.Ctx c)
    {
        var proposed = new List<AiAssistantActions.Pending>();
        var res = Json(await Actions(db).HandleAsync(tool, JsonSerializer.SerializeToElement(args), c, proposed, CancellationToken.None));
        return (res, proposed);
    }

    // ─── Chia ca (mã thuần) ────────────────────────────────────────

    [Fact]
    public void Mo_16_tieng_chia_2_ca_noi_nhau()
    {
        var plan = ShiftPlanBuilder.Build(Week((1, 7, "06:00", "22:00")), 8, null, null, null, null, []);
        Assert.Equal(2, plan.Shifts.Count);
        Assert.Equal(("06:00", "14:00"), (Hm(plan.Shifts[0].Start), Hm(plan.Shifts[0].End)));
        Assert.Equal(("14:00", "22:00"), (Hm(plan.Shifts[1].Start), Hm(plan.Shifts[1].End)));
        Assert.All(plan.Shifts, s => Assert.Equal(7, s.Days.Count));
        Assert.Equal(["Ca sáng", "Ca chiều"], plan.Shifts.Select(s => s.Name));
        Assert.All(plan.Shifts, s => Assert.Equal("HanhChinh", s.ShiftType));
    }

    [Fact]
    public void Cuoi_tuan_dong_muon_chi_them_ca_toi_rieng()
    {
        var plan = ShiftPlanBuilder.Build(Week((1, 5, "07:00", "22:00"), (6, 7, "07:00", "23:00")), 8, null, null, null, null, []);
        Assert.Equal(3, plan.Shifts.Count);
        var morning = plan.Shifts[0];
        Assert.Equal(("07:00", "14:30"), (Hm(morning.Start), Hm(morning.End)));
        Assert.Equal(7, morning.Days.Count); // ca sáng dùng chung cả tuần
        var weekday = plan.Shifts[1];
        Assert.Equal(("14:30", "22:00"), (Hm(weekday.Start), Hm(weekday.End)));
        Assert.Equal([1, 2, 3, 4, 5], weekday.Days);
        var weekend = plan.Shifts[2];
        Assert.Equal(("14:30", "23:00"), (Hm(weekend.Start), Hm(weekend.End)));
        Assert.Equal([6, 7], weekend.Days);
        Assert.Contains("T7, CN", weekend.Name);
    }

    [Fact]
    public void Mo_qua_dem_17_tieng_chia_3_ca_ca_cuoi_qua_dem()
    {
        var plan = ShiftPlanBuilder.Build(Week((1, 7, "09:00", "02:00")), 8, null, null, null, null, []);
        Assert.Equal(3, plan.Shifts.Count);
        Assert.Equal("09:00", Hm(plan.Shifts[0].Start));
        Assert.Equal("02:00", Hm(plan.Shifts[^1].End));
        Assert.Equal("QuaDem", plan.Shifts[^1].ShiftType);
        Assert.Equal("HanhChinh", plan.Shifts[0].ShiftType);
        // Mốc giữa ca tròn 30 phút.
        Assert.All(plan.Shifts, s => Assert.Equal(0, s.Start.Minutes % 30));
    }

    [Fact]
    public void Van_phong_nghi_trua_la_mot_ca_hanh_chinh()
    {
        var plan = ShiftPlanBuilder.Build(Week((1, 5, "08:00", "17:30")), 8, null, null,
            new TimeSpan(12, 0, 0), new TimeSpan(13, 30, 0), []);
        var s = Assert.Single(plan.Shifts);
        Assert.Equal("Ca hành chính", s.Name);
        Assert.Equal(90, s.BreakMinutes);
        Assert.Equal(new TimeSpan(12, 0, 0), s.LunchStart);
        Assert.Equal([1, 2, 3, 4, 5], s.Days);
    }

    [Fact]
    public void Ca_cung_gio_dung_lai_trung_ten_thi_doi_ten()
    {
        var existing = new List<ExistingShift>
        {
            new(Morning, "Ca sáng", new TimeSpan(6, 0, 0), new TimeSpan(14, 0, 0), true),
            new(Guid.NewGuid(), "Ca chiều", new TimeSpan(13, 0, 0), new TimeSpan(21, 0, 0), true),
        };
        var plan = ShiftPlanBuilder.Build(Week((1, 7, "06:00", "22:00")), 8, null, null, null, null, existing);
        Assert.Equal(Morning, plan.Shifts[0].ExistingId);
        Assert.Null(plan.Shifts[1].ExistingId);
        Assert.Equal("Ca chiều 2", plan.Shifts[1].Name);
    }

    [Fact]
    public void Nguoi_dung_noi_so_ca_thi_theo()
    {
        var plan = ShiftPlanBuilder.Build(Week((1, 7, "06:00", "22:00")), 8, 3, 30, null, null, []);
        Assert.Equal(3, plan.Shifts.Count);
        Assert.All(plan.Shifts, s => Assert.Equal(30, s.BreakMinutes));
        Assert.Contains("theo yêu cầu", plan.Explanation);
    }

    // ─── Giờ mở cửa theo thứ ───────────────────────────────────────

    [Fact]
    public void Doc_gio_mo_cua_theo_thu()
    {
        var (days, err) = BranchWeeklyHours.ParseSpoken("2-6 07:00-22:00; 7,8 7h-23h");
        Assert.Null(err);
        Assert.Equal("T2–T6 07:00–22:00; T7, CN 07:00–23:00", BranchWeeklyHours.Describe(days));

        (days, err) = BranchWeeklyHours.ParseSpoken("08:00-17:30; 8 nghỉ");
        Assert.Null(err);
        Assert.True(days[6].Closed);
        Assert.Equal("T2–T7 08:00–17:30; CN nghỉ", BranchWeeklyHours.Describe(days));

        Assert.NotNull(BranchWeeklyHours.ParseSpoken("sáng tới tối").Error);
        Assert.NotNull(BranchWeeklyHours.ParseSpoken("9 07:00-22:00").Error);
    }

    [Fact]
    public void Luu_va_doc_lai_gio_theo_thu()
    {
        var (json, err) = BranchWeeklyHours.Normalize("[{\"day\":6,\"open\":\"7:00\",\"close\":\"23:00\"},{\"day\":7,\"closed\":true}]");
        Assert.Null(err);
        Assert.Equal("[{\"day\":6,\"open\":\"07:00\",\"close\":\"23:00\"},{\"day\":7,\"closed\":true}]", json);
        var week = BranchWeeklyHours.Week(json, new TimeSpan(7, 0, 0), new TimeSpan(22, 0, 0));
        Assert.Equal("T2–T6 07:00–22:00; T7 07:00–23:00; CN nghỉ", BranchWeeklyHours.Describe(week));
        Assert.Equal((null, null), BranchWeeklyHours.Normalize(""));
        Assert.NotNull(BranchWeeklyHours.Normalize("[{\"day\":2,\"open\":\"7:00\"}]").Error);
    }

    // ─── Quyền + nhận câu lệnh ─────────────────────────────────────

    [Fact]
    public void Cong_cu_thiet_lap_chi_cho_quan_ly_co_quyen()
    {
        var all = Catalog.AllowedToolNames(Manager);
        foreach (var t in new[] { "propose_shift_plan", "propose_salary_profile", "propose_update_salary_profile",
                     "propose_assign_salary_profile", "propose_allowance", "propose_update_allowance" })
            Assert.Contains(t, all);
        Assert.Empty(Catalog.AllowedToolNames(Ctx(Team, HeadUser, P("ShiftSetup"), P("SalarySettings"), P("Allowance"))));
        Assert.DoesNotContain("propose_update_salary_profile",
            Catalog.AllowedToolNames(Ctx(Self, AUser, P("SalarySettings", create: true, edit: true))));
        var decl = Json(Catalog.ToolDeclarations(Manager));
        Assert.Contains("find_salary_profiles", decl);
        Assert.Contains("find_allowances", decl);
    }

    [Theory]
    [InlineData("Quán mở 6 giờ sáng tới 10 giờ tối, mỗi ca 3 người", "shift")]
    [InlineData("Tạo ca cho tiệm, mở từ 9h tới 2h sáng", "shift")]
    [InlineData("Tăng lương hồ sơ Thu ngân lên 9 triệu", "hr")]
    [InlineData("Thêm phụ cấp ăn trưa 30k mỗi ngày công cho mọi người", "hr")]
    public void Nhan_lenh_thiet_lap(string q, string group)
    {
        Assert.True(AiAssistantIntent.LooksLikeAction(q), q);
        Assert.Contains(group, AiAssistantIntent.Groups([q])!);
    }

    // ─── Dựng thẻ ──────────────────────────────────────────────────

    [Fact]
    public async Task Ke_hoach_ca_tao_ca_moi_dinh_muc_va_luu_gio_chi_nhanh()
    {
        await using var db = Seed();
        var (res, proposed) = await Run(db, "propose_shift_plan",
            new { hours = "2-6 06:00-22:00; 7-8 06:00-23:00", staff_per_shift = 3 }, Manager);
        var p = Assert.Single(proposed);
        Assert.True(p.Batch, res);
        var steps = p.Steps!;
        // Ca sáng 06:00–14:00 đã có → chỉ thêm định mức người; ca chiều + ca tối cuối tuần tạo mới kèm định mức.
        Assert.Equal("/api/WorkSchedules/staffing-quotas", steps[0].Path);
        Assert.Contains(Morning.ToString(), steps[0].Body);
        var creates = steps.Where(s => s.Path == "/api/shifts/templates").ToList();
        Assert.Equal(2, creates.Count);
        Assert.Contains("\"shiftType\":\"HanhChinh\"", creates[0].Body);
        var afterCreate = steps[steps.IndexOf(creates[0]) + 1];
        Assert.Contains("{prev}", afterCreate.Body);
        // Hoàn tác: xóa đúng ca vừa tạo, trả lại giờ chi nhánh cũ.
        Assert.Equal(steps.Count, p.BatchUndo!.Count);
        Assert.Equal("/api/shifts/templates/{id}", p.BatchUndo[steps.IndexOf(creates[0])]!.Path);
        var branchStep = steps.Last();
        Assert.Equal($"/api/branches/{Branch}", branchStep.Path);
        Assert.Equal(branchStep.Path, branchStep.MergeFrom);
        // Chỉ ghi ngày khác giờ chung: T7, CN đóng 23:00.
        Assert.Contains("06:00:00", branchStep.Body);
        var weekly = (string)JsonNode.Parse(branchStep.Body!)!["weeklyHoursJson"]!;
        Assert.Equal("[{\"day\":6,\"open\":\"06:00\",\"close\":\"23:00\"},{\"day\":7,\"open\":\"06:00\",\"close\":\"23:00\"}]", weekly);
        Assert.Contains("08:00", p.BatchUndo[^1]!.Body);
        Assert.Contains(p.Lines, l => l.Label == "Ca sáng" && l.Value.Contains("ĐÃ CÓ"));
        Assert.Contains(p.Lines, l => l.Label == "Giờ mở cửa" && l.Value == "T2–T6 06:00–22:00; T7, CN 06:00–23:00");
    }

    [Fact]
    public async Task Hoan_tac_gio_chi_nhanh_chua_co_gio_ve_trong()
    {
        await using var db = Seed();
        db.ChangeTracker.Clear();
        var br = db.Branches.Single(b => b.Id == Branch);
        br.OpenTime = null;
        br.CloseTime = null;
        db.Update(br);
        await db.SaveChangesAsync();
        var (_, proposed) = await Run(db, "propose_shift_plan", new { hours = "07:00-21:00" }, Manager);
        var undo = Assert.Single(proposed).BatchUndo![^1]!;
        Assert.Contains("\"openTime\":null", undo.Body);
        Assert.Contains("\"weeklyHoursJson\":\"\"", undo.Body);
    }

    [Fact]
    public async Task Ke_hoach_ca_thieu_gio_thi_hoi_lai()
    {
        await using var db = Seed();
        var (res, proposed) = await Run(db, "propose_shift_plan", new { hours = "sáng tới tối" }, Manager);
        Assert.Empty(proposed);
        Assert.Contains("Hỏi lại", res);
        // Ca đã có đủ, không đặt số người, không lưu giờ → không có gì để làm.
        (res, proposed) = await Run(db, "propose_shift_plan",
            new { hours = "06:00-14:00", save_branch_hours = false }, Manager);
        Assert.Empty(proposed);
        Assert.Contains("đã có sẵn", res);
    }

    [Fact]
    public async Task Sua_luong_chi_gui_truong_doi_rui_ro_cao_va_hoan_tac_gia_tri_cu()
    {
        await using var db = Seed();
        var (res, proposed) = await Run(db, "propose_update_salary_profile",
            new { profile_id = Cashier.ToString(), rate = "9 triệu", ot_weekday = 2 }, Manager);
        var p = Assert.Single(proposed);
        Assert.Equal("high", p.Risk);
        Assert.Equal($"/api/Benefits/{Cashier}", p.MergeFrom);
        var body = JsonNode.Parse(p.Body!)!.AsObject();
        Assert.Equal(["rate", "otRateWeekday"], body.Select(x => x.Key));
        Assert.Equal(9_000_000m, (decimal)body["rate"]!);
        var undo = Assert.Single(p.Undo!);
        Assert.Equal(8_000_000m, (decimal)JsonNode.Parse(undo.Body!)!["rate"]!);
        Assert.Equal(p.MergeFrom, undo.MergeFrom);
        Assert.Contains(p.Lines, l => l.Value.Contains("8.000.000") && l.Value.Contains("9.000.000"));
        Assert.Contains(p.Lines, l => l.Label == "Áp cho" && l.Value.Contains("Lê An"));

        (res, _) = await Run(db, "propose_update_salary_profile", new { profile_id = Cashier.ToString(), rate = "8000000" }, Manager);
        Assert.Contains("Không có gì thay đổi", res);
        (res, _) = await Run(db, "propose_update_salary_profile", new { profile_id = Cashier.ToString(), ot_weekday = 0.5 }, Manager);
        Assert.Contains("không hợp lệ", res);
    }

    [Fact]
    public async Task Tao_ho_so_luong_va_gan_cho_nhan_vien()
    {
        await using var db = Seed();
        var (res, proposed) = await Run(db, "propose_salary_profile",
            new { name = "Phục vụ part-time", rate_type = "hour", rate = "25k", insurance = "none" }, Manager);
        var p = Assert.Single(proposed);
        var body = JsonNode.Parse(p.Body!)!;
        Assert.Equal((int)SalaryRateType.Hourly, (int)body["rateType"]!);
        Assert.Equal(25_000m, (decimal)body["rate"]!);
        Assert.Equal("VND", (string)body["currency"]!);

        (res, _) = await Run(db, "propose_salary_profile", new { name = "Thu ngân", rate_type = "month", rate = "1tr" }, Manager);
        Assert.Contains("Đã có hồ sơ", res);

        (res, proposed) = await Run(db, "propose_assign_salary_profile",
            new { profile_id = Cashier.ToString(), employee_ids = $"{HeadEmp},{AEmp}", effective_date = "2026-12-01" }, Manager);
        var a = Assert.Single(proposed);
        Assert.Equal("high", a.Risk);
        // An đã dùng hồ sơ này → chỉ gán cho người còn lại.
        var step = Assert.Single(a.Steps!);
        Assert.Contains(HeadEmp.ToString(), step.Body);
        Assert.Contains(a.Warnings, w => w.Contains("Lê An"));
    }

    [Fact]
    public async Task Phu_cap_moi_va_sua_phu_cap()
    {
        await using var db = Seed();
        var (res, proposed) = await Run(db, "propose_allowance",
            new { name = "Phụ cấp xăng xe", amount = "500k", type = "fixed", employee_ids = AEmp.ToString() }, Manager);
        var p = Assert.Single(proposed);
        var body = JsonNode.Parse(p.Body!)!;
        Assert.Equal(0, (int)body["type"]!);
        Assert.Equal(AEmp.ToString(), (string)body["employeeIds"]![0]!);

        (res, proposed) = await Run(db, "propose_update_allowance",
            new { allowance_id = Lunch.ToString(), amount = "35k", min_work_percent = 80 }, Manager);
        var u = Assert.Single(proposed);
        Assert.Equal($"/api/Allowances/{Lunch}", u.MergeFrom);
        var ub = JsonNode.Parse(u.Body!)!.AsObject();
        Assert.Equal(["amount", "minWorkPercent"], ub.Select(x => x.Key));
        Assert.Equal(30_000m, (decimal)JsonNode.Parse(u.Undo![0].Body!)!["amount"]!);

        // Thu hẹp rồi mở lại cho mọi người: null phải được gửi đi (null = mọi nhân viên).
        (res, proposed) = await Run(db, "propose_update_allowance",
            new { allowance_id = Lunch.ToString(), employee_ids = AEmp.ToString() }, Manager);
        var narrow = Assert.Single(proposed);
        Assert.Contains("\"employeeIds\":null", narrow.Undo![0].Body);
    }

    [Fact]
    public void Huong_dan_nhac_cong_cu_thiet_lap()
    {
        var text = AiAssistantActions.Instructions(true);
        foreach (var t in new[] { "propose_shift_plan", "find_salary_profiles", "find_allowances" })
            Assert.Contains(t, text);
    }
}
