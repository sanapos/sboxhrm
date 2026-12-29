using System.Globalization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Thiết lập thay người dùng: nói giờ mở cửa → chia ca (mã chia theo quy tắc cố định, AI chỉ trích giờ), lưu giờ mở cửa theo
/// thứ của chi nhánh; tạo / sửa hồ sơ lương, gán hồ sơ cho nhân viên; tạo / sửa phụ cấp. Như mọi thao tác khác: trợ lý chỉ dựng
/// thẻ chờ xác nhận, bấm «Xác nhận» mới gọi API thật bằng phiên người dùng. Sửa lương / gán hồ sơ là thao tác RỦI RO CAO
/// (đổi tiền trả cho nhân viên): thẻ đỏ, xác nhận hai lần.
/// </summary>
public sealed partial class AiAssistantActions
{
    static readonly Def[] SetupDefs =
    [
        new("propose_shift_plan", "ShiftSetup", 'C', true,
            "TẠO CA LÀM theo GIỜ MỞ CỬA người dùng nói: máy chủ tự chia ca theo giờ chuẩn trong Thiết lập lương, bỏ qua ca "
            + "cùng giờ đã có, tùy chọn đặt số người mỗi ca và lưu giờ mở cửa theo thứ cho chi nhánh. Một thẻ cho cả kế hoạch.",
            new()
            {
                ["hours"] = ("STRING", "Giờ mở cửa theo thứ: «2-6 07:00-22:00; 7-8 07:00-23:00» (2 = Thứ Hai … 8 = Chủ nhật; "
                    + "«8 nghỉ» = đóng cửa). Mọi ngày như nhau: «07:00-22:00». Qua đêm: «18:00-02:00»"),
                ["shift_count"] = ("INTEGER", "Số ca người dùng nói (bỏ trống = máy tự chia)"),
                ["staff_per_shift"] = ("INTEGER", "Số người mỗi ca (định mức nhân sự), nếu người dùng nói"),
                ["break_minutes"] = ("INTEGER", "Phút nghỉ giữa ca mỗi ca, nếu người dùng nói"),
                ["lunch_from"] = ("STRING", "Nghỉ trưa từ HH:mm (văn phòng 1 ca)"),
                ["lunch_to"] = ("STRING", "Nghỉ trưa đến HH:mm"),
                ["branch"] = ("STRING", "Tên chi nhánh lưu giờ mở cửa (bỏ trống = chi nhánh đang chọn / trụ sở)"),
                ["save_branch_hours"] = ("BOOLEAN", "false = không lưu giờ mở cửa vào chi nhánh (mặc định có lưu)"),
            }, ["hours"]),
        new("propose_salary_profile", "SalarySettings", 'C', true,
            "Tạo HỒ SƠ LƯƠNG mới (kiểu lương, mức lương, công chuẩn, tăng ca, bảo hiểm). Gán cho nhân viên: propose_assign_salary_profile.",
            new()
            {
                ["name"] = ("STRING", "Tên hồ sơ (vd «Phục vụ part-time»)"),
                ["rate_type"] = ("STRING", "month (lương tháng) | day (lương ngày) | hour (lương giờ) | shift (lương theo ca)"),
                ["rate"] = ("STRING", "Mức lương: số tiền / tháng, / ngày, / giờ hoặc / ca"),
                ["standard_days"] = ("STRING", "Lương tháng: «auto» (theo tháng) hoặc số ngày công chuẩn cố định (vd 26)"),
                ["deduct_below"] = ("BOOLEAN", "Công chuẩn cố định: thiếu công có trừ lương không (mặc định có)"),
                ["add_above"] = ("BOOLEAN", "Công chuẩn cố định: dư công có cộng thêm không (mặc định có)"),
                ["ot_weekday"] = ("NUMBER", "Hệ số tăng ca ngày thường (vd 1.5)"),
                ["ot_weekend"] = ("NUMBER", "Hệ số tăng ca ngày nghỉ (vd 2)"),
                ["ot_holiday"] = ("NUMBER", "Hệ số tăng ca ngày lễ (vd 3)"),
                ["insurance"] = ("STRING", "none (không đóng) | base (theo lương cơ bản) | min_wage (lương tối thiểu vùng) | custom"),
                ["insurance_salary"] = ("STRING", "Lương đóng bảo hiểm khi insurance = custom"),
                ["completion_salary"] = ("STRING", "Lương hoàn thành / tháng (lương tháng)"),
                ["standard_hours"] = ("INTEGER", "Giờ công chuẩn / ngày của hồ sơ"),
            }, ["name", "rate_type", "rate"]),
        new("propose_update_salary_profile", "SalarySettings", 'E', true,
            "SỬA HỒ SƠ LƯƠNG đang có (mức lương, công chuẩn, hệ số tăng ca, bảo hiểm…) — chỉ truyền trường cần đổi. "
            + "Lấy profile_id bằng find_salary_profiles. RỦI RO CAO: đổi lương mọi nhân viên đang dùng hồ sơ.",
            new()
            {
                ["profile_id"] = ("STRING", "Id hồ sơ (find_salary_profiles)"),
                ["name"] = ("STRING", "Tên mới"),
                ["rate"] = ("STRING", "Mức lương mới"),
                ["standard_days"] = ("STRING", "«auto» hoặc số ngày công chuẩn cố định"),
                ["deduct_below"] = ("BOOLEAN", "Thiếu công có trừ lương không"),
                ["add_above"] = ("BOOLEAN", "Dư công có cộng thêm không"),
                ["ot_weekday"] = ("NUMBER", "Hệ số tăng ca ngày thường"),
                ["ot_weekend"] = ("NUMBER", "Hệ số tăng ca ngày nghỉ"),
                ["ot_holiday"] = ("NUMBER", "Hệ số tăng ca ngày lễ"),
                ["insurance"] = ("STRING", "none | base | min_wage | custom"),
                ["insurance_salary"] = ("STRING", "Lương đóng bảo hiểm (custom)"),
                ["completion_salary"] = ("STRING", "Lương hoàn thành / tháng"),
                ["standard_hours"] = ("INTEGER", "Giờ công chuẩn / ngày"),
            }, ["profile_id"]),
        new("propose_assign_salary_profile", "SalarySettings", 'C', true,
            "GÁN HỒ SƠ LƯƠNG cho một hay nhiều nhân viên từ một ngày (find_salary_profiles + find_employees). RỦI RO CAO.",
            new()
            {
                ["profile_id"] = ("STRING", "Id hồ sơ (find_salary_profiles)"),
                ["employee_ids"] = ("STRING", "Id nhân viên (find_employees), cách nhau dấu phẩy"),
                ["effective_date"] = ("STRING", "Áp dụng từ ngày yyyy-MM-dd (mặc định ngày đầu tháng này)"),
            }, ["profile_id", "employee_ids"]),
        new("propose_allowance", "Allowance", 'C', true,
            "Tạo PHỤ CẤP mới (cố định tháng / theo ngày công / theo giờ / theo ca / theo lần), áp cho mọi người hoặc một số "
            + "nhân viên / ca, có thể kèm điều kiện làm đủ % ca hoặc số giờ.",
            new()
            {
                ["name"] = ("STRING", "Tên phụ cấp (vd «Phụ cấp ăn trưa»)"),
                ["amount"] = ("STRING", "Mức tiền (mỗi tháng / ngày / giờ / ca / lần tùy type)"),
                ["type"] = ("STRING", "fixed (mỗi tháng) | daily (mỗi ngày công) | hourly (mỗi giờ) | per_shift (mỗi ca) | per_event (theo lần)"),
                ["employee_ids"] = ("STRING", "Chỉ các nhân viên này (find_employees), cách nhau dấu phẩy — bỏ trống = mọi người"),
                ["shift_ids"] = ("STRING", "Chỉ các ca này (find_shift_templates) — phụ cấp ca đêm…"),
                ["min_work_percent"] = ("NUMBER", "Điều kiện: làm tối thiểu % thời gian ca"),
                ["min_work_hours"] = ("NUMBER", "Điều kiện: làm tối thiểu số giờ"),
                ["taxable"] = ("BOOLEAN", "Có tính thuế TNCN (mặc định có)"),
                ["insurance"] = ("BOOLEAN", "Có tính vào lương đóng bảo hiểm (mặc định không)"),
            }, ["name", "amount"]),
        new("propose_update_allowance", "Allowance", 'E', true,
            "SỬA PHỤ CẤP đang có (mức tiền, áp cho ai, điều kiện, ngừng / bật lại) — lấy allowance_id bằng find_allowances.",
            new()
            {
                ["allowance_id"] = ("STRING", "Id phụ cấp (find_allowances)"),
                ["name"] = ("STRING", "Tên mới"),
                ["amount"] = ("STRING", "Mức tiền mới"),
                ["type"] = ("STRING", "fixed | daily | hourly | per_shift | per_event"),
                ["employee_ids"] = ("STRING", "Áp cho các nhân viên này; «all» = mọi người"),
                ["shift_ids"] = ("STRING", "Áp cho các ca này; «all» = mọi ca"),
                ["min_work_percent"] = ("NUMBER", "Điều kiện % thời gian ca (0 = bỏ điều kiện)"),
                ["min_work_hours"] = ("NUMBER", "Điều kiện số giờ (0 = bỏ điều kiện)"),
                ["active"] = ("BOOLEAN", "false = ngừng phụ cấp, true = bật lại"),
            }, ["allowance_id"]),
    ];

