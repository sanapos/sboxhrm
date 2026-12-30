using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Services;

public record StoreSetupSeedResult(
    string Message,
    bool DepartmentsSeeded,
    bool ShiftsSeeded,
    bool HolidaysSeeded,
    bool PenaltySeeded,
    bool AllowancesSeeded,
    bool RolePermissionsSeeded = false,
    bool BranchSeeded = false);

public record StoreSetupDeleteResult(
    string Message,
    int DepartmentsDeleted,
    int ShiftTemplatesDeleted,
    int HolidaysDeleted,
    int AllowancesDeleted,
    int PenaltySettingsDeleted);

/// <summary>
/// Mẫu thiết lập (phòng ban, ca, phạt, thưởng/phụ cấp, ngày lễ) khi tạo cửa hàng hoặc từ Cài đặt.
/// </summary>
public static class StoreDefaultSetupSeeder
{
    public static readonly string[] SetupCreatedByMarkers = ["Register", "StoreSetup"];

    private static readonly string[] DefaultSeedRoles =
    [
        nameof(Roles.Admin),
        nameof(Roles.Director),
        nameof(Roles.Accountant),
        nameof(Roles.DepartmentHead),
        nameof(Roles.Manager),
        nameof(Roles.Employee),
        nameof(Roles.Cashier),
        nameof(Roles.Waiter),
        nameof(Roles.Kitchen),
        nameof(Roles.User),
    ];
    private static readonly (string Code, string Name, string Description, int SortOrder)[] DepartmentTemplates =
    [
        ("GD", "Giám đốc", "Ban lãnh đạo / điều hành", 1),
        ("KT", "Kế toán", "Tài chính, kế toán", 2),
        ("NS", "Nhân sự", "Quản lý nhân sự, tuyển dụng", 3),
        ("MKT", "Marketing", "Truyền thông, marketing", 4),
        ("KY", "Kỹ thuật", "Kỹ thuật, IT, bảo trì", 5),
        ("SX", "Sản xuất", "Sản xuất, vận hành", 6),
    ];

    private static readonly (string Name, string Code, TimeSpan Start, TimeSpan End, int BreakMin, string ShiftType)[] ShiftTemplates =
    [
        ("Ca hành chính", "HC", new TimeSpan(8, 0, 0), new TimeSpan(17, 0, 0), 60, "HanhChinh"),
        ("Ca sáng", "CS", new TimeSpan(6, 0, 0), new TimeSpan(14, 0, 0), 30, "HanhChinh"),
        ("Ca chiều", "CC", new TimeSpan(14, 0, 0), new TimeSpan(22, 0, 0), 30, "HanhChinh"),
        ("Ca đêm", "CD", new TimeSpan(22, 0, 0), new TimeSpan(6, 0, 0), 30, "QuaDem"),
    ];

    private static readonly (string Name, string? Code, AllowanceType Type, decimal Amount, int Order)[] AllowanceTemplates =
    [
        ("Phụ cấp ăn ca", "PC_AN", AllowanceType.Daily, 35_000, 1),
        ("Phụ cấp đi lại", "PC_XE", AllowanceType.Fixed, 300_000, 2),
        ("Thưởng chuyên cần", "TH_CC", AllowanceType.Fixed, 500_000, 3),
        ("Thưởng hiệu suất", "TH_HS", AllowanceType.PerEvent, 1_000_000, 4),
    ];

    public static async Task SeedDepartmentsIfEmptyAsync(
        IRepository<Department> departmentRepository,
        Guid storeId,
        string createdBy = "StoreSetup",
        CancellationToken cancellationToken = default)
    {
        var existing = await departmentRepository.GetSingleAsync(
            d => d.StoreId == storeId,
            cancellationToken: cancellationToken);
        if (existing != null)
            return;

        var now = DateTime.UtcNow;
        var departments = DepartmentTemplates.Select(t => new Department
        {
            Id = Guid.NewGuid(),
            Code = t.Code,
            Name = t.Name,
            Description = t.Description,
            Level = 0,
            SortOrder = t.SortOrder,
            StoreId = storeId,
            HierarchyPath = "/",
            IsActive = true,
            DirectEmployeeCount = 0,
            TotalEmployeeCount = 0,
            CreatedAt = now,
            CreatedBy = createdBy,
        }).ToList();

        await departmentRepository.AddRangeAsync(departments, cancellationToken);
    }

