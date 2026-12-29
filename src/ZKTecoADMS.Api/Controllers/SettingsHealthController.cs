using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Tình trạng thiết lập cho trang chủ Thiết lập: mục nào chưa cấu hình / cần chú ý.
/// Khóa theo mã mục của danh mục Thiết lập ở app (shift, holiday, device…). Chỉ trả số đếm, không trả dữ liệu.
/// </summary>
[ApiController]
[Route("api/settings-health")]
[Authorize(Policy = PolicyNames.AtLeastEmployee)]
public class SettingsHealthController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    /// <summary>
    /// ok = đã xong · todo = chưa cấu hình · warn = cần chú ý · info = đang dùng mặc định ·
    /// tip = gợi ý, không bắt buộc (không tính vào tiến độ «Việc cần làm»).
    /// </summary>
    public sealed record HealthItem(string Key, string Status, string Text);

    public static HealthItem Shift(int active) => active == 0
        ? new("shift", "todo", "Chưa có ca làm việc")
        : new("shift", "ok", $"{active} ca đang dùng");

    public static HealthItem Holiday(int thisYear, int nextYear, int year, int month) =>
        thisYear == 0
            ? new("holiday", "todo", $"Chưa có ngày lễ năm {year}")
            : month >= 11 && nextYear == 0
                ? new("holiday", "warn", $"Chưa có ngày lễ năm {year + 1}")
                // Lịch nghỉ lễ chuẩn Việt Nam ≥ 11 ngày; quá ít thường là thiếu Tết / Quốc khánh.
                : thisYear < 8
                    ? new("holiday", "todo", $"{thisYear} ngày lễ năm {year} — còn thiếu ngày lễ chuẩn")
                    : new("holiday", "ok", $"{thisYear} ngày lễ năm {year}");

    public static HealthItem Devices(int total, int offline) =>
        total == 0
            ? new("device", "info", "Chưa kết nối máy chấm công")
            : offline > 0
                ? new("device", "warn", $"{offline}/{total} máy mất kết nối")
                : new("device", "ok", $"{total} máy đang kết nối");

    /// <summary>
    /// Chưa khai nhân viên nào thì chưa ai chấm công: không đưa vào «Việc cần làm» (quán chỉ bán hàng từng bị nhắc
    /// «Chưa có vị trí chấm công» mãi, không biết phải làm gì).
    /// </summary>
    public static HealthItem MobileLocations(int locations, int employees) =>
        locations > 0
            ? new("mobile", "ok", $"{locations} vị trí chấm công")
            : employees == 0
                ? new("mobile", "info", "Dùng khi đã có nhân viên")
                : new("mobile", "todo", "Chưa có vị trí chấm công");

    public static HealthItem Payment(int accounts, bool hasDefault) =>
        accounts == 0
            ? new("payment", "todo", "Chưa có tài khoản nhận tiền")
            : !hasDefault
                ? new("payment", "warn", "Chưa chọn tài khoản nhận tiền mặc định")
                : new("payment", "ok", $"{accounts} tài khoản nhận tiền");

    // ── Bán hàng (POS) ─────────────────────────────────────────────────────────────────────────────

    /// <summary>Ngành bán theo sơ đồ (bàn / ghế / phòng).</summary>
    public static bool UsesFloor(PosSellProfile p) => p is PosSellProfile.Restaurant or PosSellProfile.Salon
        or PosSellProfile.RoomHourly or PosSellProfile.Hotel;

    static string FloorNoun(PosSellProfile p) => p switch
    {
        PosSellProfile.Salon => "ghế",
        PosSellProfile.RoomHourly or PosSellProfile.Hotel => "phòng",
        _ => "bàn",
    };

    public static HealthItem Products(int sellable) => sellable == 0
        ? new("products", "todo", "Chưa có món / hàng để bán")
        : new("products", "ok", $"{sellable} món / hàng đang bán");

    /// <summary>Null khi ngành không dùng sơ đồ hoặc đã tắt bàn / phòng phục vụ.</summary>
    public static HealthItem? Floor(PosSellProfile profile, bool enableResources, int resources) =>
        !enableResources || !UsesFloor(profile)
            ? null
            : resources == 0
                ? new("floor", "todo", $"Chưa có {FloorNoun(profile)}")
                : new("floor", "ok", $"{resources} {FloorNoun(profile)}");

    /// <summary>Không bắt buộc: quán một người tự bán không cần tài khoản nhân viên.</summary>
    public static HealthItem StaffAccounts(int staff) => staff == 0
        ? new("accounts", "tip", "Chưa có tài khoản nhân viên (bán một mình thì bỏ qua)")
        : new("accounts", "ok", $"{staff} tài khoản nhân viên");

    /// <summary>Gợi ý bật ca thu ngân cho ngành có bàn / phòng (nhiều người thu tiền); không bắt buộc.</summary>
    public static HealthItem? CashierShift(PosSellProfile profile, bool enabled) =>
        enabled
            ? new("cashierShift", "ok", "Đang dùng ca thu ngân")
            : UsesFloor(profile)
                ? new("cashierShift", "tip", "Gợi ý: bật ca thu ngân để đối soát két")
                : null;

    /// <summary>
    /// Tự mở trình «Bắt đầu bán hàng»: chưa có món, hoặc ngành có sơ đồ mà chưa có bàn / phòng (chỉ cửa hàng mới —
    /// cửa hàng cũ bán mang đi không bàn thì không làm phiền).
    /// </summary>
    public static bool NeedsSetup(int products, bool usesFloor, int resources, int storeAgeDays) =>
        products == 0 || (usesFloor && resources == 0 && storeAgeDays <= NewStoreDays);

    public const int NewStoreDays = 30;

    /// <summary>Số liệu cho trình «Bắt đầu bán hàng» (chỉ số đếm).</summary>
    public sealed record SetupStatus(
        string SellProfile,
        bool UsesFloor,
        int Products,
        int Resources,
        int StaffAccounts,
        int BankAccounts,
        bool CashierShift,
        int StoreAgeDays,
        bool NeedsSetup);

    sealed record PosCounts(PosSellProfile Profile, bool EnableResources, bool CashierShift, int Products, int Resources,
        int StaffAccounts);

    async Task<PosCounts> LoadPosCountsAsync(Guid storeId)
    {
        var sell = await db.PosStoreSellSettings.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .Select(x => new { x.SellProfile, x.EnableResources, x.EnableCashierShift })
            .FirstOrDefaultAsync();
        // Nguyên liệu / topping không bán riêng — không tính là «có món».
        var products = await db.PosProducts.AsNoTracking().CountAsync(p =>
            p.StoreId == storeId && p.Deleted == null && p.IsActive
            && p.ProductType != PosProductType.Material && p.ProductType != PosProductType.Topping);
        var resources = await db.PosServiceResources.AsNoTracking()
            .CountAsync(r => r.StoreId == storeId && r.Deleted == null && r.IsActive);
        var staff = await db.Users.AsNoTracking().CountAsync(u => u.StoreId == storeId && u.IsActive
            && u.Role != nameof(Roles.Admin) && u.Role != nameof(Roles.SuperAdmin) && u.Role != nameof(Roles.Agent));
        return new PosCounts(sell?.SellProfile ?? PosSellProfile.Retail, sell?.EnableResources ?? false,
            sell?.EnableCashierShift ?? false, products, resources, staff);
    }

    /// <summary>Trạng thái cho trình «Bắt đầu bán hàng»: từng bước đã có dữ liệu chưa, có nên tự mở không.</summary>
    [HttpGet("setup")]
    public async Task<ActionResult<AppResponse<SetupStatus>>> Setup()
    {
        var storeId = RequiredStoreId;
        var c = await LoadPosCountsAsync(storeId);
        var banks = await db.BankAccounts.AsNoTracking().CountAsync(b => b.StoreId == storeId && b.IsActive);
        var createdAt = await db.Stores.AsNoTracking().Where(x => x.Id == storeId)
            .Select(x => (DateTime?)x.CreatedAt).FirstOrDefaultAsync();
        var ageDays = createdAt == null ? 9999 : Math.Max(0, (int)(DateTime.UtcNow - createdAt.Value).TotalDays);
        var usesFloor = c.EnableResources && UsesFloor(c.Profile);
        return Ok(AppResponse<SetupStatus>.Success(new SetupStatus(
            c.Profile.ToString(), usesFloor, c.Products, c.Resources, c.StaffAccounts, banks, c.CashierShift, ageDays,
            NeedsSetup(c.Products, usesFloor, c.Resources, ageDays))));
    }

    [HttpGet]
    public async Task<ActionResult<AppResponse<List<HealthItem>>>> Get()
    {
        var storeId = RequiredStoreId;
        var nowVn = DateTime.UtcNow.AddHours(7);
        var y = nowVn.Year;
        var items = new List<HealthItem>();

        var shifts = await db.ShiftTemplates.CountAsync(t => t.StoreId == storeId && t.IsActive);
        items.Add(Shift(shifts));

        // Đếm giống màn Ngày lễ và bảng công: chỉ ngày lễ của cửa hàng (bản ghi StoreId = null không được tính lương),
        // bản lặp hằng năm quy đổi sang năm đang xem, bỏ trùng ngày.
        var holidays = await db.Holidays.AsNoTracking()
            .Where(h => h.StoreId == storeId && h.Date.Year <= y + 1)
            .ToListAsync();
        items.Add(Holiday(HolidaysController.ForYear(holidays, y).Count, HolidaysController.ForYear(holidays, y + 1).Count,
            y, nowVn.Month));

        var since = DateTime.UtcNow.AddMinutes(-15);
        var devices = await db.Devices.AsNoTracking().Where(d => d.StoreId == storeId)
            .Select(d => new { d.LastOnline }).ToListAsync();
        items.Add(Devices(devices.Count, devices.Count(d => d.LastOnline == null || d.LastOnline < since)));

        var locations = await db.MobileWorkLocations.CountAsync(l => l.StoreId == storeId);
        var pendingPhones = await db.AuthorizedMobileDevices.CountAsync(d => d.StoreId == storeId && !d.IsAuthorized)
            + await db.DeviceChangeRequests.CountAsync(r => r.StoreId == storeId && r.Status == 0);
        items.Add(pendingPhones > 0
            ? new("mobile", "warn", $"{pendingPhones} điện thoại chờ duyệt")
            : MobileLocations(locations, await db.Employees.CountAsync(e => e.StoreId == storeId && e.Deleted == null
                && e.WorkStatus != EmployeeWorkStatus.Resigned)));

        items.Add(await db.InsuranceSettings.AnyAsync(s => s.StoreId == storeId)
            ? new("insurance", "ok", "Đã cấu hình")
            : new("insurance", "info", "Đang dùng mức mặc định"));
        items.Add(await db.TaxSettings.AnyAsync(s => s.StoreId == storeId)
            ? new("tax", "ok", "Đã cấu hình")
            : new("tax", "info", "Đang dùng biểu thuế mặc định"));

        var penalties = await db.PenaltySettings.CountAsync(s => s.StoreId == storeId);
        items.Add(penalties == 0 ? new("penalty", "info", "Chưa có mức phạt") : new("penalty", "ok", $"{penalties} mức phạt"));
        var allowances = await db.Allowances.CountAsync(a => a.StoreId == storeId);
        items.Add(allowances == 0 ? new("allowance", "info", "Chưa có phụ cấp") : new("allowance", "ok", $"{allowances} phụ cấp"));

        var branches = await db.Branches.CountAsync(b => b.StoreId == storeId);
        items.Add(branches <= 1 ? new("branch", "info", "1 cửa hàng, chưa chia chi nhánh") : new("branch", "ok", $"{branches} chi nhánh"));

        var banks = await db.BankAccounts.AsNoTracking().Where(b => b.StoreId == storeId && b.IsActive)
            .Select(b => b.IsDefault).ToListAsync();
        items.Add(Payment(banks.Count, banks.Any(x => x)));

        var einvoice = await db.PosEInvoiceSettings.AnyAsync(s => s.StoreId == storeId && s.Enabled);
        items.Add(einvoice ? new("einvoice", "ok", "Đã kết nối") : new("einvoice", "info", "Chưa kết nối"));
        var carriers = await db.PosShippingCarrierSettings.CountAsync(s => s.StoreId == storeId && s.Enabled);
        items.Add(carriers == 0 ? new("shipping", "info", "Chưa bật đơn vị giao hàng") : new("shipping", "ok", $"{carriers} đơn vị đang bật"));
        // Xóa máy in chỉ đánh dấu Deleted → phải lọc, trước đếm cả máy đã xóa / đã tắt (nhãn 22 mà vào trống).
        // Chỉ đếm máy đã chia sẻ lên cloud (khớp tab «Máy in cloud»). Máy nội bộ của từng thiết bị cũng có
        // bản ghi (IsDeviceLocal, để gán món) nhưng không ai khác in vào được — đếm vào làm nhãn «4 máy in»
        // mà vào tab cloud trống trơn.
        var cloudPrinters = await db.PosStorePrinters.AsNoTracking()
            .CountAsync(p => p.StoreId == storeId && p.Deleted == null && p.IsActive && !p.IsDeviceLocal);
        items.Add(cloudPrinters == 0
            ? new("cloudPrinter", "info", "Chưa chia sẻ máy in nào")
            : new("cloudPrinter", "ok", $"{cloudPrinters} máy in đang chia sẻ"));

        // Bán hàng: món, bàn / phòng, tài khoản nhân viên, ca thu ngân (máy in tính trên thiết bị — app tự thêm).
        var pos = await LoadPosCountsAsync(storeId);
        items.Add(Products(pos.Products));
        if (Floor(pos.Profile, pos.EnableResources, pos.Resources) is { } floor) items.Add(floor);
        items.Add(StaffAccounts(pos.StaffAccounts));
        if (CashierShift(pos.Profile, pos.CashierShift) is { } cashier) items.Add(cashier);

        return Ok(AppResponse<List<HealthItem>>.Success(items));
    }
}