    static readonly string[] SetupFinders = ["find_salary_profiles", "find_allowances"];

    void AddSetupFinders(Ctx c, List<Def> allowed, List<object> decls)
    {
        bool Has(params string[] names) => allowed.Any(d => names.Contains(d.Name));
        void Add(string name, string desc, Dictionary<string, (string Type, string Desc)> ps, string[] req)
        {
            if (!Declared(decls, name)) decls.Add(Fn(name, desc, ps, req));
        }
        if (Has("propose_update_salary_profile", "propose_assign_salary_profile", "propose_salary_profile"))
            Add("find_salary_profiles", "Hồ sơ lương của cửa hàng → profile_id, kiểu lương, mức lương, số người đang dùng.",
                new() { ["query"] = ("STRING", "Tên hồ sơ (bỏ trống = tất cả)") }, []);
        if (Has("propose_update_allowance", "propose_allowance"))
            Add("find_allowances", "Phụ cấp của cửa hàng → allowance_id, loại, mức tiền, áp cho bao nhiêu người, điều kiện.",
                new() { ["query"] = ("STRING", "Tên phụ cấp (bỏ trống = tất cả)") }, []);
        if (Has("propose_allowance", "propose_update_allowance"))
            Add("find_shift_templates", "Danh sách ca làm việc của cửa hàng → shift_id, giờ vào–ra.", new(), []);
    }

    async Task<object> SetupFindAsync(string tool, Dictionary<string, object?> a, Ctx c, CancellationToken ct)
    {
        var q = VnSearch.FoldText(S(a, "query"));
        if (tool == "find_salary_profiles")
        {
            if (!AllowedDefs(c).Any(d => d.Name is "propose_update_salary_profile" or "propose_assign_salary_profile" or "propose_salary_profile"))
                return new { error = "Tài khoản không có quyền thiết lập lương." };
            var today = DateTime.UtcNow.Date;
            var rows = await db.Benefits.AsNoTracking().Where(b => b.StoreId == c.StoreId && b.Deleted == null)
                .Select(b => new
                {
                    b.Id, b.Name, b.RateType, b.Rate, b.FixedShiftRate, b.ShiftSalaryType, b.IsActive,
                    Users = b.EmployeeBenefits.Count(x => x.Deleted == null && (x.EndDate == null || x.EndDate >= today) && x.Employee.Deleted == null),
                })
                .OrderBy(b => b.Name).Take(100).ToListAsync(ct);
            var hits = rows.Where(r => q.Length == 0 || VnSearch.Has(r.Name, q)).ToList();
            if (hits.Count == 0) return new { ket_qua = rows.Count == 0 ? "Cửa hàng chưa có hồ sơ lương." : "Không thấy hồ sơ — có: " + string.Join(", ", rows.Select(r => r.Name)) };
            return new
            {
                ket_qua = hits.Select(r => new
                {
                    profile_id = r.Id, ten = r.Name, kieu = RateLabel(r.RateType),
                    muc = r.RateType == SalaryRateType.Shift && r.ShiftSalaryType == 0 ? Vnd(r.FixedShiftRate ?? r.Rate) + "/ca" : Vnd(r.Rate) + RateUnit(r.RateType),
                    so_nguoi_dung = r.Users, dang_tat = r.IsActive ? (bool?)null : true,
                }),
            };
        }
        if (!AllowedDefs(c).Any(d => d.Name is "propose_update_allowance" or "propose_allowance"))
            return new { error = "Tài khoản không có quyền thiết lập phụ cấp." };
        var list = await db.Allowances.AsNoTracking().Where(x => x.StoreId == c.StoreId && x.Deleted == null)
            .Select(x => new { x.Id, x.Name, x.Type, x.Amount, x.EmployeeIds, x.ShiftIds, x.MinWorkPercent, x.MinWorkHours, x.IsActive })
            .OrderBy(x => x.Name).Take(100).ToListAsync(ct);
        var found = list.Where(r => q.Length == 0 || VnSearch.Has(r.Name, q)).ToList();
        if (found.Count == 0) return new { ket_qua = list.Count == 0 ? "Cửa hàng chưa có phụ cấp." : "Không thấy phụ cấp — có: " + string.Join(", ", list.Select(r => r.Name)) };
        return new
        {
            ket_qua = found.Select(r => new
            {
                allowance_id = r.Id, ten = r.Name, loai = AllowanceLabel(r.Type), muc = Vnd(r.Amount),
                ap_cho = string.IsNullOrWhiteSpace(r.EmployeeIds) ? "mọi nhân viên" : $"{SplitIds(r.EmployeeIds).Count} nhân viên",
                theo_ca = string.IsNullOrWhiteSpace(r.ShiftIds) ? null : $"{SplitIds(r.ShiftIds).Count} ca",
                dieu_kien = r.MinWorkPercent > 0 ? $"làm ≥ {r.MinWorkPercent:0.#}% ca" : r.MinWorkHours > 0 ? $"làm ≥ {r.MinWorkHours:0.#} giờ" : null,
                dang_tat = r.IsActive ? (bool?)null : true,
            }),
        };
    }