    /// <summary>
    /// Tạo chi nhánh đầu tiên (trụ sở chính) nếu cửa hàng chưa có chi nhánh nào.
    /// </summary>
    public static async Task SeedDefaultBranchIfEmptyAsync(
        IRepository<Branch> branchRepository,
        Guid storeId,
        string storeName,
        string? city = null,
        string? phone = null,
        string createdBy = "StoreSetup",
        CancellationToken cancellationToken = default)
    {
        var existing = await branchRepository.GetSingleAsync(
            b => b.StoreId == storeId && b.Deleted == null,
            cancellationToken: cancellationToken);
        if (existing != null)
            return;

        var name = string.IsNullOrWhiteSpace(storeName)
            ? "Trụ sở chính"
            : storeName.Trim();
        // Giữ tên ngắn nếu store name dài; vẫn gắn mô tả đầy đủ.
        var displayName = name.Length > 200 ? name[..200] : name;

        var branch = new Branch
        {
            Id = Guid.NewGuid(),
            Code = "HQ",
            Name = displayName,
            Description = "Chi nhánh đầu tiên (trụ sở chính) — tạo khi đăng ký cửa hàng",
            Phone = string.IsNullOrWhiteSpace(phone) ? null : phone.Trim(),
            City = string.IsNullOrWhiteSpace(city) ? null : city.Trim(),
            IsHeadquarter = true,
            SortOrder = 0,
            StoreId = storeId,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
            CreatedBy = createdBy,
        };

        await branchRepository.AddAsync(branch, cancellationToken);
    }

    /// <summary>
    /// Ca làm, phụ cấp/thưởng, phạt, ngày lễ — cần owner (ManagerId cho mẫu ca).
    /// </summary>
    public static async Task SeedSettingsIfEmptyAsync(
        Guid storeId,
        Guid ownerId,
        IRepository<ShiftTemplate> shiftTemplateRepository,
        IRepository<Holiday> holidayRepository,
        IRepository<PenaltySetting> penaltySettingRepository,
        IRepository<Allowance> allowanceRepository,
        string createdBy = "StoreSetup",
        CancellationToken cancellationToken = default)
    {
        var now = DateTime.UtcNow;

        await SeedShiftTemplatesIfEmptyAsync(
            shiftTemplateRepository, storeId, ownerId, now, createdBy, cancellationToken);

        await SeedHolidaysIfEmptyAsync(
            holidayRepository, storeId, now, createdBy, cancellationToken);

        await SeedPenaltySettingIfEmptyAsync(
            penaltySettingRepository, storeId, now, createdBy, cancellationToken);

        await SeedAllowancesIfEmptyAsync(
            allowanceRepository, storeId, now, createdBy, cancellationToken);
    }

    static async Task SeedShiftTemplatesIfEmptyAsync(
        IRepository<ShiftTemplate> repository,
        Guid storeId,
        Guid ownerId,
        DateTime now,
        string createdBy,
        CancellationToken cancellationToken)
    {
        var existing = await repository.GetSingleAsync(
            s => s.StoreId == storeId,
            cancellationToken: cancellationToken);
        if (existing != null)
            return;

        var shifts = ShiftTemplates.Select(t => new ShiftTemplate
        {
            Id = Guid.NewGuid(),
            ManagerId = ownerId,
            StoreId = storeId,
            Name = t.Name,
            Code = t.Code,
            StartTime = t.Start,
            EndTime = t.End,
            MaximumAllowedLateMinutes = 15,
            MaximumAllowedEarlyLeaveMinutes = 15,
            BreakTimeMinutes = t.BreakMin,
            // Phải lớn hơn «Tăng ca trước ca» (30) — bằng nhau thì màn Sửa ca báo đỏ, không tính được tăng ca trước ca.
            EarlyCheckInMinutes = 60,
            LateGraceMinutes = 5,
            EarlyLeaveGraceMinutes = 5,
            OvertimeMinutesThreshold = 30,
            EarlyOvertimeMinutesThreshold = 30,
            ShiftType = t.ShiftType,
            Description = "Mẫu mặc định — có thể chỉnh trong Thiết lập ca",
            IsActive = true,
            CreatedAt = now,
            CreatedBy = createdBy,
        }).ToList();

        await repository.AddRangeAsync(shifts, cancellationToken);
    }

    static async Task SeedHolidaysIfEmptyAsync(
        IRepository<Holiday> repository,
        Guid storeId,
        DateTime now,
        string createdBy,
        CancellationToken cancellationToken)
    {
        var existing = await repository.GetSingleAsync(
            h => h.StoreId == storeId,
            cancellationToken: cancellationToken);
        if (existing != null)
            return;

        var year = now.Year;
        var holidays = VietnamHolidays.GetDefaultHolidays(year)
            .Select(h =>
            {
                h.StoreId = storeId;
                h.CreatedAt = now;
                h.CreatedBy = createdBy;
                h.SalaryRate = h.SalaryRate > 0 ? h.SalaryRate : 3.0;
                h.Category = string.IsNullOrWhiteSpace(h.Category)
                    ? "Ngày nghỉ chính thức"
                    : h.Category;
                h.IsActive = true;
                return h;
            })
            .ToList();

        await repository.AddRangeAsync(holidays, cancellationToken);
    }

