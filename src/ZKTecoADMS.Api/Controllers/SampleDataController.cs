using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using System.Security.Claims;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Cài đặt dữ liệu mẫu cho cửa hàng mới đăng ký
/// </summary>
[Route("api/[controller]")]
[ApiController]
public class SampleDataController(
    ZKTecoDbContext db,
    UserManager<ApplicationUser> userManager,
    ILogger<SampleDataController> logger) : ControllerBase
{
    /// <summary>
    /// Cài đặt dữ liệu mẫu: 10 nhân viên, 15 ngày dữ liệu đầy đủ các module
    /// </summary>
    [HttpPost("seed/{storeCode}")]
    [AllowAnonymous]
    public async Task<ActionResult<AppResponse<SampleDataResult>>> SeedSampleData(
        string storeCode, CancellationToken ct)
    {
        try
        {
            var store = await FindStoreAsync(storeCode, ct);
            if (store == null)
                return NotFound(AppResponse<SampleDataResult>.Error("Không tìm thấy cửa hàng."));

            var storeId = store.Id;
            // Chưa đăng nhập: chỉ dùng cho màn «Đăng ký xong → cài dữ liệu mẫu» ngay sau khi tạo cửa hàng.
            // Quá 30 phút phải đăng nhập — tránh người lạ biết mã cửa hàng tạo tài khoản demo (mật khẩu cố định).
            var anonymousWindowOk = (DateTime.UtcNow - DateTime.SpecifyKind(store.CreatedAt, DateTimeKind.Utc))
                < TimeSpan.FromMinutes(30);
            var authError = await AuthorizeStoreAccessAsync(storeId, allowAnonymousIfEmpty: anonymousWindowOk);
            if (authError != null)
                return authError;

            var hasEmployees = await db.Employees
                .IgnoreQueryFilters()
                .AnyAsync(e => e.StoreId == storeId, ct);

            var isAuth = User.Identity?.IsAuthenticated == true;
            if (hasEmployees && !isAuth)
                return BadRequest(AppResponse<SampleDataResult>.Error(
                    "Cửa hàng đã có nhân viên. Đăng nhập rồi cài ở Thiết lập SBOX › Dữ liệu mẫu."));

            if (hasEmployees)
            {
                var posOnly = await PosSampleStoreSeeder.SeedAsync(db, storeId, ct);
                var posResult = new SampleDataResult
                {
                    PosProductsCreated = posOnly.Products,
                    PosAreasCreated = posOnly.Areas,
                    PosResourcesCreated = posOnly.Resources,
                    Message = posOnly.Products + posOnly.Areas + posOnly.Resources == 0
                        ? "Cửa hàng đã có hàng. Không thêm mẫu POS trùng tên."
                        : $"Đã thêm mẫu POS theo ngành: {posOnly.Products} hàng, {posOnly.Resources} bàn/ghế/phòng.",
                };
                logger.LogInformation("POS sample seeded for store {Store}: {Msg}", store.Code, posResult.Message);
                return Ok(AppResponse<SampleDataResult>.Success(posResult));
            }

            // Tìm owner user
            var ownerUser = await db.Users
                .FirstOrDefaultAsync(u => u.StoreId == storeId && u.Role == nameof(Roles.Admin), ct);
            if (ownerUser == null)
                return BadRequest(AppResponse<SampleDataResult>.Error("Không tìm thấy tài khoản quản lý."));

            var ownerId = ownerUser.Id;
            var now = DateTime.UtcNow;
            var today = now.Date;

            // Sử dụng transaction để đảm bảo tính toàn vẹn dữ liệu
            await using var transaction = await db.Database.BeginTransactionAsync(ct);
            try
            {

            // ══════════════════════════════════════════════
            // 2. TẠO PHÒNG BAN
            // ══════════════════════════════════════════════
            var departments = new List<Department>
            {
                new() { Id = Guid.NewGuid(), Code = "BGD", Name = "Ban Giám Đốc", Description = "Ban lãnh đạo công ty", Level = 0, SortOrder = 1, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), Code = "KD", Name = "Phòng Kinh Doanh", Description = "Bán hàng và chăm sóc khách hàng", Level = 1, SortOrder = 2, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), Code = "KT", Name = "Phòng Kế Toán", Description = "Quản lý tài chính kế toán", Level = 1, SortOrder = 3, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), Code = "NS", Name = "Phòng Nhân Sự", Description = "Quản lý nhân sự và tuyển dụng", Level = 1, SortOrder = 4, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), Code = "SX", Name = "Phòng Sản Xuất", Description = "Sản xuất và gia công", Level = 1, SortOrder = 5, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
            };
            // Đăng ký cửa hàng đã tạo sẵn phòng ban mặc định (KT, NS, SX…) — dùng lại phòng ban trùng mã,
            // trước đây thêm trùng → vi phạm IX_Department_Store_Code, cả lượt cài mẫu bị hủy (500).
            var existingDepts = await db.Departments.IgnoreQueryFilters()
                .Where(d => d.StoreId == storeId)
                .ToListAsync(ct);
            var deptsCreated = 0;
            for (var i = 0; i < departments.Count; i++)
            {
                var same = existingDepts.FirstOrDefault(d => string.Equals(d.Code, departments[i].Code, StringComparison.OrdinalIgnoreCase));
                if (same != null)
                {
                    departments[i] = same;
                    continue;
                }
                db.Departments.Add(departments[i]);
                deptsCreated++;
            }

            // ══════════════════════════════════════════════
            // 3. TẠO TÀI KHOẢN NHÂN VIÊN (10 người)
            // ══════════════════════════════════════════════
            var empData = new[]
            {
                ("An",    "Nguyễn Văn", "Nam",  "0901000001", "an",    "NV001", "Giám Đốc",      0, "1990-03-15"),
                ("Bình",  "Trần Thị",   "Nữ",   "0901000002", "binh",  "NV002", "Trưởng phòng KD",1, "1992-07-20"),
                ("Cường", "Lê Hoàng",   "Nam",  "0901000003", "cuong", "NV003", "Nhân viên KD",   1, "1995-01-10"),
                ("Dung",  "Phạm Thị",   "Nữ",   "0901000004", "dung",  "NV004", "Kế toán trưởng", 2, "1991-11-25"),
                ("Em",    "Hoàng Văn",   "Nam",  "0901000005", "em",    "NV005", "Nhân viên KT",   2, "1998-05-08"),
                ("Fương", "Võ Thị",      "Nữ",   "0901000006", "fuong", "NV006", "Trưởng phòng NS",3, "1993-09-12"),
                ("Giang", "Đặng Văn",    "Nam",  "0901000007", "giang", "NV007", "Nhân viên NS",   3, "1997-02-28"),
                ("Hạnh",  "Bùi Thị",     "Nữ",   "0901000008", "hanh",  "NV008", "Quản đốc SX",    4, "1994-06-17"),
                ("Khang", "Ngô Văn",     "Nam",  "0901000009", "khang", "NV009", "Công nhân SX",    4, "1996-08-03"),
                ("Lan",   "Mai Thị",     "Nữ",   "0901000010", "lan",   "NV010", "Công nhân SX",    4, "1999-12-22"),
            };

            var employees = new List<Employee>();
            var userIds = new List<Guid>();

            foreach (var (firstName, lastName, gender, phone, emailBase, code, position, deptIdx, dob) in empData)
            {
                var userId = Guid.NewGuid();
                var empId = Guid.NewGuid();
                userIds.Add(userId);

                var email = $"{emailBase}-{store.Code}@demo.local";
                // Mã NV chỉ cần duy nhất trong cửa hàng (cột 20 ký tự) — trước ghép thêm mã cửa hàng (tới 20 ký tự)
                // → «NV001-<mã>» quá 20 ký tự, cài mẫu lỗi 500 với mọi mã cửa hàng dài hơn 14 ký tự.
                var empCode = code;
                // Tạo user account
                var user = new ApplicationUser
                {
                    Id = userId,
                    UserName = email,
                    Email = email,
                    PhoneNumber = phone,
                    FirstName = firstName,
                    LastName = lastName,
                    EmailConfirmed = true,
                    PhoneNumberConfirmed = true,
                    CreatedAt = now,
                    StoreId = storeId,
                    Role = deptIdx == 0 ? nameof(Roles.Manager) : nameof(Roles.Employee),
                };
                // Mật khẩu ngẫu nhiên, không ai biết: trước đây mọi cửa hàng cài mẫu đều có tài khoản Quản lý
                // «0901000001 / Demo@123» — ai biết mã cửa hàng là đăng nhập được với quyền Quản lý.
                var randomPassword = $"Sx!{Guid.NewGuid():N}aA9";
                var createResult = await userManager.CreateAsync(user, randomPassword);
                if (!createResult.Succeeded) continue;

                var roleName = deptIdx == 0 ? nameof(Roles.Manager) : nameof(Roles.Employee);
                await userManager.AddToRoleAsync(user, roleName);

                var emp = new Employee
                {
                    Id = empId,
                    EmployeeCode = empCode,
                    FirstName = firstName,
                    LastName = lastName,
                    Gender = gender,
                    DateOfBirth = DateTime.Parse(dob),
                    PhoneNumber = phone,
                    CompanyEmail = email,
                    Department = departments[deptIdx].Name,
                    DepartmentId = departments[deptIdx].Id,
                    Position = position,
                    Level = deptIdx == 0 ? "C-Level" : (position.Contains("Trưởng") || position.Contains("Quản đốc") ? "Senior" : "Junior"),
                    JoinDate = today.AddDays(-30),
                    WorkStatus = EmployeeWorkStatus.Active,
                    EmploymentType = EmploymentType.Monthly,
                    ApplicationUserId = userId,
                    ManagerId = ownerId,
                    StoreId = storeId,
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = "SampleData",
                    BankName = "Vietcombank",
                    BankAccountNumber = $"10200{code[2..]}",
                    BankAccountName = $"{lastName} {firstName}".ToUpperInvariant(),
                };
                employees.Add(emp);
            }
            db.Employees.AddRange(employees);
            await db.SaveChangesAsync(ct);

            // ══════════════════════════════════════════════
            // 4. TẠO CA LÀM VIỆC (ShiftTemplate)
            // ══════════════════════════════════════════════
            var shifts = new List<ShiftTemplate>
            {
                new() { Id = Guid.NewGuid(), ManagerId = ownerId, Name = "Ca sáng", Code = "CS", StartTime = new TimeSpan(8,0,0), EndTime = new TimeSpan(17,0,0), MaximumAllowedLateMinutes = 15, MaximumAllowedEarlyLeaveMinutes = 15, BreakTimeMinutes = 60, ShiftType = "HanhChinh", IsActive = true, StoreId = storeId, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), ManagerId = ownerId, Name = "Ca chiều", Code = "CC", StartTime = new TimeSpan(13,0,0), EndTime = new TimeSpan(21,0,0), MaximumAllowedLateMinutes = 15, MaximumAllowedEarlyLeaveMinutes = 15, BreakTimeMinutes = 30, ShiftType = "HanhChinh", IsActive = true, StoreId = storeId, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), ManagerId = ownerId, Name = "Ca đêm", Code = "CD", StartTime = new TimeSpan(21,0,0), EndTime = new TimeSpan(5,0,0), MaximumAllowedLateMinutes = 15, MaximumAllowedEarlyLeaveMinutes = 15, BreakTimeMinutes = 30, ShiftType = "QuaDem", IsActive = true, StoreId = storeId, CreatedAt = now, CreatedBy = "SampleData" },
            };
            // Đăng ký cửa hàng đã tạo sẵn ca mặc định → dùng lại, trước đây thêm mới nên danh sách có hai «Ca sáng»,
            // hai «Ca chiều», hai «Ca đêm» khác giờ nhau.
            var existingShifts = await db.ShiftTemplates.IgnoreQueryFilters().AsNoTracking()
                .Where(s => s.StoreId == storeId && s.IsActive)
                .OrderBy(s => s.CreatedAt)
                .ToListAsync(ct);
            for (var i = 0; i < shifts.Count; i++)
            {
                if (SameShift(existingShifts, shifts[i]) is { } same)
                    shifts[i] = same;
                else
                    db.ShiftTemplates.Add(shifts[i]);
            }

            // ══════════════════════════════════════════════
            // 5. TẠO BẢNG LƯƠNG (Benefit / Salary Profile)
            // ══════════════════════════════════════════════
            // Nghỉ Chủ nhật: lịch mẫu không xếp ca CN — trống ngày nghỉ tuần thì bảng công / lương tính CN là «vắng»
            // (2 ngày / tuần / NV) trong khi Tổng quan coi là ngày nghỉ.
            var salaryProfiles = new List<Benefit>
            {
                new() { Id = Guid.NewGuid(), Name = "Lương quản lý", RateType = SalaryRateType.Monthly, Rate = 25_000_000, SalaryPerDay = 961_538, StandardWorkMode = StandardWorkMode.Fixed26, MealAllowance = 40_000, TransportAllowance = 500_000, OvertimeMultiplier = 1.5m, WeeklyOffDays = "Sunday", StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), Name = "Lương nhân viên VP", RateType = SalaryRateType.Monthly, Rate = 12_000_000, SalaryPerDay = 461_538, StandardWorkMode = StandardWorkMode.Fixed26, MealAllowance = 30_000, TransportAllowance = 300_000, OvertimeMultiplier = 1.5m, WeeklyOffDays = "Sunday", StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), Name = "Lương công nhân", RateType = SalaryRateType.Daily, Rate = 350_000, SalaryPerDay = 350_000, StandardWorkMode = StandardWorkMode.Fixed26, MealAllowance = 30_000, TransportAllowance = 200_000, OvertimeMultiplier = 1.5m, WeeklyOffDays = "Sunday", StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
            };
            db.Benefits.AddRange(salaryProfiles);

            // Gán bảng lương cho nhân viên
            var empBenefits = new List<EmployeeBenefit>();
            for (int i = 0; i < employees.Count; i++)
            {
                var profileIdx = i == 0 ? 0 : (i < 8 ? 1 : 2); // Quản lý / VP / Công nhân
                empBenefits.Add(new EmployeeBenefit
                {
                    Id = Guid.NewGuid(),
                    EmployeeId = employees[i].Id,
                    BenefitId = salaryProfiles[profileIdx].Id,
                    EffectiveDate = today.AddDays(-30),
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = "SampleData",
                });
            }
            db.EmployeeBenefits.AddRange(empBenefits);

            // ══════════════════════════════════════════════
            // 6. TẠO LỊCH LÀM VIỆC + CA + CHẤM CÔNG (15 ngày)
            // ══════════════════════════════════════════════
            var rng = new Random(42);
            var morningShiftId = shifts[0].Id;
            var allShifts = new List<Shift>();
            var allSchedules = new List<WorkSchedule>();
            var allAttendances = new List<Attendance>();

            // Tạo thiết bị mẫu (cần cho FK AttendanceLogs → Devices)
            var dummyDeviceId = Guid.NewGuid();
            var dummyDeviceInfoId = Guid.NewGuid();
            var dummyDeviceInfo = new DeviceInfo
            {
                Id = dummyDeviceInfoId,
                DeviceId = dummyDeviceId,
                FirmwareVersion = "Ver 6.60 Oct 29 2020",
                EnrolledUserCount = 10,
                FingerprintCount = 0,
                AttendanceCount = 0,
                DeviceIp = "192.168.1.100",
            };
            db.DeviceInfos.Add(dummyDeviceInfo);

            var dummyDevice = new Device
            {
                Id = dummyDeviceId,
                SerialNumber = $"DEMO-{storeCode}",
                DeviceName = "Máy chấm công Demo",
                Description = "Thiết bị mẫu cho dữ liệu demo",
                IpAddress = "192.168.1.100",
                Location = "Sảnh chính",
                DeviceStatus = "Online",
                ManagerId = ownerId,
                OwnerId = ownerId,
                IsClaimed = true,
                ClaimedAt = now,
                DeviceInfoId = dummyDeviceInfoId,
                StoreId = storeId,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = "SampleData",
            };
            db.Devices.Add(dummyDevice);

            // Tạo DeviceUser cho mỗi nhân viên (cần cho FK AttendanceLogs → DeviceUsers)
            var deviceUsers = new List<DeviceUser>();
            var empToDeviceUserId = new Dictionary<Guid, Guid>(); // Employee.Id → DeviceUser.Id
            foreach (var emp in employees)
            {
                var du = new DeviceUser
                {
                    Id = Guid.NewGuid(),
                    Pin = emp.EmployeeCode,
                    Name = $"{emp.LastName} {emp.FirstName}",
                    DeviceId = dummyDeviceId,
                    EmployeeId = emp.Id,
                    GroupId = 1,
                    Privilege = 0,
                    VerifyMode = 15, // Face
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = "SampleData",
                };
                deviceUsers.Add(du);
                empToDeviceUserId[emp.Id] = du.Id;
            }
            db.DeviceUsers.AddRange(deviceUsers);

            for (int dayOffset = -14; dayOffset <= 0; dayOffset++)
            {
                var date = today.AddDays(dayOffset);
                if (date.DayOfWeek == DayOfWeek.Sunday) continue; // Chủ nhật nghỉ

                foreach (var emp in employees)
                {
                    var userId = emp.ApplicationUserId!.Value;
                    var shiftId = Guid.NewGuid();
                    var shiftStart = date.Add(shifts[0].StartTime);
                    var shiftEnd = date.Add(shifts[0].EndTime);

                    // Lịch làm việc
                    allSchedules.Add(new WorkSchedule
                    {
                        Id = Guid.NewGuid(),
                        EmployeeUserId = emp.Id,
                        Date = date,
                        ShiftId = morningShiftId,
                        StartTime = shifts[0].StartTime,
                        EndTime = shifts[0].EndTime,
                        IsDayOff = date.DayOfWeek == DayOfWeek.Saturday && rng.Next(3) == 0,
                        AssignedById = ownerId,
                        StoreId = storeId,
                        IsActive = true,
                        CreatedAt = now,
                        CreatedBy = "SampleData",
                    });

                    // Random chấm công: hầu hết đúng giờ, vài người muộn
                    var lateMinutes = rng.Next(10) < 7 ? 0 : rng.Next(1, 20);
                    var checkInTime = shiftStart.AddMinutes(lateMinutes);
                    var earlyLeave = rng.Next(10) < 8 ? 0 : rng.Next(1, 15);
                    var checkOutTime = shiftEnd.AddMinutes(-earlyLeave);

                    var deviceUserId = empToDeviceUserId[emp.Id];
                    var checkInAtt = new Attendance
                    {
                        Id = Guid.NewGuid(),
                        DeviceId = dummyDeviceId,
                        EmployeeId = deviceUserId, // FK → DeviceUsers.Id
                        PIN = emp.EmployeeCode,
                        VerifyMode = VerifyModes.Face,
                        AttendanceState = AttendanceStates.CheckIn,
                        AttendanceTime = checkInTime,
                        CreatedAt = checkInTime,
                        CreatedBy = "SampleData",
                    };
                    var checkOutAtt = new Attendance
                    {
                        Id = Guid.NewGuid(),
                        DeviceId = dummyDeviceId,
                        EmployeeId = deviceUserId, // FK → DeviceUsers.Id
                        PIN = emp.EmployeeCode,
                        VerifyMode = VerifyModes.Face,
                        AttendanceState = AttendanceStates.CheckOut,
                        AttendanceTime = checkOutTime,
                        CreatedAt = checkOutTime,
                        CreatedBy = "SampleData",
                    };
                    allAttendances.Add(checkInAtt);
                    allAttendances.Add(checkOutAtt);

                    // Tạo ca làm việc (Shift)
                    allShifts.Add(new Shift
                    {
                        Id = shiftId,
                        EmployeeUserId = userId,
                        StartTime = shiftStart,
                        EndTime = shiftEnd,
                        MaximumAllowedLateMinutes = 15,
                        MaximumAllowedEarlyLeaveMinutes = 15,
                        BreakTimeMinutes = shifts[0].BreakTimeMinutes,
                        Status = ShiftStatus.Approved,
                        CheckInAttendanceId = checkInAtt.Id,
                        CheckOutAttendanceId = checkOutAtt.Id,
                        StoreId = storeId,
                        IsActive = true,
                        CreatedAt = now,
                        CreatedBy = "SampleData",
                    });
                }
            }
            db.AttendanceLogs.AddRange(allAttendances);
            db.Shifts.AddRange(allShifts);
            db.WorkSchedules.AddRange(allSchedules);

            // ══════════════════════════════════════════════
            // 7. TẠO ĐƠN NGHỈ PHÉP
            // ══════════════════════════════════════════════
            var leaves = new List<Leave>();
            // Nhân viên 2 (Cường) xin nghỉ phép năm
            if (allShifts.Count > 25)
            {
                leaves.Add(new Leave
                {
                    Id = Guid.NewGuid(),
                    EmployeeUserId = userIds[2],
                    ManagerId = ownerId,
                    Type = LeaveType.AnnualLeave,
                    ShiftId = allShifts[25].Id,
                    StartDate = today.AddDays(-10),
                    EndDate = today.AddDays(-9),
                    IsHalfShift = false,
                    Reason = "Nghỉ phép đi du lịch gia đình",
                    Status = LeaveStatus.Approved,
                    StoreId = storeId,
                    EmployeeId = employees[2].Id,
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = "SampleData",
                });
            }
            // Nhân viên 4 (Em) xin nghỉ ốm 
            if (allShifts.Count > 45)
            {
                leaves.Add(new Leave
                {
                    Id = Guid.NewGuid(),
                    EmployeeUserId = userIds[4],
                    ManagerId = ownerId,
                    Type = LeaveType.SickLeave,
                    ShiftId = allShifts[45].Id,
                    StartDate = today.AddDays(-5),
                    EndDate = today.AddDays(-5),
                    IsHalfShift = true,
                    Reason = "Bị cảm sốt, cần nghỉ ngơi",
                    Status = LeaveStatus.Approved,
                    StoreId = storeId,
                    EmployeeId = employees[4].Id,
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = "SampleData",
                });
            }
            // Nhân viên 6 (Fương) nghỉ việc riêng
            if (allShifts.Count > 60)
            {
                leaves.Add(new Leave
                {
                    Id = Guid.NewGuid(),
                    EmployeeUserId = userIds[5],
                    ManagerId = ownerId,
                    Type = LeaveType.PersonalPaid,
                    ShiftId = allShifts[60].Id,
                    StartDate = today.AddDays(-3),
                    EndDate = today.AddDays(-3),
                    IsHalfShift = false,
                    Reason = "Có việc gia đình cần giải quyết",
                    Status = LeaveStatus.Pending,
                    StoreId = storeId,
                    EmployeeId = employees[5].Id,
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = "SampleData",
                });
            }
            db.Leaves.AddRange(leaves);

            // ══════════════════════════════════════════════
            // 8. TĂNG CA (Overtime)
            // ══════════════════════════════════════════════
            var overtimes = new List<Overtime>
            {
                new() { Id = Guid.NewGuid(), EmployeeUserId = userIds[1], ManagerId = ownerId, Type = OvertimeType.Weekday, Date = today.AddDays(-7), StartTime = new TimeSpan(17,30,0), EndTime = new TimeSpan(20,0,0), PlannedHours = 2.5m, ActualHours = 2.5m, Multiplier = 1.5m, Reason = "Hoàn thành báo cáo doanh số tháng", Status = OvertimeStatus.Approved, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), EmployeeUserId = userIds[7], ManagerId = ownerId, Type = OvertimeType.Weekend, Date = today.AddDays(-6), StartTime = new TimeSpan(8,0,0), EndTime = new TimeSpan(12,0,0), PlannedHours = 4m, ActualHours = 4m, Multiplier = 2.0m, Reason = "Giao hàng gấp cho khách VIP", Status = OvertimeStatus.Completed, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), EmployeeUserId = userIds[8], ManagerId = ownerId, Type = OvertimeType.Weekday, Date = today.AddDays(-2), StartTime = new TimeSpan(17,0,0), EndTime = new TimeSpan(19,30,0), PlannedHours = 2.5m, Multiplier = 1.5m, Reason = "Gia công đơn hàng số 2024-156", Status = OvertimeStatus.Pending, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
            };
            db.Overtimes.AddRange(overtimes);

            // ══════════════════════════════════════════════
            // 9. PHẠT (PenaltyTicket)
            // ══════════════════════════════════════════════
            var penalties = new List<PenaltyTicket>
            {
                new() { Id = Guid.NewGuid(), TicketCode = $"PT-001-{storeCode}", EmployeeId = employees[2].Id, Type = PenaltyTicketType.Late, Status = PenaltyTicketStatus.Approved, Amount = 50_000, ViolationDate = today.AddDays(-12), MinutesLateOrEarly = 18, ShiftStartTime = new TimeSpan(8,0,0), ActualPunchTime = today.AddDays(-12).AddHours(8).AddMinutes(18), PenaltyTier = 1, Description = "Đi trễ 18 phút", StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), TicketCode = $"PT-002-{storeCode}", EmployeeId = employees[8].Id, Type = PenaltyTicketType.EarlyLeave, Status = PenaltyTicketStatus.Approved, Amount = 30_000, ViolationDate = today.AddDays(-8), MinutesLateOrEarly = 12, ShiftEndTime = new TimeSpan(17,0,0), PenaltyTier = 1, Description = "Về sớm 12 phút", StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), TicketCode = $"PT-003-{storeCode}", EmployeeId = employees[9].Id, Type = PenaltyTicketType.ForgotCheck, Status = PenaltyTicketStatus.Pending, Amount = 20_000, ViolationDate = today.AddDays(-4), Description = "Quên chấm công ra ca", StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
            };
            db.PenaltyTickets.AddRange(penalties);

            // ══════════════════════════════════════════════
            // 10. ỨNG LƯƠNG (AdvanceRequest)  
            // ══════════════════════════════════════════════
            var advances = new List<AdvanceRequest>
            {
                new() { Id = Guid.NewGuid(), EmployeeUserId = userIds[8], EmployeeId = employees[8].Id, Amount = 3_000_000, Reason = "Cần tiền gấp sửa xe", RequestDate = today.AddDays(-10), Status = AdvanceRequestStatus.Approved, ApprovedById = ownerId, ApprovedDate = today.AddDays(-9), ForMonth = now.Month, ForYear = now.Year, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), EmployeeUserId = userIds[6], EmployeeId = employees[6].Id, Amount = 2_000_000, Reason = "Đóng tiền học con", RequestDate = today.AddDays(-5), Status = AdvanceRequestStatus.Pending, ForMonth = now.Month, ForYear = now.Year, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
            };
            db.AdvanceRequests.AddRange(advances);

            // ══════════════════════════════════════════════
            // 11. THU CHI (CashTransaction)
            // ══════════════════════════════════════════════
            var incCat = new TransactionCategory { Id = Guid.NewGuid(), Name = "Doanh thu bán hàng", Type = CashTransactionType.Income, Icon = "💰", Color = "#4CAF50", SortOrder = 1, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" };
            var expCat = new TransactionCategory { Id = Guid.NewGuid(), Name = "Chi phí vận hành", Type = CashTransactionType.Expense, Icon = "🏢", Color = "#F44336", SortOrder = 2, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" };
            var salCat = new TransactionCategory { Id = Guid.NewGuid(), Name = "Lương nhân viên", Type = CashTransactionType.Expense, Icon = "👥", Color = "#2196F3", SortOrder = 3, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" };
            db.TransactionCategories.AddRange(incCat, expCat, salCat);

            var transactions = new List<CashTransaction>
            {
                new() { Id = Guid.NewGuid(), TransactionCode = $"TX-001-{storeCode}", Type = CashTransactionType.Income, CategoryId = incCat.Id, Amount = 45_000_000, TransactionDate = today.AddDays(-13), Description = "Thu tiền đơn hàng #2024-150", PaymentMethod = PaymentMethodType.BankTransfer, Status = CashTransactionStatus.Completed, ContactName = "Công ty ABC", StoreId = storeId, CreatedByUserId = ownerId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), TransactionCode = $"TX-002-{storeCode}", Type = CashTransactionType.Income, CategoryId = incCat.Id, Amount = 28_500_000, TransactionDate = today.AddDays(-8), Description = "Thu tiền đơn hàng #2024-155", PaymentMethod = PaymentMethodType.Cash, Status = CashTransactionStatus.Completed, ContactName = "Cửa hàng XYZ", StoreId = storeId, CreatedByUserId = ownerId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), TransactionCode = $"TX-003-{storeCode}", Type = CashTransactionType.Expense, CategoryId = expCat.Id, Amount = 8_500_000, TransactionDate = today.AddDays(-10), Description = "Tiền điện + nước tháng này", PaymentMethod = PaymentMethodType.BankTransfer, Status = CashTransactionStatus.Completed, StoreId = storeId, CreatedByUserId = ownerId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), TransactionCode = $"TX-004-{storeCode}", Type = CashTransactionType.Expense, CategoryId = expCat.Id, Amount = 3_200_000, TransactionDate = today.AddDays(-6), Description = "Mua văn phòng phẩm + mực in", PaymentMethod = PaymentMethodType.Cash, Status = CashTransactionStatus.Completed, StoreId = storeId, CreatedByUserId = ownerId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), TransactionCode = $"TX-005-{storeCode}", Type = CashTransactionType.Expense, CategoryId = salCat.Id, Amount = 65_000_000, TransactionDate = today.AddDays(-1), Description = "Thanh toán lương tháng này", PaymentMethod = PaymentMethodType.BankTransfer, Status = CashTransactionStatus.Pending, StoreId = storeId, CreatedByUserId = ownerId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
            };
            db.CashTransactions.AddRange(transactions);

            // ══════════════════════════════════════════════
            // 12. TRUYỀN THÔNG NỘI BỘ  
            // ══════════════════════════════════════════════
            var comms = new List<InternalCommunication>
            {
                new() { Id = Guid.NewGuid(), StoreId = storeId, Title = "Chào mừng thành viên mới!", Content = "Chào mừng tất cả thành viên gia nhập công ty. Hãy cùng nhau xây dựng môi trường làm việc tốt nhất!", Type = CommunicationType.Announcement, Priority = CommunicationPriority.High, Status = CommunicationStatus.Published, AuthorId = ownerId, AuthorName = $"{ownerUser.LastName} {ownerUser.FirstName}", PublishedAt = now.AddDays(-14), IsPinned = true, ViewCount = 10, LikeCount = 8, CreatedAt = now.AddDays(-14), CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), StoreId = storeId, Title = "Nội quy công ty áp dụng từ tháng này", Content = "Các nội quy mới:\n1. Giờ làm việc: 8:00 - 17:00\n2. Nghỉ trưa: 12:00 - 13:00\n3. Trang phục lịch sự\n4. Không sử dụng điện thoại trong giờ làm việc\n5. Báo cáo trước khi nghỉ phép ít nhất 1 ngày", Type = CommunicationType.Regulation, Priority = CommunicationPriority.Normal, Status = CommunicationStatus.Published, AuthorId = ownerId, AuthorName = $"{ownerUser.LastName} {ownerUser.FirstName}", PublishedAt = now.AddDays(-12), ViewCount = 9, LikeCount = 3, CreatedAt = now.AddDays(-12), CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), StoreId = storeId, Title = "Kế hoạch team building quý 2", Content = "Công ty tổ chức chuyến team building tại Vũng Tàu ngày 15-16 tháng tới. Chi phí do công ty chi trả 100%. Đăng ký tham gia trước ngày 10.", Type = CommunicationType.Event, Priority = CommunicationPriority.Normal, Status = CommunicationStatus.Published, AuthorId = ownerId, AuthorName = $"{ownerUser.LastName} {ownerUser.FirstName}", PublishedAt = now.AddDays(-5), ViewCount = 7, LikeCount = 6, CreatedAt = now.AddDays(-5), CreatedBy = "SampleData" },
            };
            db.InternalCommunications.AddRange(comms);

            // ══════════════════════════════════════════════
            // 13. FEEDBACK / GÓP Ý
            // ══════════════════════════════════════════════
            var feedbacks = new List<Feedback>
            {
                new() { Id = Guid.NewGuid(), SenderEmployeeId = employees[2].Id, IsAnonymous = false, Title = "Đề xuất cải thiện giờ nghỉ trưa", Content = "Em đề xuất kéo dài giờ nghỉ trưa thêm 15 phút để nhân viên có thời gian nghỉ ngơi tốt hơn.", Category = "Suggestion", Status = "Responded", Response = "Cảm ơn góp ý. Ban giám đốc sẽ xem xét áp dụng từ tháng sau.", RespondedByEmployeeId = employees[0].Id, RespondedAt = now.AddDays(-5), StoreId = storeId, IsActive = true, CreatedAt = now.AddDays(-8), CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), SenderEmployeeId = null, IsAnonymous = true, Title = "Máy lạnh phòng sản xuất bị hỏng", Content = "Máy lạnh tầng 2 khu sản xuất đã hỏng 3 ngày, rất nóng ảnh hưởng năng suất. Kính mong ban quản lý sớm sửa chữa.", Category = "Complaint", Status = "Pending", StoreId = storeId, IsActive = true, CreatedAt = now.AddDays(-2), CreatedBy = "SampleData" },
            };
            db.Feedbacks.AddRange(feedbacks);

            // ══════════════════════════════════════════════
            // 14. SẢN XUẤT (Production)
            // ══════════════════════════════════════════════
            var prodGroup = new ProductGroup { Id = Guid.NewGuid(), Name = "Sản phẩm may mặc", Description = "Các sản phẩm may gia công", SortOrder = 1, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" };
            db.ProductGroups.Add(prodGroup);

            var products = new List<ProductItem>
            {
                new() { Id = Guid.NewGuid(), Code = $"SP001-{storeCode}", Name = "Áo sơ mi nam", Unit = "Cái", ProductGroupId = prodGroup.Id, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), Code = $"SP002-{storeCode}", Name = "Quần tây nam", Unit = "Cái", ProductGroupId = prodGroup.Id, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), Code = $"SP003-{storeCode}", Name = "Áo vest nữ", Unit = "Cái", ProductGroupId = prodGroup.Id, StoreId = storeId, IsActive = true, CreatedAt = now, CreatedBy = "SampleData" },
            };
            db.ProductItems.AddRange(products);

            // Sản lượng 15 ngày cho công nhân SX (emp 7, 8, 9)
            var prodEntries = new List<ProductionEntry>();
            for (int dayOffset = -14; dayOffset <= 0; dayOffset++)
            {
                var date = today.AddDays(dayOffset);
                if (date.DayOfWeek == DayOfWeek.Sunday) continue;

                for (int empIdx = 7; empIdx <= 9; empIdx++)
                {
                    var productIdx = rng.Next(products.Count);
                    var qty = 15 + rng.Next(20); // 15-34 sản phẩm/ngày
                    prodEntries.Add(new ProductionEntry
                    {
                        Id = Guid.NewGuid(),
                        EmployeeId = employees[empIdx].Id,
                        ProductItemId = products[productIdx].Id,
                        WorkDate = date,
                        Quantity = qty,
                        UnitPrice = 25_000,
                        Amount = qty * 25_000,
                        StoreId = storeId,
                        IsActive = true,
                        CreatedAt = now,
                        CreatedBy = "SampleData",
                    });
                }
            }
            db.ProductionEntries.AddRange(prodEntries);

            // ══════════════════════════════════════════════
            // 15. NGÀY LỄ
            // ══════════════════════════════════════════════
            // Đăng ký cửa hàng đã tạo sẵn ngày lễ của năm → không thêm lần nữa (trước đây mỗi ngày lễ hiện hai dòng,
            // Giỗ Tổ còn ghi cứng 18/4 trong khi mỗi năm một ngày khác theo âm lịch).
            if (!await db.Holidays.IgnoreQueryFilters().AnyAsync(h => h.StoreId == storeId && h.Deleted == null, ct))
            {
                foreach (var h in VietnamHolidays.GetDefaultHolidays(now.Year))
                {
                    h.StoreId = storeId;
                    h.CreatedAt = now;
                    h.CreatedBy = "SampleData";
                    db.Holidays.Add(h);
                }
            }

            // ══════════════════════════════════════════════
            // 16. GIAO VIỆC (WorkTask)
            // ══════════════════════════════════════════════
            var tasks = new List<WorkTask>
            {
                new() { Id = Guid.NewGuid(), TaskCode = $"TASK-001-{storeCode}", Title = "Lập báo cáo doanh số tháng 3", Description = "Tổng hợp doanh số bán hàng tháng 3, so sánh với KPI đề ra", TaskType = TaskType.Task, Priority = TaskPriority.High, Status = WorkTaskStatus.Completed, Progress = 100, StoreId = storeId, AssignedById = ownerId, IsActive = true, CreatedAt = now.AddDays(-10), CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), TaskCode = $"TASK-002-{storeCode}", Title = "Tuyển dụng 2 nhân viên kế toán", Description = "Đăng tin tuyển dụng, sàng lọc hồ sơ, phỏng vấn ứng viên", TaskType = TaskType.Task, Priority = TaskPriority.Medium, Status = WorkTaskStatus.InProgress, Progress = 40, StoreId = storeId, AssignedById = ownerId, IsActive = true, CreatedAt = now.AddDays(-7), CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), TaskCode = $"TASK-003-{storeCode}", Title = "Kiểm kê kho nguyên vật liệu", Description = "Kiểm tra số lượng tồn kho, đối chiếu sổ sách", TaskType = TaskType.Task, Priority = TaskPriority.Medium, Status = WorkTaskStatus.Todo, Progress = 0, StoreId = storeId, AssignedById = ownerId, IsActive = true, CreatedAt = now.AddDays(-3), CreatedBy = "SampleData" },
                new() { Id = Guid.NewGuid(), TaskCode = $"TASK-004-{storeCode}", Title = "Đào tạo quy trình mới cho nhân viên SX", Description = "Tổ chức buổi đào tạo quy trình may công nghiệp mới, áp dụng công nghệ lean manufacturing", TaskType = TaskType.Task, Priority = TaskPriority.High, Status = WorkTaskStatus.InProgress, Progress = 60, StoreId = storeId, AssignedById = ownerId, IsActive = true, CreatedAt = now.AddDays(-5), CreatedBy = "SampleData" },
            };
            db.WorkTasks.AddRange(tasks);

            // Gán task cho nhân viên
            var taskAssignees = new List<TaskAssignee>
            {
                new() { Id = Guid.NewGuid(), TaskId = tasks[0].Id, EmployeeId = employees[1].Id, AssignedAt = now.AddDays(-10), Role = "Assignee" },
                new() { Id = Guid.NewGuid(), TaskId = tasks[1].Id, EmployeeId = employees[5].Id, AssignedAt = now.AddDays(-7), Role = "Assignee" },
                new() { Id = Guid.NewGuid(), TaskId = tasks[2].Id, EmployeeId = employees[3].Id, AssignedAt = now.AddDays(-3), Role = "Assignee" },
                new() { Id = Guid.NewGuid(), TaskId = tasks[3].Id, EmployeeId = employees[7].Id, AssignedAt = now.AddDays(-5), Role = "Assignee" },
            };
            db.TaskAssignees.AddRange(taskAssignees);

            // ══════════════════════════════════════════════
            // 17. QUYỀN (RolePermissions)
            // ══════════════════════════════════════════════
            var existingRolePermIds = await db.RolePermissions
                .Where(rp => rp.StoreId == storeId)
                .Select(rp => rp.PermissionId + "_" + rp.RoleName)
                .ToListAsync(ct);
            var existingRolePermSet = new HashSet<string>(existingRolePermIds);
            var permissions = await db.Permissions.ToListAsync(ct);
            var rolePerms = new List<RolePermission>();
            foreach (var perm in permissions)
            {
                // Admin: full quyền
                if (!existingRolePermSet.Contains(perm.Id + "_" + nameof(Roles.Admin)))
                rolePerms.Add(new RolePermission
                {
                    Id = Guid.NewGuid(),
                    RoleName = nameof(Roles.Admin),
                    RoleDisplayName = "Quản trị viên",
                    PermissionId = perm.Id,
                    StoreId = storeId,
                    CanView = true,
                    CanCreate = true,
                    CanEdit = true,
                    CanDelete = true,
                    CanExport = true,
                    CanApprove = true,
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = "SampleData",
                });
                // Manager: view + create + edit + approve
                if (!existingRolePermSet.Contains(perm.Id + "_" + nameof(Roles.Manager)))
                rolePerms.Add(new RolePermission
                {
                    Id = Guid.NewGuid(),
                    RoleName = nameof(Roles.Manager),
                    RoleDisplayName = "Quản lý",
                    PermissionId = perm.Id,
                    StoreId = storeId,
                    CanView = true,
                    CanCreate = true,
                    CanEdit = true,
                    CanDelete = false,
                    CanExport = true,
                    CanApprove = true,
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = "SampleData",
                });
                // Employee: view only
                if (!existingRolePermSet.Contains(perm.Id + "_" + nameof(Roles.Employee)))
                rolePerms.Add(new RolePermission
                {
                    Id = Guid.NewGuid(),
                    RoleName = nameof(Roles.Employee),
                    RoleDisplayName = "Nhân viên",
                    PermissionId = perm.Id,
                    StoreId = storeId,
                    CanView = true,
                    CanCreate = false,
                    CanEdit = false,
                    CanDelete = false,
                    CanExport = false,
                    CanApprove = false,
                    IsActive = true,
                    CreatedAt = now,
                    CreatedBy = "SampleData",
                });
            }
            db.RolePermissions.AddRange(rolePerms);

            var posSeed = await PosSampleStoreSeeder.SeedAsync(db, storeId, ct);

            // ══════════════════════════════════════════════
            // SAVE ALL
            // ══════════════════════════════════════════════
            await db.SaveChangesAsync(ct);
            await transaction.CommitAsync(ct);

            var result = new SampleDataResult
            {
                EmployeesCreated = employees.Count,
                DepartmentsCreated = deptsCreated,
                ShiftsCreated = allShifts.Count,
                AttendanceRecords = allAttendances.Count,
                LeavesCreated = leaves.Count,
                OvertimesCreated = overtimes.Count,
                PenaltiesCreated = penalties.Count,
                TransactionsCreated = transactions.Count,
                TasksCreated = tasks.Count,
                ProductionEntries = prodEntries.Count,
                PosProductsCreated = posSeed.Products,
                PosAreasCreated = posSeed.Areas,
                PosResourcesCreated = posSeed.Resources,
                Message = $"Đã cài dữ liệu mẫu: 10 nhân viên, 15 ngày HRM, {posSeed.Products} hàng POS, {posSeed.Resources} bàn/ghế/phòng.",
            };

            logger.LogInformation("Sample data seeded for store {StoreCode}: {Result}", storeCode, result.Message);
            return Ok(AppResponse<SampleDataResult>.Success(result));
            }
            catch
            {
                await transaction.RollbackAsync(ct);
                throw;
            }
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error seeding sample data for store {StoreCode}", storeCode);
            return StatusCode(500, AppResponse<SampleDataResult>.Error(UserErrorText.For(ex, "Máy chủ chưa cài được dữ liệu mẫu, cửa hàng vẫn như cũ. Thử lại sau ít phút.")));
        }
    }

    /// <summary>
    /// Ca cửa hàng đã có ứng với ca mẫu: ưu tiên cùng giờ (lịch và giờ chấm mẫu dựng theo giờ ca), rồi tới cùng tên.
    /// Không có → null, thêm ca mẫu.
    /// </summary>
    public static ShiftTemplate? SameShift(IEnumerable<ShiftTemplate> existing, ShiftTemplate sample)
    {
        bool SameName(ShiftTemplate s) =>
            string.Equals(s.Name.Trim(), sample.Name.Trim(), StringComparison.OrdinalIgnoreCase);
        bool SameHours(ShiftTemplate s) => s.StartTime == sample.StartTime && s.EndTime == sample.EndTime;
        return existing.Where(s => SameName(s) || SameHours(s))
            .OrderByDescending(SameHours).ThenByDescending(SameName)
            .FirstOrDefault();
    }

    /// <summary>
    /// Xóa toàn bộ dữ liệu mẫu (CreatedBy = "SampleData") của cửa hàng
    /// </summary>
    [HttpDelete("delete/{storeCode}")]
    [Authorize(Policy = PolicyNames.AtLeastAdmin)]
    public async Task<ActionResult<AppResponse<SampleDataDeleteResult>>> DeleteSampleData(
        string storeCode, CancellationToken ct)
    {
        try
        {
            var store = await FindStoreAsync(storeCode, ct);
            if (store == null)
                return NotFound(AppResponse<SampleDataDeleteResult>.Error("Không tìm thấy cửa hàng."));

            var authError = await AuthorizeStoreAccessAsync(store.Id, allowAnonymousIfEmpty: false);
            if (authError != null)
                return authError;

            var storeId = store.Id;
            var marker = "SampleData";

            var hasHrm = await db.Employees
                .IgnoreQueryFilters()
                .AnyAsync(e => e.StoreId == storeId && e.CreatedBy == marker, ct);
            var hasPos = await db.PosProducts.IgnoreQueryFilters()
                .AnyAsync(p => p.StoreId == storeId && p.CreatedBy == marker && p.Deleted == null, ct)
                || await db.PosServiceAreas.IgnoreQueryFilters()
                    .AnyAsync(a => a.StoreId == storeId && a.CreatedBy == marker && a.Deleted == null, ct);
            if (!hasHrm && !hasPos)
                return BadRequest(AppResponse<SampleDataDeleteResult>.Error("Cửa hàng không có dữ liệu mẫu."));

            // Một transaction cho cả HRM + POS — trước đây phần nhân sự lưu xong rồi phần POS lỗi
            // → xóa dở (mất nhân viên mẫu, còn nguyên hàng mẫu).
            await using var transaction = await db.Database.BeginTransactionAsync(ct);

            // Xóa theo thứ tự FK (con trước, cha sau)
            var taskAssignees = await db.TaskAssignees
                .IgnoreQueryFilters()
                .Where(x => db.WorkTasks.IgnoreQueryFilters()
                    .Where(t => t.StoreId == storeId && t.CreatedBy == marker)
                    .Select(t => t.Id).Contains(x.TaskId))
                .ToListAsync(ct);
            db.TaskAssignees.RemoveRange(taskAssignees);

            var tasks = await db.WorkTasks
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.WorkTasks.RemoveRange(tasks);

            var prodEntries = await db.ProductionEntries
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.ProductionEntries.RemoveRange(prodEntries);

            var products = await db.ProductItems
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.ProductItems.RemoveRange(products);

            var prodGroups = await db.ProductGroups
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.ProductGroups.RemoveRange(prodGroups);

            var feedbacks = await db.Feedbacks
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.Feedbacks.RemoveRange(feedbacks);

            var comms = await db.InternalCommunications
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.InternalCommunications.RemoveRange(comms);

            var transactions = await db.CashTransactions
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.CashTransactions.RemoveRange(transactions);

            var txCategories = await db.TransactionCategories
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.TransactionCategories.RemoveRange(txCategories);

            var advances = await db.AdvanceRequests
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.AdvanceRequests.RemoveRange(advances);

            var penalties = await db.PenaltyTickets
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.PenaltyTickets.RemoveRange(penalties);

            var overtimes = await db.Overtimes
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.Overtimes.RemoveRange(overtimes);

            var leaves = await db.Leaves
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.Leaves.RemoveRange(leaves);

            var shifts = await db.Shifts
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.Shifts.RemoveRange(shifts);

            var schedules = await db.WorkSchedules
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.WorkSchedules.RemoveRange(schedules);

            // Lọc theo nhân viên mẫu của store ngay trong SQL (không nạp dữ liệu mẫu của mọi cửa hàng).
            var sampleEmpIds = db.Employees
                .IgnoreQueryFilters()
                .Where(e => e.StoreId == storeId && e.CreatedBy == marker)
                .Select(e => e.Id);

            var attendances = await db.AttendanceLogs
                .IgnoreQueryFilters()
                .Where(x => x.CreatedBy == marker
                    && x.EmployeeId.HasValue && sampleEmpIds.Contains(x.EmployeeId.Value))
                .ToListAsync(ct);
            db.AttendanceLogs.RemoveRange(attendances);

            var empBenefits = await db.EmployeeBenefits
                .IgnoreQueryFilters()
                .Where(x => x.CreatedBy == marker && sampleEmpIds.Contains(x.EmployeeId))
                .ToListAsync(ct);
            db.EmployeeBenefits.RemoveRange(empBenefits);

            var benefits = await db.Benefits
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.Benefits.RemoveRange(benefits);

            var shiftTemplates = await db.ShiftTemplates
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.ShiftTemplates.RemoveRange(shiftTemplates);

            var holidays = await db.Holidays
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.Holidays.RemoveRange(holidays);

            var rolePerms = await db.RolePermissions
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.RolePermissions.RemoveRange(rolePerms);

            // Lấy danh sách employee sample để xóa user accounts
            var sampleEmployees = await db.Employees
                .IgnoreQueryFilters()
                .Where(e => e.StoreId == storeId && e.CreatedBy == marker)
                .ToListAsync(ct);

            var userIdsToDelete = sampleEmployees
                .Where(e => e.ApplicationUserId.HasValue)
                .Select(e => e.ApplicationUserId!.Value)
                .ToList();

            db.Employees.RemoveRange(sampleEmployees);

            var departments = await db.Departments
                .IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.CreatedBy == marker)
                .ToListAsync(ct);
            db.Departments.RemoveRange(departments);

            await db.SaveChangesAsync(ct);

            // Thông báo gửi tới / từ tài khoản mẫu (vd «Bán hàng POS» khi chủ bán thử gửi cho cả quản lý mẫu)
            // giữ FK tới AspNetUsers → xóa tài khoản mẫu lỗi, cả lượt xóa mẫu hỏng sau khi đã bán thử.
            if (userIdsToDelete.Count > 0)
                await db.Notifications.IgnoreQueryFilters()
                    .Where(n => (n.TargetUserId != null && userIdsToDelete.Contains(n.TargetUserId.Value))
                        || (n.FromUserId != null && userIdsToDelete.Contains(n.FromUserId.Value)))
                    .ExecuteDeleteAsync(ct);

            // Xóa user accounts (sau khi đã xóa employee FK)
            var deletedUsers = 0;
            foreach (var userId in userIdsToDelete)
            {
                var user = await userManager.FindByIdAsync(userId.ToString());
                if (user != null)
                {
                    await userManager.DeleteAsync(user);
                    deletedUsers++;
                }
            }

            // Đơn bán thử (có dòng hàng mẫu) — trước khi xóa hàng mẫu, vì hoàn kho chỉ tìm hàng còn hiệu lực.
            var ordersDeleted = await DeleteTrialOrdersAsync(storeId, marker, ct);

            var posDeleted = await PosSampleStoreSeeder.DeleteAsync(db, storeId, ct);
            await db.SaveChangesAsync(ct);
            await transaction.CommitAsync(ct);

            var result = new SampleDataDeleteResult
            {
                EmployeesDeleted = sampleEmployees.Count,
                UsersDeleted = deletedUsers,
                DepartmentsDeleted = departments.Count,
                ShiftsDeleted = shifts.Count,
                AttendanceRecordsDeleted = attendances.Count,
                PosProductsDeleted = posDeleted.Products,
                PosAreasDeleted = posDeleted.Areas,
                PosResourcesDeleted = posDeleted.Resources,
                PosOrdersDeleted = ordersDeleted,
                Message = $"Đã xóa dữ liệu mẫu ({sampleEmployees.Count} NV, {posDeleted.Products} hàng POS, {posDeleted.Resources} bàn/ghế/phòng"
                    + (ordersDeleted > 0 ? $", {ordersDeleted} đơn bán thử" : "") + ").",
            };

            logger.LogInformation("Sample data deleted for store {StoreCode}: {Msg}", storeCode, result.Message);
            return Ok(AppResponse<SampleDataDeleteResult>.Success(result));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error deleting sample data for store {StoreCode}", storeCode);
            return StatusCode(500, AppResponse<SampleDataDeleteResult>.Error(UserErrorText.For(ex, "Máy chủ chưa xóa được dữ liệu mẫu, cửa hàng vẫn như cũ. Thử lại sau ít phút.")));
        }
    }

    /// <summary>
    /// Xóa đơn bán thử bằng hàng mẫu (cả đơn có lẫn hàng thật): hoàn như «Hủy đơn» (kho, công nợ / điểm khách,
    /// voucher, bảo hành, gói buổi) rồi xóa mềm đơn, phiếu thu tự sinh, hoa hồng, phiên bàn — để báo cáo,
    /// sổ quỹ bắt đầu sạch khi vào bán thật.
    /// </summary>
    async Task<int> DeleteTrialOrdersAsync(Guid storeId, string marker, CancellationToken ct)
    {
        const string actor = "SampleData.Delete";
        var sampleProductIds = db.PosProducts.IgnoreQueryFilters()
            .Where(p => p.StoreId == storeId && p.CreatedBy == marker)
            .Select(p => p.Id);
        var orderIds = await db.PosSaleOrderLines.IgnoreQueryFilters()
            .Where(l => l.StoreId == storeId && l.Deleted == null && sampleProductIds.Contains(l.ProductId))
            .Select(l => l.SaleOrderId)
            .Distinct()
            .ToListAsync(ct);
        if (orderIds.Count == 0) return 0;

        var orders = await db.PosSaleOrders.IgnoreQueryFilters()
            .Include(o => o.Lines)
            .Where(o => o.StoreId == storeId && o.Deleted == null && orderIds.Contains(o.Id))
            .ToListAsync(ct);
        foreach (var order in orders)
        {
            if (order.Status == PosSaleOrderStatus.Completed)
            {
                // Hủy các phiếu trả còn hiệu lực trước (như «Hủy trả hàng»): hoàn kho khi hủy đơn chỉ trừ phần
                // đã hoàn do hủy đơn → còn phiếu trả thì hàng trả bị cộng kho hai lần, công nợ / điểm hoàn hai lần.
                var returnNos = await db.PosSaleReturnLines.IgnoreQueryFilters()
                    .Where(r => r.SaleOrderId == order.Id && r.StoreId == storeId && r.Deleted == null && !r.IsVoided)
                    .Select(r => r.ReturnNo)
                    .Union(db.PosStockTransactions.IgnoreQueryFilters()
                        .Where(t => t.SaleOrderId == order.Id && t.StoreId == storeId && t.Deleted == null && t.IsActive
                            && t.TransactionType == PosStockTransactionType.Return && t.ReferenceNo != null
                            && (t.Note == null || (!t.Note.StartsWith("Hủy đơn") && !t.Note.StartsWith("Hủy trả hàng"))))
                        .Select(t => t.ReferenceNo!))
                    .Distinct()
                    .ToListAsync(ct);
                foreach (var returnNo in returnNos)
                {
                    var (refundReversed, warrantyLines, err) =
                        await PosSaleStockHelper.ReverseCustomerSaleReturnAsync(db, storeId, order, returnNo, actor);
                    if (err != null) continue;
                    await PosSaleStockHelper.ReverseCustomerOnReturnVoidAsync(db, storeId, order, refundReversed);
                    await PosCustomerFinanceHelper.RestorePointsOnReturnVoidAsync(
                        db, storeId, order, refundReversed, order.Total, actor, returnNo);
                    await PosSaleWarrantyHelper.UnmarkReturnedAsync(db, storeId, order.Id, warrantyLines, actor);
                }
                if (returnNos.Count > 0)
                    await db.SaveChangesAsync(ct);

                if (!await PosSaleStockHelper.IsSaleStockFullyReversedAsync(db, storeId, order))
                    await PosSaleStockHelper.ReverseSaleOrderAsync(db, storeId, order, actor);
                await PosSaleStockHelper.ReverseCustomerOnSaleCancelAsync(db, storeId, order);
                await PosCustomerFinanceHelper.ReversePointsOnSaleCancelAsync(db, storeId, order, actor);
                if (order.VoucherId.HasValue)
                {
                    var vch = await db.PosVouchers.IgnoreQueryFilters().AsTracking()
                        .FirstOrDefaultAsync(v => v.Id == order.VoucherId && v.StoreId == storeId, ct);
                    if (vch != null && vch.UsedCount > 0)
                    {
                        vch.UsedCount -= 1;
                        vch.UpdatedAt = DateTime.UtcNow;
                    }
                }
                await PosSaleWarrantyHelper.VoidOrderAsync(db, storeId, order.Id, actor);
                await PosSellIndustryController.RevokeSessionPacksOnSaleCancelAsync(db, storeId, order.Id, actor);
            }
            else if (order.Status == PosSaleOrderStatus.Draft)
            {
                // Nhả tồn giữ chỗ của đơn tạm (bàn đang mở).
                var priorLines = (order.Lines ?? [])
                    .Where(l => l.Deleted == null)
                    .Select(l => (l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson))
                    .ToList();
                if (priorLines.Count > 0)
                    await PosSaleStockHelper.SyncDraftStockReservationAsync(
                        db, storeId, priorLines, [], allowNegativeStock: true);
            }
        }
        await db.SaveChangesAsync(ct);

        var now = DateTime.UtcNow;
        var ids = orders.Select(o => o.Id).ToList();
        // Phiếu thu bán hàng / phiếu chi hoàn tiền trả hàng tự sinh: InternalNote = «pos bán hàng #{orderId}…»
        // / «pos trả khách #{orderId}|{phiếu trả}».
        foreach (var id in ids)
        {
            var salePrefix = $"{ZKTecoADMS.Infrastructure.Services.PosFinanceSyncHelper.SaleMarker}{id}";
            var returnPrefix = $"{ZKTecoADMS.Infrastructure.Services.PosFinanceSyncHelper.CustomerReturnMarker}{id}|";
            await db.CashTransactions.IgnoreQueryFilters()
                .Where(c => c.StoreId == storeId && c.Deleted == null && c.InternalNote != null
                    && (c.InternalNote.StartsWith(salePrefix) || c.InternalNote.StartsWith(returnPrefix)))
                .ExecuteUpdateAsync(s => s
                    .SetProperty(c => c.IsActive, false)
                    .SetProperty(c => c.Deleted, now)
                    .SetProperty(c => c.DeletedBy, actor), ct);
        }
        await db.PosSaleCommissionLines.IgnoreQueryFilters()
            .Where(c => c.StoreId == storeId && c.Deleted == null && ids.Contains(c.SaleOrderId))
            .ExecuteUpdateAsync(s => s
                .SetProperty(c => c.IsActive, false)
                .SetProperty(c => c.Deleted, now)
                .SetProperty(c => c.DeletedBy, actor), ct);
        await db.PosResourceSessions.IgnoreQueryFilters()
            .Where(r => r.StoreId == storeId && r.Deleted == null
                && r.SaleOrderId != null && ids.Contains(r.SaleOrderId.Value))
            .ExecuteUpdateAsync(s => s
                .SetProperty(r => r.EndedAt, r => r.EndedAt ?? now)
                .SetProperty(r => r.Deleted, now)
                .SetProperty(r => r.DeletedBy, actor), ct);
        return await db.PosSaleOrders.IgnoreQueryFilters()
            .Where(o => o.StoreId == storeId && o.Deleted == null && ids.Contains(o.Id))
            .ExecuteUpdateAsync(s => s
                .SetProperty(o => o.Deleted, now)
                .SetProperty(o => o.DeletedBy, actor)
                .SetProperty(o => o.UpdatedAt, now)
                .SetProperty(o => o.UpdatedBy, actor), ct);
    }

    async Task<Store?> FindStoreAsync(string storeCode, CancellationToken ct)
    {
        if (Guid.TryParse(storeCode, out var storeGuid))
            return await db.Stores.FirstOrDefaultAsync(s => s.Id == storeGuid, ct);
        var code = (storeCode ?? "").Trim().ToLower();
        if (string.IsNullOrEmpty(code)) return null;
        return await db.Stores.FirstOrDefaultAsync(s => s.Code.ToLower() == code, ct);
    }

    async Task<ActionResult?> AuthorizeStoreAccessAsync(Guid storeId, bool allowAnonymousIfEmpty)
    {
        var isAuth = User.Identity?.IsAuthenticated == true;
        if (!isAuth)
            return allowAnonymousIfEmpty ? null : Unauthorized(AppResponse<object>.Error("Cần đăng nhập."));

        var role = User.FindFirst(ClaimTypes.Role)?.Value
            ?? User.FindFirst("role")?.Value
            ?? "";
        var isSuper = User.IsInRole(nameof(Roles.SuperAdmin))
            || role.Equals(nameof(Roles.SuperAdmin), StringComparison.OrdinalIgnoreCase);
        if (isSuper) return null;

        var raw = User.FindFirst(ClaimTypeNames.StoreId)?.Value;
        if (Guid.TryParse(raw, out var callerStore) && callerStore == storeId)
        {
            // Cài dữ liệu mẫu thêm hàng / khu vực / 10 nhân viên + tài khoản (có cả Quản lý) vào cửa hàng: chỉ chủ hoặc
            // người được sửa Thiết lập — trước đây thu ngân / phục vụ cũng làm được trên cửa hàng đang bán thật.
            if (role.Equals(nameof(Roles.Admin), StringComparison.OrdinalIgnoreCase)) return null;
            var userIdRaw = User.FindFirst("id")?.Value ?? User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
            var svc = HttpContext.RequestServices.GetService<ZKTecoADMS.Application.Interfaces.IModulePermissionService>();
            if (svc != null && Guid.TryParse(userIdRaw, out var uid)
                && await svc.HasPermissionAsync(uid, role, storeId, "SettingsHub",
                    ZKTecoADMS.Application.Constants.ModulePermissionAction.Edit))
                return null;
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<object>.Error("Chỉ chủ cửa hàng hoặc người được sửa Thiết lập SBOX mới cài được dữ liệu mẫu."));
        }

        return StatusCode(StatusCodes.Status403Forbidden,
            AppResponse<object>.Error("Không được thao tác dữ liệu mẫu cửa hàng khác."));
    }
}

public class SampleDataResult
{
    public int EmployeesCreated { get; set; }
    public int DepartmentsCreated { get; set; }
    public int ShiftsCreated { get; set; }
    public int AttendanceRecords { get; set; }
    public int LeavesCreated { get; set; }
    public int OvertimesCreated { get; set; }
    public int PenaltiesCreated { get; set; }
    public int TransactionsCreated { get; set; }
    public int TasksCreated { get; set; }
    public int ProductionEntries { get; set; }
    public int PosProductsCreated { get; set; }
    public int PosAreasCreated { get; set; }
    public int PosResourcesCreated { get; set; }
    public string Message { get; set; } = string.Empty;
}

public class SampleDataDeleteResult
{
    public int EmployeesDeleted { get; set; }
    public int UsersDeleted { get; set; }
    public int DepartmentsDeleted { get; set; }
    public int ShiftsDeleted { get; set; }
    public int AttendanceRecordsDeleted { get; set; }
    public int PosProductsDeleted { get; set; }
    public int PosAreasDeleted { get; set; }
    public int PosResourcesDeleted { get; set; }
    public int PosOrdersDeleted { get; set; }
    public string Message { get; set; } = string.Empty;
}