    Task<Pending?> SetupProposalAsync(string tool, Ctx c, Dictionary<string, object?> a, CancellationToken ct) => tool switch
    {
        "propose_shift_plan" => Wrap(ShiftPlanAsync(c, a, ct)),
        "propose_salary_profile" => Wrap(SalaryProfileAsync(c, a, ct)),
        "propose_update_salary_profile" => Wrap(UpdateSalaryProfileAsync(c, a, ct)),
        "propose_assign_salary_profile" => Wrap(AssignSalaryProfileAsync(c, a, ct)),
        "propose_allowance" => Wrap(AllowanceAsync(c, a, ct)),
        "propose_update_allowance" => Wrap(UpdateAllowanceAsync(c, a, ct)),
        _ => Task.FromResult<Pending?>(null),
    };

    static List<Step>? SetupUndoSteps(Pending p, string? docId)
    {
        if (p.Batch || string.IsNullOrEmpty(docId)) return null;
        Step? s = p.Kind switch
        {
            "salary_profile" => new("DELETE", $"/api/Benefits/{docId}", null),
            "allowance" => new("DELETE", $"/api/Allowances/{docId}", null),
            _ => null,
        };
        return s == null ? null : [s];
    }

    // ─── 1. Giờ mở cửa → ca làm ────────────────────────────────────