    static async Task SeedPenaltySettingIfEmptyAsync(
        IRepository<PenaltySetting> repository,
        Guid storeId,
        DateTime now,
        string createdBy,
        CancellationToken cancellationToken)
    {
        var existing = await repository.GetSingleAsync(
            s => s.StoreId == storeId,
            cancellationToken: cancellationToken);
        if (existing != null)
            return;

        var setting = new PenaltySetting
        {
            StoreId = storeId,
            IsActive = true,
            CreatedAt = now,
            CreatedBy = createdBy,
        };

        await repository.AddAsync(setting, cancellationToken);
    }

    static async Task SeedAllowancesIfEmptyAsync(
        IRepository<Allowance> repository,
        Guid storeId,
        DateTime now,
        string createdBy,
        CancellationToken cancellationToken)
    {
        var existing = await repository.GetSingleAsync(
            a => a.StoreId == storeId,
            cancellationToken: cancellationToken);
        if (existing != null)
            return;

        var allowances = AllowanceTemplates.Select(t => new Allowance
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Name = t.Name,
            Code = t.Code,
            Description = "Mẫu mặc định — có thể chỉnh trong Phụ cấp & thưởng",
            Type = t.Type,
            Amount = t.Amount,
            Currency = "VND",
            IsTaxable = true,
            IsInsuranceApplicable = false,
            DisplayOrder = t.Order,
            IsActive = true,
            CreatedAt = now,
            CreatedBy = createdBy,
        }).ToList();