    async Task<Pending> ShiftPlanAsync(Ctx c, Dictionary<string, object?> a, CancellationToken ct)
    {
        var (week, err) = BranchWeeklyHours.ParseSpoken(S(a, "hours"));
        if (err != null) throw new ActionError(err + " Hỏi lại người dùng giờ mở cửa từng ngày.");
        var stdRaw = await db.AppSettings.AsNoTracking()
            .Where(s => s.StoreId == c.StoreId && s.Key == "standard_work_hours").Select(s => s.Value).FirstOrDefaultAsync(ct);
        var std = double.TryParse(stdRaw, NumberStyles.Any, CultureInfo.InvariantCulture, out var h) && h > 0 ? h : 8;
        var existing = await db.ShiftTemplates.AsNoTracking().Where(s => s.StoreId == c.StoreId)
            .Select(s => new ExistingShift(s.Id, s.Name, s.StartTime, s.EndTime, s.IsActive)).ToListAsync(ct);
        var staff = I(a, "staff_per_shift");
        if (staff is < 0 or > 200) throw new ActionError("Số người mỗi ca không hợp lệ.");
        var plan = ShiftPlanBuilder.Build(week, std, I(a, "shift_count"), I(a, "break_minutes"), T(a, "lunch_from"), T(a, "lunch_to"), existing);
        if (plan.Shifts.Count == 0) throw new ActionError(string.Join(" ", plan.Warnings));

        var warnings = new List<string>(plan.Warnings);
        var steps = new List<Step>();
        var undo = new List<Step?>();
        var canQuota = staff > 0 && Can(c, "WorkSchedule", 'E');
        if (staff > 0 && !canQuota) warnings.Add("Tài khoản không có quyền sửa định mức nhân sự (Lịch làm việc) — bỏ bước số người mỗi ca.");
        var quotaShifts = staff > 0
            ? (await db.ShiftStaffingQuotas.AsNoTracking().Where(q => q.StoreId == c.StoreId).Select(q => q.ShiftTemplateId).ToListAsync(ct)).ToHashSet()
            : [];
        object Quota(object shiftId, IReadOnlyList<int> days) => new
        {
            shiftTemplateId = shiftId, minEmployees = staff, maxEmployees = staff, warningThreshold = 1,
            dailyQuotas = Enumerable.Range(1, 7).Select(d => new
            {
                dayOfWeek = d, minEmployees = days.Contains(d) ? staff : 0, maxEmployees = days.Contains(d) ? staff : 0,
            }),
        };
        var lines = new List<Line> { new("Giờ mở cửa", BranchWeeklyHours.Describe(week)) };
        foreach (var s in plan.Shifts)
        {
            var desc = $"{BranchWeeklyHours.Hm(s.Start)}–{BranchWeeklyHours.Hm(s.End)}"
                       + (s.LunchStart is { } ls && s.LunchEnd is { } le ? $" · nghỉ trưa {BranchWeeklyHours.Hm(ls)}–{BranchWeeklyHours.Hm(le)}"
                           : s.BreakMinutes > 0 ? $" · nghỉ {s.BreakMinutes} phút" : "")
                       + $" · {BranchWeeklyHours.DaysLabel(s.Days)}"
                       + (staff > 0 ? $" · {staff} người" : "")
                       + (s.Overnight ? " · qua đêm" : "")
                       + (s.ExistingId != null ? " · ĐÃ CÓ, dùng lại" : "");
            lines.Add(new(s.Name, desc));
            if (s.ExistingId is Guid id)
            {
                if (canQuota && !quotaShifts.Contains(id))
                {
                    steps.Add(new("POST", "/api/WorkSchedules/staffing-quotas", J(Quota(id, s.Days)), Label: s.Name + " – số người"));
                    undo.Add(null);
                }
                else if (canQuota) warnings.Add($"Ca «{s.Name}» đã có định mức người — giữ nguyên, sửa ở Lịch làm việc nếu cần.");
                continue;
            }
            steps.Add(new("POST", "/api/shifts/templates", J(new
            {
                name = s.Name,
                startTime = BranchWeeklyHours.Hm(s.Start) + ":00",
                endTime = BranchWeeklyHours.Hm(s.End) + ":00",
                breakTimeMinutes = s.BreakMinutes,
                lunchBreakStartTime = s.LunchStart is { } a1 ? BranchWeeklyHours.Hm(a1) + ":00" : null,
                lunchBreakEndTime = s.LunchEnd is { } a2 ? BranchWeeklyHours.Hm(a2) + ":00" : null,
                shiftType = s.ShiftType,
                description = "Trợ lý AI tạo theo giờ mở cửa (" + BranchWeeklyHours.DaysLabel(s.Days) + ")",
                isActive = true,
            }), Label: s.Name));
            // Xóa ca vừa tạo cũng xóa định mức người của ca đó.
            undo.Add(new("DELETE", "/api/shifts/templates/{id}", null));
            if (canQuota)
            {
                steps.Add(new("POST", "/api/WorkSchedules/staffing-quotas", J(Quota("{prev}", s.Days)), Label: s.Name + " – số người"));
                undo.Add(null);
            }
        }
        lines.Add(new("Cách chia", plan.Explanation));

        // Lưu giờ mở cửa vào chi nhánh (giờ chung = khung nhiều ngày nhất; ngày khác giờ ghi theo thứ).
        if (S(a, "save_branch_hours")?.ToLowerInvariant() is not ("false" or "0" or "no"))
        {
            if (!Can(c, "Branch", 'E')) warnings.Add("Không lưu giờ mở cửa vào chi nhánh: tài khoản không có quyền sửa chi nhánh.");
            else if (await PickHoursBranchAsync(c, S(a, "branch"), ct) is not { } br)
                warnings.Add("Không lưu giờ mở cửa: cửa hàng chưa có chi nhánh.");
            else
            {
                var cur = await db.Branches.AsNoTracking().Where(b => b.Id == br.Id)
                    .Select(b => new { b.OpenTime, b.CloseTime, b.WeeklyHoursJson }).FirstAsync(ct);
                var main = week.Where(d => !d.Closed).GroupBy(d => (d.Open, d.Close)).OrderByDescending(g => g.Count()).First().Key;
                // Chỉ ghi những ngày khác giờ chung (ngày nghỉ, ngày đóng muộn…).
                var special = week.Where(d => d.Closed || d.Open != main.Open || d.Close != main.Close).ToList();
                var weekly = special.Count == 0 ? null : BranchWeeklyHours.Serialize(special);
                if (cur.OpenTime != main.Open || cur.CloseTime != main.Close || (cur.WeeklyHoursJson ?? "") != (weekly ?? ""))
                {
                    var path = $"/api/branches/{br.Id}";
                    steps.Add(new("PUT", path, J(new
                    {
                        openTime = BranchWeeklyHours.Hm(main.Open!.Value) + ":00", closeTime = BranchWeeklyHours.Hm(main.Close!.Value) + ":00",
                        weeklyHoursJson = weekly ?? "",
                    }), Label: "Giờ mở cửa " + br.Name, MergeFrom: path));
                    // Dictionary để giữ null (J bỏ thuộc tính null) — chi nhánh chưa có giờ thì hoàn tác về trống.
                    undo.Add(new("PUT", path, J(new Dictionary<string, object?>
                    {
                        ["openTime"] = cur.OpenTime is { } o ? BranchWeeklyHours.Hm(o) + ":00" : null,
                        ["closeTime"] = cur.CloseTime is { } cl ? BranchWeeklyHours.Hm(cl) + ":00" : null,
                        ["weeklyHoursJson"] = cur.WeeklyHoursJson ?? "",
                    }), MergeFrom: path));
                    lines.Add(new("Lưu giờ mở cửa", br.Name));
                }
            }
        }
        if (steps.Count == 0)
            throw new ActionError("Các ca này đã có sẵn (" + string.Join(", ", plan.Shifts.Select(s => s.Name))
                                  + ") — không cần tạo thêm. Muốn xếp nhân viên vào ca thì dùng propose_assign_shift.");
        if (plan.Shifts.Any(s => s.ExistingId == null))
            warnings.Add("Mốc trễ / về sớm / tăng ca để mặc định như form tạo ca (cho trễ 5 phút, tăng ca sau 30 phút) — chỉnh sau ở Thiết lập SBOX › Ca làm việc.");
        return New(c, "shift_plan", "Tạo ca theo giờ mở cửa", lines, "POST", steps[0].Path, null, "ShiftSetup", warnings) with
        {
            Steps = steps, Batch = true, BatchUndo = undo,
        };
    }

    async Task<BranchStockService.BranchInfo?> PickHoursBranchAsync(Ctx c, string? name, CancellationToken ct)
    {
        var (all, hq, allowed, current) = await BranchCtxAsync(c, ct);
        if (allowed != null) all = all.Where(b => allowed.Contains(b.Id)).ToList();
        if (all.Count == 0) return null;
        if (!string.IsNullOrWhiteSpace(name)) return PickBranch(all, name, "");
        return all.FirstOrDefault(b => b.Id == current) ?? all.FirstOrDefault(b => b.Id == hq) ?? all.FirstOrDefault(b => b.IsHeadquarter) ?? all[0];
    }

    // ─── 2. Hồ sơ lương ────────────────────────────────────────────

    static string RateLabel(SalaryRateType t) => t switch
    {
        SalaryRateType.Hourly => "lương giờ", SalaryRateType.Monthly => "lương tháng", SalaryRateType.Daily => "lương ngày", _ => "lương theo ca",
    };

    static string RateUnit(SalaryRateType t) => t switch
    {
        SalaryRateType.Hourly => "/giờ", SalaryRateType.Monthly => "/tháng", SalaryRateType.Daily => "/ngày", _ => "/ca",
    };

    static SalaryRateType ParseRateType(string? s) => VnSearch.FoldText(s) switch
    {
        "month" or "monthly" or "thang" or "luong thang" => SalaryRateType.Monthly,
        "day" or "daily" or "ngay" or "luong ngay" => SalaryRateType.Daily,
        "hour" or "hourly" or "gio" or "luong gio" => SalaryRateType.Hourly,
        "shift" or "ca" or "theo ca" or "luong ca" => SalaryRateType.Shift,
        _ => throw new ActionError($"Kiểu lương «{s}» không rõ — month | day | hour | shift."),
    };

    static int? ParseInsurance(string? s) => VnSearch.FoldText(s) switch
    {
        "" => null,
        "none" or "khong" or "khong dong" or "0" => 0,
        "base" or "co ban" or "luong co ban" or "1" => 1,
        "min_wage" or "toi thieu vung" or "luong toi thieu vung" or "3" => 3,
        "custom" or "tu nhap" or "4" => 4,
        _ => throw new ActionError($"Cách đóng bảo hiểm «{s}» không rõ — none | base | min_wage | custom."),
    };

    static string InsuranceLabel(int? t, decimal? salary) => t switch
    {
        null or 0 => "không đóng",
        1 => "theo lương cơ bản",
        2 => "theo lương cơ bản + hoàn thành",
        3 => "theo lương tối thiểu vùng",
        _ => "mức " + Vnd(salary ?? 0),
    };

    static decimal? Num(Dictionary<string, object?> a, string k)
    {
        var s = S(a, k);
        if (s == null) return null;
        return decimal.TryParse(s.Replace(',', '.'), NumberStyles.Any, CultureInfo.InvariantCulture, out var v) ? v
            : throw new ActionError($"«{s}» không phải số.");
    }

    static void CheckOt(decimal? v, string label)
    {
        if (v is { } x && (x < 1 || x > 10)) throw new ActionError($"Hệ số tăng ca {label} ×{x:0.##} không hợp lệ (1–10).");
    }

    /// <summary>«auto» → (Auto, null); «26» → (Fixed26 / FixedCustom, 26).</summary>
    static (string Mode, int? Days)? StdDays(string? s)
    {
        if (s == null) return null;
        if (VnSearch.FoldText(s) is "auto" or "tu dong" or "theo thang") return ("Auto", null);
        if (!int.TryParse(s.Trim(), out var n) || n is < 1 or > 31) throw new ActionError($"Công chuẩn «{s}» không hợp lệ — «auto» hoặc 1–31.");
        return (n is >= 25 and <= 28 ? "Fixed" + n : "FixedCustom", n);
    }

    async Task<Pending> SalaryProfileAsync(Ctx c, Dictionary<string, object?> a, CancellationToken ct)
    {
        var name = S(a, "name")!;
        if (await db.Benefits.AnyAsync(b => b.StoreId == c.StoreId && b.Deleted == null && b.Name == name, ct))
            throw new ActionError($"Đã có hồ sơ lương «{name}» — dùng propose_update_salary_profile để sửa.");
        var type = ParseRateType(S(a, "rate_type"));
        var rate = Money(a, "rate");
        var std = StdDays(S(a, "standard_days"));
        var otW = Num(a, "ot_weekday"); var otR = Num(a, "ot_weekend"); var otH = Num(a, "ot_holiday");
        CheckOt(otW, "ngày thường"); CheckOt(otR, "ngày nghỉ"); CheckOt(otH, "ngày lễ");
        var ins = ParseInsurance(S(a, "insurance"));
        var insSalary = S(a, "insurance_salary") == null ? (decimal?)null : Money(a, "insurance_salary");
        if (ins == 4 && insSalary == null) throw new ActionError("Đóng bảo hiểm theo mức tự nhập thì cần insurance_salary.");
        var completion = S(a, "completion_salary") == null ? (decimal?)null : Money(a, "completion_salary");
        var hours = I(a, "standard_hours");
        var lines = new List<Line> { new("Tên hồ sơ", name), new("Kiểu lương", RateLabel(type)), new("Mức lương", Vnd(rate) + RateUnit(type)) };
        if (type == SalaryRateType.Monthly)
            lines.Add(new("Công chuẩn", std is { Days: { } d } ? $"cố định {d} ngày" : "tự động theo tháng"));
        if (otW != null || otR != null || otH != null)
            lines.Add(new("Hệ số tăng ca", $"ngày thường ×{otW ?? 1.5m:0.##}, ngày nghỉ ×{otR ?? 2m:0.##}, ngày lễ ×{otH ?? 3m:0.##}"));
        lines.Add(new("Bảo hiểm", InsuranceLabel(ins, insSalary)));
        if (completion != null) lines.Add(new("Lương hoàn thành", Vnd(completion.Value) + "/tháng"));
        var warnings = new List<string> { "Hồ sơ mới chưa áp cho ai — gán cho nhân viên bằng «gán hồ sơ lương …»." };
        if (otW is < 1.5m || otR is < 2m || otH is < 3m) warnings.Add("Có hệ số tăng ca thấp hơn luật lao động (1,5 / 2 / 3).");
        return New(c, "salary_profile", "Hồ sơ lương mới", lines, "POST", "/api/Benefits", new
        {
            name, rateType = (int)type, rate, currency = "VND",
            standardWorkMode = type == SalaryRateType.Monthly ? std?.Mode ?? "Auto" : null,
            fixedStandardWorkDays = std?.Days,
            deductIfBelowFixedStandard = S(a, "deduct_below") == null ? (bool?)null : Bool(a, "deduct_below"),
            addIfAboveFixedStandard = S(a, "add_above") == null ? (bool?)null : Bool(a, "add_above"),
            otRateWeekday = otW, otRateWeekend = otR, otRateHoliday = otH,
            hourlyOvertimeType = otW != null || otR != null || otH != null ? 1 : (int?)null,
            socialInsuranceType = ins ?? 0, insuranceSalary = insSalary,
            completionSalary = completion,
            standardHoursPerDay = hours,
            shiftSalaryType = type == SalaryRateType.Shift ? 0 : (int?)null,
            fixedShiftRate = type == SalaryRateType.Shift ? rate : (decimal?)null,
            dailyFixedRate = type == SalaryRateType.Daily ? rate : (decimal?)null,
        }, "SalarySettings", warnings);
    }