        await repository.AddRangeAsync(allowances, cancellationToken);
    }

    public static async Task<bool> SeedRolePermissionsIfEmptyAsync(
        IRepository<Permission> permissionRepository,
        IRepository<RolePermission> rolePermissionRepository,
        Guid storeId,
        CancellationToken cancellationToken = default,
        IEnumerable<string>? allowedModules = null)
    {
        var existing = await rolePermissionRepository.GetSingleAsync(
            rp => rp.StoreId == storeId && rp.RoleName == nameof(Roles.Employee),
            cancellationToken: cancellationToken);
        if (existing != null)
            return false;

        var modules = await permissionRepository.GetAllAsync(
            orderBy: q => q.OrderBy(p => p.DisplayOrder),
            cancellationToken: cancellationToken);
        if (modules.Count == 0)
            return false;

        var now = DateTime.UtcNow;
        var entries = new List<RolePermission>();
        // Bộ mẫu theo gói cửa hàng (HRM / POS / HRM + POS); chủ cửa hàng luôn toàn quyền.
        var allowed = allowedModules?.ToHashSet(StringComparer.OrdinalIgnoreCase);
        var package = PermissionPresetCatalog.Detect(allowed);
        var defaults = PermissionPresetCatalog.Defaults(package);
        foreach (var roleName in DefaultSeedRoles)
        {
            var preset = roleName != nameof(Roles.Admin) && defaults.TryGetValue(roleName, out var presetId)
                ? PermissionPresetCatalog.Build(presetId)
                : null;
            foreach (var module in modules)
            {
                var (canView, canCreate, canEdit, canDelete, canExport, canApprove) =
                    ModulePermissionDefaults.Get(roleName, module.Module);
                if (preset != null)
                {
                    var f = PermissionPresetCatalog.FlagsFor(preset, module.Module, allowed);
                    (canView, canCreate, canEdit, canDelete, canExport, canApprove) = (f.V, f.C, f.E, f.D, f.X, f.A);
                }
                entries.Add(new RolePermission
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    RoleName = roleName,
                    RoleDisplayName = GetRoleDisplayName(roleName),
                    PermissionId = module.Id,
                    CanView = canView,
                    CanCreate = canCreate,
                    CanEdit = canEdit,
                    CanDelete = canDelete,
                    CanExport = canExport,
                    CanApprove = canApprove,
                    CreatedAt = now,
                    CreatedBy = "StoreSetup",
                });
            }
        }

        await rolePermissionRepository.AddRangeAsync(entries, cancellationToken);
        return true;
    }

    static string GetRoleDisplayName(string roleName) => roleName.ToLowerInvariant() switch
    {
        "admin" => "Quản trị viên",
        "director" => "Giám đốc",
        "accountant" => "Kế toán",
        "departmenthead" => "Trưởng phòng",
        "manager" => "Quản lý",
        "employee" => "Nhân viên",
        "cashier" => "Thu ngân",
        "kitchen" => "Bếp / Bar",
        "user" => "Người dùng",
        _ => roleName
    };

    public static async Task<StoreSetupSeedResult> SeedAllIfEmptyAsync(
        Guid storeId,
        Guid ownerId,
        IRepository<Department> departmentRepository,
        IRepository<ShiftTemplate> shiftTemplateRepository,
        IRepository<Holiday> holidayRepository,
        IRepository<PenaltySetting> penaltySettingRepository,
        IRepository<Allowance> allowanceRepository,
        IRepository<Permission>? permissionRepository = null,
        IRepository<RolePermission>? rolePermissionRepository = null,
        IRepository<Branch>? branchRepository = null,
        string? storeName = null,
        string? city = null,
        string? phone = null,
        string createdBy = "StoreSetup",
        CancellationToken cancellationToken = default)
    {
        var hadDept = await departmentRepository.GetSingleAsync(
            d => d.StoreId == storeId, cancellationToken: cancellationToken) != null;
        var hadShift = await shiftTemplateRepository.GetSingleAsync(
            s => s.StoreId == storeId, cancellationToken: cancellationToken) != null;
        var hadHoliday = await holidayRepository.GetSingleAsync(
            h => h.StoreId == storeId, cancellationToken: cancellationToken) != null;
        var hadPenalty = await penaltySettingRepository.GetSingleAsync(
            s => s.StoreId == storeId, cancellationToken: cancellationToken) != null;
        var hadAllowance = await allowanceRepository.GetSingleAsync(
            a => a.StoreId == storeId, cancellationToken: cancellationToken) != null;
        var hadBranch = branchRepository == null || await branchRepository.GetSingleAsync(
            b => b.StoreId == storeId && b.Deleted == null,
            cancellationToken: cancellationToken) != null;

        await SeedDepartmentsIfEmptyAsync(departmentRepository, storeId, createdBy, cancellationToken);
        if (branchRepository != null)
        {
            await SeedDefaultBranchIfEmptyAsync(
                branchRepository,
                storeId,
                storeName ?? "Trụ sở chính",
                city,
                phone,
                createdBy,
                cancellationToken);
        }
        await SeedSettingsIfEmptyAsync(
            storeId, ownerId,
            shiftTemplateRepository, holidayRepository,
            penaltySettingRepository, allowanceRepository,
            createdBy, cancellationToken);

        var rolePermAdded = false;
        if (permissionRepository != null && rolePermissionRepository != null)
        {
            rolePermAdded = await SeedRolePermissionsIfEmptyAsync(
                permissionRepository, rolePermissionRepository, storeId, cancellationToken);
        }

        var deptAdded = !hadDept && await departmentRepository.GetSingleAsync(
            d => d.StoreId == storeId, cancellationToken: cancellationToken) != null;
        var shiftAdded = !hadShift && await shiftTemplateRepository.GetSingleAsync(
            s => s.StoreId == storeId, cancellationToken: cancellationToken) != null;
        var holidayAdded = !hadHoliday && await holidayRepository.GetSingleAsync(
            h => h.StoreId == storeId, cancellationToken: cancellationToken) != null;
        var penaltyAdded = !hadPenalty && await penaltySettingRepository.GetSingleAsync(
            s => s.StoreId == storeId, cancellationToken: cancellationToken) != null;
        var allowanceAdded = !hadAllowance && await allowanceRepository.GetSingleAsync(
            a => a.StoreId == storeId, cancellationToken: cancellationToken) != null;
        var branchAdded = !hadBranch && branchRepository != null &&
            await branchRepository.GetSingleAsync(
                b => b.StoreId == storeId && b.Deleted == null,
                cancellationToken: cancellationToken) != null;

        if (!deptAdded && !shiftAdded && !holidayAdded && !penaltyAdded && !allowanceAdded &&
            !rolePermAdded && !branchAdded)
        {
            return new StoreSetupSeedResult(
                "Cửa hàng đã có đủ thiết lập. Chỉ thêm phần còn thiếu — không ghi đè dữ liệu hiện có.",
                false, false, false, false, false, false, false);
        }

        var parts = new List<string>();
        if (branchAdded) parts.Add("chi nhánh");
        if (deptAdded) parts.Add("phòng ban");
        if (shiftAdded) parts.Add("ca làm");
        if (allowanceAdded) parts.Add("phụ cấp/thưởng");
        if (penaltyAdded) parts.Add("phạt");
        if (holidayAdded) parts.Add("ngày lễ");
        if (rolePermAdded) parts.Add("phân quyền");

        return new StoreSetupSeedResult(
            parts.Count > 0
                ? $"Đã tạo mẫu thiết lập: {string.Join(", ", parts)}."
                : "Không có mục mới được thêm.",
            deptAdded, shiftAdded, holidayAdded, penaltyAdded, allowanceAdded, rolePermAdded,
            branchAdded);
    }
}