    async Task<Pending> UpdateSalaryProfileAsync(Ctx c, Dictionary<string, object?> a, CancellationToken ct)
    {
        var id = G(a, "profile_id") ?? throw new ActionError("Thiếu hồ sơ — gọi find_salary_profiles lấy profile_id.");
        var b = await db.Benefits.AsNoTracking().FirstOrDefaultAsync(x => x.Id == id && x.StoreId == c.StoreId && x.Deleted == null, ct)
                ?? throw new ActionError("Không tìm thấy hồ sơ lương — dùng find_salary_profiles lấy đúng id.");
        var today = DateTime.UtcNow.Date;
        var users = await db.EmployeeBenefits.AsNoTracking()
            .Where(x => x.BenefitId == id && x.Deleted == null && (x.EndDate == null || x.EndDate >= today) && x.Employee.Deleted == null)
            .Select(x => (x.Employee.LastName + " " + x.Employee.FirstName).Trim()).ToListAsync(ct);

        var body = new Dictionary<string, object?>();
        var old = new Dictionary<string, object?>();
        var lines = new List<Line> { new("Hồ sơ", b.Name) };
        void Change<T>(string key, string label, T before, T after, Func<T, string> fmt)
        {
            if (EqualityComparer<T>.Default.Equals(before, after)) return;
            body[key] = after;
            old[key] = before;
            lines.Add(new(label, $"{fmt(before)} → {fmt(after)}"));
        }
        if (S(a, "name") is { } nm)
        {
            if (nm != b.Name && await db.Benefits.AnyAsync(x => x.StoreId == c.StoreId && x.Deleted == null && x.Name == nm && x.Id != id, ct))
                throw new ActionError($"Đã có hồ sơ tên «{nm}».");
            Change("name", "Tên", b.Name, nm, x => x);
        }
        if (S(a, "rate") != null)
        {
            var rate = Money(a, "rate");
            if (b.RateType == SalaryRateType.Shift && b.ShiftSalaryType == 0)
                Change("fixedShiftRate", "Lương mỗi ca", b.FixedShiftRate, (decimal?)rate, x => Vnd(x ?? 0));
            if (b.RateType == SalaryRateType.Daily && b.DailyFixedRate != null)
                Change("dailyFixedRate", "Lương ngày (mức cố định)", b.DailyFixedRate, (decimal?)rate, x => Vnd(x ?? 0));
            Change("rate", "Mức lương", b.Rate, rate, x => Vnd(x) + RateUnit(b.RateType));
        }
        if (StdDays(S(a, "standard_days")) is { } std)
        {
            Change("standardWorkMode", "Công chuẩn", b.StandardWorkMode.ToString(), std.Mode,
                x => x == "Auto" ? "tự động theo tháng" : x == "FixedCustom" ? "cố định (tự nhập)" : "cố định " + x.Replace("Fixed", "") + " ngày");
            if (std.Days != null && std.Mode == "FixedCustom") Change("fixedStandardWorkDays", "Số ngày công chuẩn", b.FixedStandardWorkDays, std.Days, x => x?.ToString() ?? "—");
        }
        if (S(a, "deduct_below") != null)
            Change("deductIfBelowFixedStandard", "Thiếu công trừ lương", b.DeductIfBelowFixedStandard, Bool(a, "deduct_below"), x => x ? "có" : "không");
        if (S(a, "add_above") != null)
            Change("addIfAboveFixedStandard", "Dư công cộng thêm", b.AddIfAboveFixedStandard, Bool(a, "add_above"), x => x ? "có" : "không");
        string Ot(decimal? x) => x is { } v ? $"×{v:0.##}" : "theo thiết lập chung";
        var otW = Num(a, "ot_weekday"); var otR = Num(a, "ot_weekend"); var otH = Num(a, "ot_holiday");
        CheckOt(otW, "ngày thường"); CheckOt(otR, "ngày nghỉ"); CheckOt(otH, "ngày lễ");
        if (otW != null) Change("otRateWeekday", "Tăng ca ngày thường", b.OTRateWeekday, otW, Ot);
        if (otR != null) Change("otRateWeekend", "Tăng ca ngày nghỉ", b.OTRateWeekend, otR, Ot);
        if (otH != null) Change("otRateHoliday", "Tăng ca ngày lễ", b.OTRateHoliday, otH, Ot);
        if ((otW ?? otR ?? otH) != null && b.HourlyOvertimeType == 0)
            Change("hourlyOvertimeType", "Cách tính tăng ca", b.HourlyOvertimeType, (int?)1, x => x == 0 ? "tiền cố định / giờ" : "theo hệ số");
        if (ParseInsurance(S(a, "insurance")) is { } ins)
        {
            var insSalary = S(a, "insurance_salary") == null ? b.InsuranceSalary : Money(a, "insurance_salary");
            if (ins == 4 && insSalary == null) throw new ActionError("Đóng bảo hiểm theo mức tự nhập thì cần insurance_salary.");
            Change("socialInsuranceType", "Bảo hiểm", b.SocialInsuranceType, (int?)ins, x => InsuranceLabel(x, insSalary));
            if (ins == 4) Change("insuranceSalary", "Lương đóng bảo hiểm", b.InsuranceSalary, insSalary, x => Vnd(x ?? 0));
        }
        else if (S(a, "insurance_salary") != null)
            Change("insuranceSalary", "Lương đóng bảo hiểm", b.InsuranceSalary, (decimal?)Money(a, "insurance_salary"), x => Vnd(x ?? 0));
        if (S(a, "completion_salary") != null)
            Change("completionSalary", "Lương hoàn thành", b.CompletionSalary, (decimal?)Money(a, "completion_salary"), x => Vnd(x ?? 0) + "/tháng");
        if (I(a, "standard_hours") is { } hrs)
        {
            if (hrs is < 1 or > 24) throw new ActionError("Giờ công chuẩn không hợp lệ.");
            Change("standardHoursPerDay", "Giờ công chuẩn / ngày", b.StandardHoursPerDay, (int?)hrs, x => x?.ToString() ?? "theo thiết lập chung");
        }
        if (body.Count == 0) throw new ActionError("Không có gì thay đổi so với hồ sơ hiện tại.");
        lines.Add(new("Áp cho", users.Count == 0 ? "chưa ai dùng" : $"{users.Count} người: {Names(users)}"));
        var warnings = new List<string>
        {
            "Bảng lương các kỳ CHƯA CHỐT của những người này sẽ tính lại theo mức mới. Kỳ đã chốt giữ nguyên.",
        };
        if (otW is < 1.5m || otR is < 2m || otH is < 3m) warnings.Add("Có hệ số tăng ca thấp hơn luật lao động (1,5 / 2 / 3).");
        var path = $"/api/Benefits/{id}";
        return New(c, "update_salary_profile", "Sửa hồ sơ lương", lines, "PUT", path, body, "SalarySettings", warnings) with
        {
            MergeFrom = path,
            Risk = "high",
            // Hoàn tác = ghi lại đúng các giá trị cũ của những trường vừa đổi.
            Undo = [new("PUT", path, J(old), MergeFrom: path)],
        };
    }

    async Task<Pending> AssignSalaryProfileAsync(Ctx c, Dictionary<string, object?> a, CancellationToken ct)
    {
        var id = G(a, "profile_id") ?? throw new ActionError("Thiếu hồ sơ — gọi find_salary_profiles lấy profile_id.");
        var b = await db.Benefits.AsNoTracking().Where(x => x.Id == id && x.StoreId == c.StoreId && x.Deleted == null)
                    .Select(x => new { x.Name, x.RateType, x.Rate, x.IsActive }).FirstOrDefaultAsync(ct)
                ?? throw new ActionError("Không tìm thấy hồ sơ lương — dùng find_salary_profiles lấy đúng id.");
        if (!b.IsActive) throw new ActionError($"Hồ sơ «{b.Name}» đang tắt — bật lại ở Thiết lập lương trước.");
        var emps = await ScopedEmployeesAsync(c, IdList(a, "employee_ids"), ct);
        if (emps.Count > 100) throw new ActionError("Gán tối đa 100 người một lần.");
        var now = AiAssistantVnTime.NowVn();
        var from = D(a, "effective_date") ?? new DateTime(now.Year, now.Month, 1);
        var today = DateTime.UtcNow.Date;
        var ids = emps.Select(e => e.Id).ToList();
        var current = await db.EmployeeBenefits.AsNoTracking()
            .Where(x => ids.Contains(x.EmployeeId) && x.Deleted == null && (x.EndDate == null || x.EndDate >= today))
            .Select(x => new { x.EmployeeId, x.BenefitId, x.Benefit.Name }).ToListAsync(ct);
        var steps = new List<Step>();
        var skipped = new List<string>();
        var changes = new List<string>();
        foreach (var e in emps)
        {
            var cur = current.Where(x => x.EmployeeId == e.Id).ToList();
            if (cur.Any(x => x.BenefitId == id)) { skipped.Add(e.Name); continue; }
            changes.Add(cur.Count > 0 ? $"{e.Name} ({string.Join(", ", cur.Select(x => x.Name))} → {b.Name})" : e.Name);
            steps.Add(new("POST", "/api/Benefits/assign",
                J(new { employeeId = e.Id, benefitId = id, effectiveDate = from.ToString("yyyy-MM-dd"), notes = "Gán qua Trợ lý AI" }),
                Label: e.Name));
        }
        if (steps.Count == 0) throw new ActionError($"Những người này đã dùng hồ sơ «{b.Name}».");
        var warnings = new List<string>
        {
            $"Lương từ {from:dd/MM/yyyy} của những người này tính theo hồ sơ «{b.Name}» (kỳ chưa chốt tính lại). Không hoàn tác bằng nút — đổi lại ở Thiết lập lương.",
        };
        if (skipped.Count > 0) warnings.Add("Đã dùng hồ sơ này, bỏ qua: " + Names(skipped));
        if (from < new DateTime(now.Year, now.Month, 1)) warnings.Add("Ngày áp dụng thuộc tháng trước — bảng lương tháng trước (nếu chưa chốt) cũng đổi.");
        List<Line> lines =
        [
            new("Hồ sơ", $"{b.Name} ({Vnd(b.Rate)}{RateUnit(b.RateType)})"), new("Nhân viên", Names(changes, 8)),
            new("Áp dụng từ", from.ToString("dd/MM/yyyy")), new("Số người", $"{steps.Count}"),
        ];
        return New(c, "assign_salary_profile", "Gán hồ sơ lương", lines, "POST", steps[0].Path, null, "SalarySettings", warnings) with
        {
            Steps = steps, Batch = true, BatchUndo = steps.Select(_ => (Step?)null).ToList(), Risk = "high",
        };
    }

    // ─── 3. Phụ cấp ────────────────────────────────────────────────

    static AllowanceType ParseAllowanceType(string? s) => VnSearch.FoldText(s) switch
    {
        "" or "fixed" or "monthly" or "co dinh" or "thang" => AllowanceType.Fixed,
        "daily" or "ngay" or "theo ngay" or "ngay cong" => AllowanceType.Daily,
        "hourly" or "gio" or "theo gio" => AllowanceType.Hourly,
        "per_shift" or "shift" or "ca" or "theo ca" => AllowanceType.PerShift,
        "per_event" or "event" or "lan" or "theo lan" => AllowanceType.PerEvent,
        _ => throw new ActionError($"Loại phụ cấp «{s}» không rõ — fixed | daily | hourly | per_shift | per_event."),
    };

    static string AllowanceLabel(AllowanceType t) => t switch
    {
        AllowanceType.Fixed => "cố định mỗi tháng", AllowanceType.Daily => "theo ngày công", AllowanceType.Hourly => "theo giờ làm",
        AllowanceType.PerShift => "theo ca", _ => "theo lần",
    };

    static string AllowanceUnit(AllowanceType t) => t switch
    {
        AllowanceType.Fixed => "/tháng", AllowanceType.Daily => "/ngày công", AllowanceType.Hourly => "/giờ", AllowanceType.PerShift => "/ca", _ => "/lần",
    };

    static List<string> SplitIds(string? raw) =>
        (raw ?? "").Replace("[", "").Replace("]", "").Replace("\"", "")
            .Split([',', ';', ' '], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList();

    async Task<(List<Guid> Ids, string Label)> ShiftListAsync(Ctx c, Dictionary<string, object?> a, CancellationToken ct)
    {
        var ids = IdList(a, "shift_ids");
        if (ids.Count == 0) return ([], "mọi ca");
        var names = await db.ShiftTemplates.AsNoTracking().Where(s => s.StoreId == c.StoreId && ids.Contains(s.Id))
            .Select(s => s.Name).ToListAsync(ct);
        if (names.Count != ids.Count) throw new ActionError("Có ca không thuộc cửa hàng — dùng find_shift_templates lấy đúng id.");
        return (ids, string.Join(", ", names));
    }

    async Task<Pending> AllowanceAsync(Ctx c, Dictionary<string, object?> a, CancellationToken ct)
    {
        var name = S(a, "name")!;
        if (await db.Allowances.AnyAsync(x => x.StoreId == c.StoreId && x.Deleted == null && x.Name == name, ct))
            throw new ActionError($"Đã có phụ cấp «{name}» — dùng propose_update_allowance để sửa.");
        var type = ParseAllowanceType(S(a, "type"));
        var amount = Money(a, "amount");
        var empIds = IdList(a, "employee_ids");
        var emps = empIds.Count == 0 ? [] : await ScopedEmployeesAsync(c, empIds, ct);
        var (shiftIds, shiftLabel) = await ShiftListAsync(c, a, ct);
        var pct = Num(a, "min_work_percent");
        var hrs = Num(a, "min_work_hours");
        if (pct is < 0 or > 100) throw new ActionError("Điều kiện % thời gian ca phải từ 0 đến 100.");
        var lines = new List<Line>
        {
            new("Tên", name), new("Mức", Vnd(amount) + AllowanceUnit(type)), new("Loại", AllowanceLabel(type)),
            new("Áp cho", emps.Count == 0 ? "mọi nhân viên" : Names(emps.Select(e => e.Name))),
        };
        if (shiftIds.Count > 0) lines.Add(new("Ca", shiftLabel));
        if (pct > 0) lines.Add(new("Điều kiện", $"làm tối thiểu {pct:0.#}% thời gian ca"));
        else if (hrs > 0) lines.Add(new("Điều kiện", $"làm tối thiểu {hrs:0.#} giờ"));
        var warnings = new List<string>();
        if (type == AllowanceType.PerEvent) warnings.Add("Phụ cấp theo lần KHÔNG tự cộng vào lương — mỗi lần phát sinh phải lập phiếu thưởng.");
        warnings.Add("Bảng lương các kỳ chưa chốt sẽ cộng phụ cấp này.");
        return New(c, "allowance", "Phụ cấp mới", lines, "POST", "/api/Allowances", new
        {
            name, type = (int)type, amount, currency = "VND",
            isTaxable = S(a, "taxable") == null || Bool(a, "taxable"),
            isInsuranceApplicable = Bool(a, "insurance"),
            employeeIds = emps.Count == 0 ? null : emps.Select(e => e.Id.ToString()).ToList(),
            shiftIds = shiftIds.Count == 0 ? null : shiftIds.Select(x => x.ToString()).ToList(),
            minWorkPercent = pct > 0 ? pct : null, minWorkHours = hrs > 0 ? hrs : null,
        }, "Allowance", warnings);
    }

    async Task<Pending> UpdateAllowanceAsync(Ctx c, Dictionary<string, object?> a, CancellationToken ct)
    {
        var id = G(a, "allowance_id") ?? throw new ActionError("Thiếu phụ cấp — gọi find_allowances lấy allowance_id.");
        var x = await db.Allowances.AsNoTracking().FirstOrDefaultAsync(r => r.Id == id && r.StoreId == c.StoreId && r.Deleted == null, ct)
                ?? throw new ActionError("Không tìm thấy phụ cấp — dùng find_allowances lấy đúng id.");
        var body = new Dictionary<string, object?>();
        var old = new Dictionary<string, object?>();
        var lines = new List<Line> { new("Phụ cấp", x.Name) };
        void Change<T>(string key, string label, T before, T after, Func<T, string> fmt, object? oldJson = null, object? newJson = null)
        {
            if (EqualityComparer<T>.Default.Equals(before, after)) return;
            body[key] = newJson ?? after;
            old[key] = oldJson ?? before;
            lines.Add(new(label, $"{fmt(before)} → {fmt(after)}"));
        }
        if (S(a, "name") is { } nm) Change("name", "Tên", x.Name, nm, v => v);
        if (S(a, "amount") != null) Change("amount", "Mức", x.Amount, Money(a, "amount"), v => Vnd(v) + AllowanceUnit(x.Type));
        if (S(a, "type") != null)
        {
            var t = ParseAllowanceType(S(a, "type"));
            Change("type", "Loại", x.Type, t, AllowanceLabel, (int)x.Type, (int)t);
        }
        var oldEmp = SplitIds(x.EmployeeIds);
        if (S(a, "employee_ids") is { } empRaw)
        {
            List<string> next = [];
            var label = "mọi nhân viên";
            if (VnSearch.FoldText(empRaw) is not ("all" or "tat ca" or "moi nguoi"))
            {
                var emps = await ScopedEmployeesAsync(c, IdList(a, "employee_ids"), ct);
                next = emps.Select(e => e.Id.ToString()).ToList();
                label = Names(emps.Select(e => e.Name));
            }
            var oldLabel = oldEmp.Count == 0 ? "mọi nhân viên" : $"{oldEmp.Count} nhân viên";
            if (!next.OrderBy(v => v).SequenceEqual(oldEmp.OrderBy(v => v), StringComparer.OrdinalIgnoreCase))
            {
                body["employeeIds"] = next.Count == 0 ? null : next;
                old["employeeIds"] = oldEmp.Count == 0 ? null : oldEmp;
                lines.Add(new("Áp cho", $"{oldLabel} → {label}"));
            }
        }
        var oldShift = SplitIds(x.ShiftIds);
        if (S(a, "shift_ids") is { } shRaw)
        {
            List<string> next = [];
            var label = "mọi ca";
            if (VnSearch.FoldText(shRaw) is not ("all" or "tat ca" or "moi ca"))
            {
                var (ids, l) = await ShiftListAsync(c, a, ct);
                next = ids.Select(v => v.ToString()).ToList();
                label = l;
            }
            if (!next.OrderBy(v => v).SequenceEqual(oldShift.OrderBy(v => v), StringComparer.OrdinalIgnoreCase))
            {
                body["shiftIds"] = next.Count == 0 ? null : next;
                old["shiftIds"] = oldShift.Count == 0 ? null : oldShift;
                lines.Add(new("Ca", $"{(oldShift.Count == 0 ? "mọi ca" : $"{oldShift.Count} ca")} → {label}"));
            }
        }
        string Cond(decimal? v, string unit) => v is > 0 ? $"≥ {v:0.#}{unit}" : "không điều kiện";
        if (Num(a, "min_work_percent") is { } p)
        {
            if (p is < 0 or > 100) throw new ActionError("Điều kiện % thời gian ca phải từ 0 đến 100.");
            Change("minWorkPercent", "Điều kiện % ca", x.MinWorkPercent, p > 0 ? p : (decimal?)null, v => Cond(v, "%"));
        }
        if (Num(a, "min_work_hours") is { } hh)
            Change("minWorkHours", "Điều kiện số giờ", x.MinWorkHours, hh > 0 ? hh : (decimal?)null, v => Cond(v, " giờ"));
        if (S(a, "active") != null) Change("isActive", "Trạng thái", x.IsActive, Bool(a, "active"), v => v ? "đang dùng" : "ngừng");
        if (body.Count == 0) throw new ActionError("Không có gì thay đổi so với phụ cấp hiện tại.");
        var path = $"/api/Allowances/{x.Id}";
        return New(c, "update_allowance", "Sửa phụ cấp", lines, "PUT", path, body, "Allowance",
            ["Bảng lương các kỳ chưa chốt tính lại theo phụ cấp mới."]) with
        {
            MergeFrom = path,
            Undo = [new("PUT", path, J(old), MergeFrom: path)],
        };
    }
}
