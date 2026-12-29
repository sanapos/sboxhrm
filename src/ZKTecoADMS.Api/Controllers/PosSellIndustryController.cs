using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Hồ sơ ngành, khu vực/bàn/phòng, phiên mở bàn, gói buổi gym.
/// Thống nhất với bán lẻ: Draft order + resource session + billing helper.
/// </summary>
[ApiController]
[Route("api/pos")]
[Authorize]
public partial class PosSellIndustryController(
    ZKTecoDbContext db,
    IHubContext<AttendanceHub> hub,
    ISystemNotificationService notifications,
    IModulePermissionService permissionService) : AuthenticatedControllerBase
{
    /// <summary>Kiểu tính giờ/phút/block/ngày — dùng trong truy vấn EF (không gọi IsTimed trong LINQ).</summary>
    static readonly PosServiceBillingMode[] timedModes = PosServiceBillingHelper.TimedModes;

    void NotifyFloorChanged(
        Guid storeId,
        string reason,
        Guid? orderId = null,
        Guid? resourceId = null,
        Guid? sessionId = null,
        string? tableName = null,
        string? message = null)
    {
        // Trong thao tác bàn (transaction): gửi sau khi commit — máy khác tải lại phải thấy dữ liệu mới.
        if (_deferredFloorNotify != null)
        {
            _deferredFloorNotify.Add(() =>
                PosFloorRealtimeHelper.Notify(hub, storeId, reason, orderId, resourceId, sessionId, tableName, message));
            return;
        }
        PosFloorRealtimeHelper.Notify(hub, storeId, reason, orderId, resourceId, sessionId, tableName, message);
    }

    bool TryGetStoreId(out Guid storeId)
    {
        storeId = CurrentStoreId ?? Guid.Empty;
        return storeId != Guid.Empty;
    }

    // ── Sell settings ────────────────────────────────────────────────────────

    public record SellSettingsDto(
        Guid Id,
        string SellProfile,
        string DefaultSellMode,
        bool EnableResources,
        bool EnableHourlyBilling,
        bool EnableSessionPacks,
        bool RequireResourceOnSale,
        bool ShowFloorPlan,
        bool AllowProvisionalBill,
        bool EnableMultiDeviceDraftLock,
        bool PromptGuestCountOnOpen,
        bool AllowNegativeStock,
        bool EnableCashierShift,
        bool EnableQrTableOrder,
        bool EnableQrOrderAutoPrint,
        int ReportDayStartHour,
        Guid? DefaultHourlyProductId,
        string? ExtraJson,
        bool LoyaltyEnabled = true,
        decimal LoyaltyEarnPerAmount = 10000,
        decimal LoyaltyRedeemValue = 100,
        decimal LoyaltyMaxRedeemPercent = 100,
        bool EnableStaffCommission = false,
        bool RequireStaffOnService = false,
        bool LoyaltyRefundRedeemOnReturn = false,
        // Chỉ có trong phản hồi lưu khi đổi ngành: chức năng máy chủ giữ lại vì đang có dữ liệu (gói buổi khách còn…).
        List<string>? KeptFeatures = null);

    public record SellSettingsSaveDto(
        string? SellProfile = null,
        string? DefaultSellMode = null,
        bool? EnableResources = null,
        bool? EnableHourlyBilling = null,
        bool? EnableSessionPacks = null,
        bool? RequireResourceOnSale = null,
        bool? ShowFloorPlan = null,
        bool? AllowProvisionalBill = null,
        bool? EnableMultiDeviceDraftLock = null,
        bool? PromptGuestCountOnOpen = null,
        bool? AllowNegativeStock = null,
        bool? EnableCashierShift = null,
        bool? EnableQrTableOrder = null,
        bool? EnableQrOrderAutoPrint = null,
        int? ReportDayStartHour = null,
        Guid? DefaultHourlyProductId = null,
        bool SetDefaultHourlyProductId = false,
        string? ExtraJson = null,
        bool? ApplyProfileDefaults = null,
        bool? LoyaltyEnabled = null,
        decimal? LoyaltyEarnPerAmount = null,
        decimal? LoyaltyRedeemValue = null,
        decimal? LoyaltyMaxRedeemPercent = null,
        bool? EnableStaffCommission = null,
        bool? RequireStaffOnService = null,
        bool? LoyaltyRefundRedeemOnReturn = null);

    // Cùng nhóm quyền với PUT (người chỉ có quyền «Thiết lập SBOX» trước đây lưu được nhưng không tải được → trang
    // «Thông tin cửa hàng» lưu im lặng thất bại).
    [HttpGet("sell-settings")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "PosSell", "SettingsHub")]
    public async Task<ActionResult<AppResponse<SellSettingsDto>>> GetSellSettings()
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<SellSettingsDto>.Fail("Thiếu cửa hàng"));

        var s = await db.PosStoreSellSettings
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null);
        if (s == null)
        {
            s = PosServiceBillingHelper.CreateDefault(storeId, CurrentUserEmail);
            db.PosStoreSellSettings.Add(s);
            await db.SaveChangesAsync();
        }

        return Ok(AppResponse<SellSettingsDto>.Success(await WithReceiptDefaultsAsync(MapSettings(s), storeId)));
    }

    /// <summary>Tên / địa chỉ / SĐT của cửa hàng — mặc định cho ExtraJson.receiptStore.</summary>
    async Task<(string? Name, string? Address, string? Phone)?> ReceiptStoreDefaultsAsync(Guid storeId)
    {
        var store = await db.Stores.AsNoTracking()
            .Where(x => x.Id == storeId)
            .Select(x => new { x.Name, x.Address, x.Phone })
            .FirstOrDefaultAsync();
        return store == null ? null : (store.Name, store.Address, store.Phone);
    }

    async Task<SellSettingsDto> WithReceiptDefaultsAsync(SellSettingsDto dto, Guid storeId)
    {
        var d = await ReceiptStoreDefaultsAsync(storeId);
        return d is { } v ? dto with { ExtraJson = WithReceiptStoreDefault(dto.ExtraJson, v.Name, v.Address, v.Phone) } : dto;
    }

    static readonly string[] ReceiptStoreFields = ["name", "address", "phone"];

    static System.Text.Json.Nodes.JsonObject? ParseExtraObject(string? extraJson)
    {
        if (string.IsNullOrWhiteSpace(extraJson)) return new System.Text.Json.Nodes.JsonObject();
        try
        {
            return System.Text.Json.Nodes.JsonNode.Parse(extraJson) as System.Text.Json.Nodes.JsonObject;
        }
        catch (System.Text.Json.JsonException)
        {
            return null;
        }
    }

    /// <summary>
    /// GET trả receiptStore đã điền mặc định (không lưu DB); màn khác (màn hình phụ, gọi món QR…) gửi lại nguyên
    /// ExtraJson → trước đây receiptStore «đổi» so với DB nên thu ngân bị đòi quyền sửa thiết lập cửa hàng (403).
    /// Bỏ các trường mặc định được gửi lại y nguyên khi DB chưa có trường đó → DB giữ như cũ, tên in vẫn theo cửa hàng.
    /// </summary>
    internal static string? DropEchoedReceiptStoreDefault(string? beforeJson, string? afterJson,
        string? name, string? address, string? phone)
    {
        var after = ParseExtraObject(afterJson);
        var before = ParseExtraObject(beforeJson);
        if (after == null || before == null || after["receiptStore"] is not System.Text.Json.Nodes.JsonObject afterRs)
            return afterJson;
        var beforeRs = (before["receiptStore"] ?? before["ReceiptStore"]) as System.Text.Json.Nodes.JsonObject;
        var defaults = ParseExtraObject(WithReceiptStoreDefault(beforeJson, name, address, phone))?["receiptStore"]
            as System.Text.Json.Nodes.JsonObject;
        if (defaults == null) return afterJson;
        var changed = false;
        foreach (var key in ReceiptStoreFields)
        {
            var raw = beforeRs == null ? null : beforeRs[key] ?? beforeRs[char.ToUpperInvariant(key[0]) + key[1..]];
            var afterNode = afterRs[key];
            // Giá trị gửi lên = giá trị GET đã điền mặc định, khác giá trị thật trong DB → chỉ là gửi lại mặc định.
            if (afterNode is System.Text.Json.Nodes.JsonValue v && v.TryGetValue<string>(out var str)
                && defaults[key] is System.Text.Json.Nodes.JsonValue dv && dv.TryGetValue<string>(out var dstr)
                && string.Equals(str.Trim(), dstr, StringComparison.Ordinal)
                && !System.Text.Json.Nodes.JsonNode.DeepEquals(raw, afterNode))
            {
                afterRs.Remove(key);
                if (raw != null) afterRs[key] = raw.DeepClone();
                changed = true;
            }
        }
        if (!changed) return afterJson;
        if (afterRs.Count == 0 && beforeRs == null) after.Remove("receiptStore");
        return after.ToJsonString();
    }

    /// <summary>
    /// Tên/địa chỉ/SĐT in trên hóa đơn (ExtraJson.receiptStore) chưa đặt → lấy theo thông tin cửa hàng.
    /// Không có mặc định thì bill in «Cửa hàng», hoặc tên cửa hàng cũ còn trong bộ nhớ máy khi máy đổi cửa hàng.
    /// Chỉ điền trường CHƯA CÓ (thiếu khóa hoặc null); chuỗi rỗng ở địa chỉ / SĐT = chủ cửa hàng cố ý để trống
    /// (trước đây bị điền lại nên không xóa được). Tên in rỗng vẫn lấy tên cửa hàng (hóa đơn phải có tên).
    /// Không lưu xuống DB.
    /// </summary>
    internal static string? WithReceiptStoreDefault(string? extraJson, string? name, string? address, string? phone)
    {
        System.Text.Json.Nodes.JsonObject root;
        try
        {
            root = string.IsNullOrWhiteSpace(extraJson)
                ? new System.Text.Json.Nodes.JsonObject()
                : System.Text.Json.Nodes.JsonNode.Parse(extraJson) as System.Text.Json.Nodes.JsonObject
                  ?? new System.Text.Json.Nodes.JsonObject();
        }
        catch (System.Text.Json.JsonException)
        {
            return extraJson;
        }
        var rs = ((root["receiptStore"] ?? root["ReceiptStore"]) as System.Text.Json.Nodes.JsonObject)?
                     .DeepClone().AsObject()
                 ?? new System.Text.Json.Nodes.JsonObject();
        void Fill(string key, string? value, bool blankCountsAsMissing)
        {
            if (string.IsNullOrWhiteSpace(value)) return;
            var upper = char.ToUpperInvariant(key[0]) + key[1..];
            var node = rs[key] ?? rs[upper];
            if (node != null)
            {
                if (!blankCountsAsMissing) return;
                var cur = node is System.Text.Json.Nodes.JsonValue v && v.TryGetValue<string>(out var str) ? str : null;
                if (!string.IsNullOrWhiteSpace(cur)) return;
            }
            rs.Remove(upper);
            rs[key] = value.Trim();
        }
        Fill("name", name, blankCountsAsMissing: true);
        Fill("address", address, blankCountsAsMissing: false);
        Fill("phone", phone, blankCountsAsMissing: false);
        root.Remove("ReceiptStore");
        root["receiptStore"] = rs;
        return root.ToJsonString();
    }

    [HttpPut("sell-settings")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "PosSell", "SettingsHub")]
    public async Task<ActionResult<AppResponse<SellSettingsDto>>> SaveSellSettings(
        [FromBody] SellSettingsSaveDto dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<SellSettingsDto>.Fail("Thiếu cửa hàng"));

        // DbContext mặc định NoTracking — bắt buộc AsTracking để SaveChangesAsync thực sự ghi settings.
        var s = await db.PosStoreSellSettings.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null);
        if (s == null)
        {
            s = PosServiceBillingHelper.CreateDefault(storeId, CurrentUserEmail);
            db.PosStoreSellSettings.Add(s);
        }

        if (!TryParseSellProfile(dto.SellProfile, out var profile))
            return BadRequest(AppResponse<SellSettingsDto>.Fail(
                $"Hồ sơ ngành không hợp lệ: {dto.SellProfile ?? "(null)"}"));
        // SP tính giờ mặc định đã bị xóa / đổi sang không tính giờ → coi như chưa chọn (trước snapshot: không tính
        // là người lưu đổi thiết lập cửa hàng). Trước đây mọi lần lưu thiết lập (màn phụ, tích điểm…) đều bị 400.
        var staleHourlyProductId = await ClearStaleDefaultHourlyProductAsync(s, storeId);
        var before = SellSettingsAccess.Snapshot(s);

        var applyDefaults = dto.ApplyProfileDefaults != false;
        var previousProfile = s.SellProfile;
        var prefsBefore = PosSellProfileDefaults.ReadPreferences(s);

        s.SellProfile = profile;
        // Đổi ngành: tùy chọn cửa hàng đã tự chỉnh (tạm tính, khóa đơn, hỏi số khách…) giữ nguyên.
        if (applyDefaults)
            PosSellProfileDefaults.Apply(s, previousProfile, PosSellProfileDefaults.ReadManualFlags(s.ExtraJson));
        ApplySellSettingsFlags(s, dto, applyDefaults);

        if (!string.IsNullOrWhiteSpace(dto.DefaultSellMode))
            s.DefaultSellMode = dto.DefaultSellMode.Trim().ToLowerInvariant();
        if (dto.ReportDayStartHour.HasValue)
            s.ReportDayStartHour = Math.Clamp(dto.ReportDayStartHour.Value, 0, 23);
        var receiptDefaults = await ReceiptStoreDefaultsAsync(storeId);
        if (dto.ExtraJson != null)
        {
            s.ExtraJson = PosBidaLightHelper.KeepServerNode(dto.ExtraJson, s.ExtraJson);
            s.ExtraJson = PosSellProfileDefaults.KeepManualFlags(s.ExtraJson, before.ExtraJson);
            if (receiptDefaults is { } rd)
                s.ExtraJson = DropEchoedReceiptStoreDefault(before.ExtraJson, s.ExtraJson, rd.Name, rd.Address, rd.Phone);
        }
        if (dto.SetDefaultHourlyProductId)
        {
            var pid = dto.DefaultHourlyProductId;
            if (pid is null || pid == Guid.Empty)
                s.DefaultHourlyProductId = null;
            else if (pid == s.DefaultHourlyProductId || pid == staleHourlyProductId)
            {
                // Không đổi (hoặc máy gửi lại SP vừa bị xóa) → không kiểm lại, giữ như trên.
            }
            else
            {
                if (!await IsTimedServiceProductAsync(storeId, pid.Value))
                    return BadRequest(AppResponse<SellSettingsDto>.Fail(
                        "SP tính giờ mặc định không hợp lệ (cần dịch vụ theo giờ/phút/block/ngày)"));
                s.DefaultHourlyProductId = pid;
            }
        }

        // Đổi ngành: chức năng đang có dữ liệu / đã thu tiền (gói buổi khách còn dư, dịch vụ tính giờ, báo chế biến)
        // giữ lại dù ngành mới mặc định tắt — kể cả khi máy gửi kèm cờ theo bảng mặc định.
        List<string>? keptFeatures = null;
        if (applyDefaults && previousProfile != profile)
        {
            keptFeatures = (await ProfileChangeImpactAsync(storeId, before, s, apply: true))
                .Where(i => i.Kept).Select(i => i.Label).ToList();
            if (keptFeatures.Count == 0) keptFeatures = null;
        }

        // Mỗi nhóm thiết lập cần quyền riêng (thu ngân không đổi được thuế / tên in hóa đơn…).
        var denied = await FirstDeniedSellSectionAsync(SellSettingsAccess.ChangedSections(before, s));
        if (denied != null)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<SellSettingsDto>.Fail(
                $"Tài khoản không có quyền sửa {denied.Label}."));

        // Đổi cách dùng bàn / tính giờ / báo bếp khi còn bàn đang mở: kiểm tra và lưu trong khóa sơ đồ (máy khác không
        // mở bàn chen giữa).
        await using var floorTx = FloorFlagsChanged(before, s) && PosFloorOpGuard.IsPostgres(db)
            ? await db.Database.BeginTransactionAsync()
            : null;
        if (floorTx != null)
            await PosFloorOpGuard.LockStoreFloorAsync(db, storeId);
        if (await LiveFloorBlockMessageAsync(storeId, before, s) is { } floorBlock)
            return BadRequest(AppResponse<SellSettingsDto>.Fail(floorBlock));

        // Lưu thường (không đổi ngành) mà đổi tùy chọn theo ngành → ghi nhớ đã tự chỉnh, đổi ngành sau không ghi đè.
        if (!applyDefaults)
            s.ExtraJson = PosSellProfileDefaults.WithManualFlags(s.ExtraJson,
                PosSellProfileDefaults.ChangedPreferenceKeys(prefsBefore, s));

        s.IsActive = true;
        s.UpdatedAt = DateTime.UtcNow;
        s.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync();
        if (floorTx != null)
            await floorTx.CommitAsync();
        HttpContext.RequestServices.GetService<Microsoft.Extensions.Caching.Memory.IMemoryCache>()
            ?.Remove(CustomerDisplayCodeCacheKey(storeId));
        // Trả cùng dạng với GET (receiptStore đã điền mặc định) để máy giữ bản đúng.
        var saved = MapSettings(s) with { KeptFeatures = keptFeatures };
        if (receiptDefaults is { } d)
            saved = saved with { ExtraJson = WithReceiptStoreDefault(saved.ExtraJson, d.Name, d.Address, d.Phone) };
        return Ok(AppResponse<SellSettingsDto>.Success(saved));
    }

    async Task<SellSettingsAccess.Section?> FirstDeniedSellSectionAsync(IEnumerable<SellSettingsAccess.Section> sections)
    {
        var ct = HttpContext.RequestAborted;
        foreach (var sec in sections)
        {
            var ok = false;
            foreach (var module in sec.Modules)
            foreach (var action in sec.Actions)
            {
                if (await permissionService.HasPermissionAsync(CurrentUserId, CurrentUserRole, CurrentStoreId, module, action, ct))
                {
                    ok = true;
                    break;
                }
            }
            if (!ok) return sec;
        }
        return null;
    }

    /// <summary>Dịch vụ tính giờ / phút / block / ngày còn sống của cửa hàng.</summary>
    Task<bool> IsTimedServiceProductAsync(Guid storeId, Guid productId) =>
        db.PosProducts.AsNoTracking().AnyAsync(p =>
            p.Id == productId && p.StoreId == storeId && p.Deleted == null
            && p.ProductType == PosProductType.Service
            && timedModes.Contains(p.ServiceBillingMode));

    /// <summary>
    /// SP tính giờ mặc định không còn hợp lệ → bỏ chọn trên <paramref name="s"/> (chưa lưu). Trả id vừa bỏ (null nếu
    /// vẫn hợp lệ / chưa chọn).
    /// </summary>
    async Task<Guid?> ClearStaleDefaultHourlyProductAsync(PosStoreSellSettings s, Guid storeId)
    {
        if (s.DefaultHourlyProductId is not { } pid) return null;
        if (pid != Guid.Empty && await IsTimedServiceProductAsync(storeId, pid)) return null;
        s.DefaultHourlyProductId = null;
        return pid;
    }

    static void ApplySellSettingsFlags(
        PosStoreSellSettings s, SellSettingsSaveDto dto, bool applyDefaults)
    {
        // applyDefaults: client có thể gửi kèm cờ sau withProfileDefaults — ưu tiên nếu có.
        // !applyDefaults: chỉ patch các cờ được gửi.
        if (applyDefaults || dto.EnableResources.HasValue)
        {
            if (dto.EnableResources.HasValue) s.EnableResources = dto.EnableResources.Value;
        }
        if (applyDefaults || dto.EnableHourlyBilling.HasValue)
        {
            if (dto.EnableHourlyBilling.HasValue) s.EnableHourlyBilling = dto.EnableHourlyBilling.Value;
        }
        if (applyDefaults || dto.EnableSessionPacks.HasValue)
        {
            if (dto.EnableSessionPacks.HasValue) s.EnableSessionPacks = dto.EnableSessionPacks.Value;
        }
        if (applyDefaults || dto.RequireResourceOnSale.HasValue)
        {
            if (dto.RequireResourceOnSale.HasValue) s.RequireResourceOnSale = dto.RequireResourceOnSale.Value;
        }
        if (applyDefaults || dto.ShowFloorPlan.HasValue)
        {
            if (dto.ShowFloorPlan.HasValue) s.ShowFloorPlan = dto.ShowFloorPlan.Value;
        }
        if (applyDefaults || dto.AllowProvisionalBill.HasValue)
        {
            if (dto.AllowProvisionalBill.HasValue) s.AllowProvisionalBill = dto.AllowProvisionalBill.Value;
        }
        if (applyDefaults || dto.EnableMultiDeviceDraftLock.HasValue)
        {
            if (dto.EnableMultiDeviceDraftLock.HasValue)
                s.EnableMultiDeviceDraftLock = dto.EnableMultiDeviceDraftLock.Value;
        }
        if (applyDefaults || dto.PromptGuestCountOnOpen.HasValue)
        {
            if (dto.PromptGuestCountOnOpen.HasValue)
                s.PromptGuestCountOnOpen = dto.PromptGuestCountOnOpen.Value;
        }
        if (applyDefaults || dto.AllowNegativeStock.HasValue)
        {
            if (dto.AllowNegativeStock.HasValue)
                s.AllowNegativeStock = dto.AllowNegativeStock.Value;
        }
        // Không theo ngành — chỉ bật khi cửa hàng chọn trong thiết lập.
        if (dto.EnableCashierShift.HasValue)
            s.EnableCashierShift = dto.EnableCashierShift.Value;
        if (dto.EnableQrTableOrder.HasValue)
            s.EnableQrTableOrder = dto.EnableQrTableOrder.Value;
        if (dto.EnableQrOrderAutoPrint.HasValue)
            s.EnableQrOrderAutoPrint = dto.EnableQrOrderAutoPrint.Value;
        if (dto.LoyaltyEnabled.HasValue)
            s.LoyaltyEnabled = dto.LoyaltyEnabled.Value;
        if (dto.LoyaltyEarnPerAmount.HasValue)
            s.LoyaltyEarnPerAmount = Math.Max(0, dto.LoyaltyEarnPerAmount.Value);
        if (dto.LoyaltyRedeemValue.HasValue)
            s.LoyaltyRedeemValue = Math.Max(0, dto.LoyaltyRedeemValue.Value);
        if (dto.LoyaltyMaxRedeemPercent.HasValue)
            s.LoyaltyMaxRedeemPercent = Math.Clamp(dto.LoyaltyMaxRedeemPercent.Value, 1, 100);
        if (dto.LoyaltyRefundRedeemOnReturn.HasValue)
            s.LoyaltyRefundRedeemOnReturn = dto.LoyaltyRefundRedeemOnReturn.Value;
        if (dto.EnableStaffCommission.HasValue)
            s.EnableStaffCommission = dto.EnableStaffCommission.Value;
        if (dto.RequireStaffOnService.HasValue)
            s.RequireStaffOnService = dto.RequireStaffOnService.Value;
    }

    async Task<int> CountLiveResourceSessionsAsync(Guid storeId) =>
        await db.PosResourceSessions.AsNoTracking().CountAsync(s =>
            s.StoreId == storeId && s.Deleted == null
            && (s.Status == PosResourceSessionStatus.Open
                || s.Status == PosResourceSessionStatus.Paused));

    async Task<PosStoreSellSettings?> LoadSellSettingsAsync(Guid storeId) =>
        await db.PosStoreSellSettings.AsNoTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null);

    async Task<ActionResult?> RequireResourcesEnabledAsync(Guid storeId)
    {
        var s = await LoadSellSettingsAsync(storeId);
        if (s == null || !s.EnableResources)
        {
            return BadRequest(AppResponse<object>.Fail(
                "Hồ sơ ngành hiện tại không bật bàn/tài nguyên phục vụ."));
        }
        return null;
    }

    async Task<ActionResult?> RequireRestaurantKitchenAsync(Guid storeId)
    {
        var s = await LoadSellSettingsAsync(storeId);
        // Nhà hàng mặc định có báo chế biến; ngành khác (karaoke, salon…) bật bằng «Nút dưới hóa đơn:
        // Báo chế biến» trong Màn hình bán hàng (ExtraJson.invoiceActionButton = "kitchen").
        if (s == null || (s.SellProfile != PosSellProfile.Restaurant && !KitchenButtonChosen(s.ExtraJson)))
        {
            return BadRequest(AppResponse<object>.Fail(
                "Báo chế biến chưa bật — vào Thiết lập SBOX › Màn hình bán hàng, chọn «Nút dưới hóa đơn» là Báo chế biến."));
        }
        return null;
    }

    static bool KitchenButtonChosen(string? extraJson)
    {
        if (string.IsNullOrWhiteSpace(extraJson)) return false;
        try
        {
            using var doc = System.Text.Json.JsonDocument.Parse(extraJson);
            return doc.RootElement.ValueKind == System.Text.Json.JsonValueKind.Object
                && doc.RootElement.TryGetProperty("invoiceActionButton", out var v)
                && v.ValueKind == System.Text.Json.JsonValueKind.String
                && v.GetString() == "kitchen";
        }
        catch (System.Text.Json.JsonException)
        {
            return false;
        }
    }

    async Task<ActionResult?> RequireProvisionalBillAsync(Guid storeId)
    {
        var s = await LoadSellSettingsAsync(storeId);
        if (s == null || !s.AllowProvisionalBill)
        {
            return BadRequest(AppResponse<object>.Fail(
                "Hồ sơ ngành hiện tại không cho phép tạm tính."));
        }
        if (!await CanPrintProvisionalBillAsync())
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(
                "Tài khoản không có quyền «In tạm tính» — nhờ chủ / quản lý tick trong Phân quyền."));
        return null;
    }

    /// <summary>Quyền con «In tạm tính» (PosSellPrintBill · Duyệt). Chủ cửa hàng luôn có.</summary>
    async Task<bool> CanPrintProvisionalBillAsync(CancellationToken ct = default) =>
        IsAdmin || await permissionService.HasPermissionAsync(
            CurrentUserId, CurrentUserRole, CurrentStoreId, "PosSellPrintBill", ModulePermissionAction.Approve, ct);

    static bool TryParseSellProfile(string? raw, out PosSellProfile profile) =>
        PosSellProfileDefaults.TryParse(raw, out profile);

    static SellSettingsDto MapSettings(PosStoreSellSettings s) => new(
        s.Id, s.SellProfile.ToString(), s.DefaultSellMode,
        s.EnableResources, s.EnableHourlyBilling, s.EnableSessionPacks,
        s.RequireResourceOnSale, s.ShowFloorPlan, s.AllowProvisionalBill,
        s.EnableMultiDeviceDraftLock, s.PromptGuestCountOnOpen,
        s.AllowNegativeStock, s.EnableCashierShift, s.EnableQrTableOrder,
        s.EnableQrOrderAutoPrint,
        Math.Clamp(s.ReportDayStartHour, 0, 23),
        s.DefaultHourlyProductId, s.ExtraJson,
        s.LoyaltyEnabled, s.LoyaltyEarnPerAmount, s.LoyaltyRedeemValue, s.LoyaltyMaxRedeemPercent,
        s.EnableStaffCommission, s.RequireStaffOnService, s.LoyaltyRefundRedeemOnReturn);

    // ── Areas / resources ─────────────────────────────────────────────────────

    public record AreaDto(Guid Id, string Name, string? Code, int SortOrder, string? AreaType, bool IsActive);

    /// <summary>DTO class — tránh JSON bind sai với positional record (giống layout).</summary>
    public class AreaSaveDto
    {
        public string Name { get; set; } = "";
        public string? Code { get; set; }
        public int SortOrder { get; set; }
        public string? AreaType { get; set; }
        public bool IsActive { get; set; } = true;
    }

    public class AreaSortItemDto
    {
        public Guid Id { get; set; }
        public int SortOrder { get; set; }
    }

    public class AreaSortBatchDto
    {
        public List<AreaSortItemDto> Items { get; set; } = [];
    }

    public record ResourceDto(
        Guid Id, Guid AreaId, string AreaName, string Code, string Name,
        string ResourceKind, int Capacity, int SortOrder, decimal? DefaultHourlyRate,
        bool IsActive, string OccupancyStatus, Guid? OpenSessionId, Guid? OpenOrderId,
        DateTime? SessionStartedAt,
        int ElapsedMinutes = 0,
        decimal Subtotal = 0,
        int LineCount = 0,
        int PendingKitchenCount = 0,
        int GuestCount = 0,
        bool BillRequested = false,
        bool NeedsCleaning = false,
        string? OrderNo = null,
        double? LayoutX = null,
        double? LayoutY = null,
        double LayoutW = 120,
        double LayoutH = 100,
        Guid? ReservationId = null,
        string? ReservationCustomerName = null,
        string? ReservationPhone = null,
        int ReservationGuestCount = 0,
        int ReservationPreOrderCount = 0,
        DateTime? ReservationReservedAt = null,
        DateTime? ReservationReservedUntil = null,
        string? LockedByDeviceId = null,
        string? LockedByDeviceName = null,
        string? LockedByDisplayName = null,
        DateTime? LockExpiresAt = null,
        /// <summary>Máy đang giữ khóa sửa đơn (≠ phiên mở bàn).</summary>
        bool TableSessionOpen = false,
        /// <summary>Còn phiên/đơn nhưng không ai đang sửa (đã về sơ đồ).</summary>
        bool HasParkedBill = false,
        int AccumulatedPauseMinutes = 0,
        DateTime? PausedAt = null,
        Guid? DefaultServiceProductId = null,
        decimal ReservationDepositPaid = 0,
        decimal ReservationDepositAmount = 0,
        string? ReservationDepositStatus = null,
        int DraftBillCount = 1,
        List<ResourceDraftBillDto>? DraftBills = null,
        /// <summary>Gói giờ đang chạy hết sớm nhất (UTC, đã cộng phút tạm dừng) — ô bàn đếm ngược.</summary>
        DateTime? TimerEndsAt = null,
        string? TimerName = null,
        int TimerAlertBeforeMinutes = 5,
        /// <summary>Đã chốt tiền giờ lúc (UTC).</summary>
        DateTime? BillingLockedAt = null,
        /// <summary>Nhật ký các khoảng tạm dừng của phiên — app trừ đúng phần dừng chồng lên từng dòng giờ như máy chủ.</summary>
        string? PauseLog = null);

    public record ResourceDraftBillDto(
        Guid Id, string OrderNo, decimal Subtotal, int LineCount, bool IsSplit);

    /// <summary>Khóa còn TTL nhưng heartbeat (LockedAt) quá cũ → coi là tạm rời.</summary>
    const int ActiveTableEditSeconds = 45;

    static int ResolveOpenGuestCount(int? guestCount) =>
        guestCount is > 0 ? guestCount.Value : 1;

    static bool IsActiveTableEdit(DateTime? lockExpiresAt, DateTime? lockedAt, DateTime utcNow)
    {
        if (lockExpiresAt == null || lockExpiresAt.Value <= utcNow) return false;
        if (!lockedAt.HasValue) return true;
        return (utcNow - lockedAt.Value).TotalSeconds <= ActiveTableEditSeconds;
    }

    /// <summary>DTO class — ResourceKind dạng string để bind chắc chắn từ Flutter.</summary>
    public class ResourceSaveDto
    {
        public Guid AreaId { get; set; }
        public string Code { get; set; } = "";
        public string Name { get; set; } = "";
        public string? ResourceKind { get; set; }
        public int Capacity { get; set; } = 1;
        public int SortOrder { get; set; }
        public decimal? DefaultHourlyRate { get; set; }

        Guid? _defaultServiceProductId;

        /// <summary>
        /// SP tính giờ của bàn. Sửa bàn: body KHÔNG có khóa này → giữ SP đang lưu; có khóa (kể cả null) → đặt theo đó.
        /// Trước đây form sửa chỉ tải 200 dịch vụ đầu — SP của bàn ngoài danh sách bị gửi null và mất.
        /// </summary>
        public Guid? DefaultServiceProductId
        {
            get => _defaultServiceProductId;
            set
            {
                _defaultServiceProductId = value;
                DefaultServiceProductIdSent = true;
            }
        }

        [System.Text.Json.Serialization.JsonIgnore]
        public bool DefaultServiceProductIdSent { get; private set; }

        public bool IsActive { get; set; } = true;
        public double? LayoutX { get; set; }
        public double? LayoutY { get; set; }
        public double? LayoutW { get; set; }
        public double? LayoutH { get; set; }
    }

    static PosResourceKind ParseResourceKind(string? raw) =>
        Enum.TryParse<PosResourceKind>(raw, ignoreCase: true, out var k) ? k : PosResourceKind.Table;

    [HttpGet("service-areas")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<AreaDto>>>> GetAreas()
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<AreaDto>>.Fail("Thiếu cửa hàng"));
        var q = db.PosServiceAreas.AsNoTracking()
            .Where(a => a.StoreId == storeId && a.Deleted == null);
        var restricted = await GetRestrictedAreaIdsAsync(storeId);
        if (restricted != null)
            q = q.Where(a => restricted.Contains(a.Id));
        var list = await q
            .OrderBy(a => a.SortOrder).ThenBy(a => a.Name)
            .Select(a => new AreaDto(a.Id, a.Name, a.Code, a.SortOrder, a.AreaType, a.IsActive))
            .ToListAsync();
        return Ok(AppResponse<List<AreaDto>>.Success(list));
    }

    // Thiết lập sơ đồ (khu / bàn / vị trí) = quyền Sửa «Thiết lập SBOX» (cùng mục «Sơ đồ bàn» trong Thiết lập).
    // Trước đây chỉ cần Sửa bán hàng — mẫu Thu ngân / Phục vụ có quyền đó nên sửa / xóa được sơ đồ.
    [HttpPost("service-areas")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("layoutChanged")]
    [RequireModulePermission(FloorSetupModule, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<AreaDto>>> CreateArea([FromBody] AreaSaveDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<AreaDto>.Fail("Thiếu cửa hàng"));
        if (dto == null)
            return BadRequest(AppResponse<AreaDto>.Fail("Thiếu dữ liệu"));
        var name = dto.Name?.Trim() ?? "";
        if (name.Length == 0)
            return BadRequest(AppResponse<AreaDto>.Fail("Tên khu vực bắt buộc"));

        var entity = new PosServiceArea
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Name = name,
            Code = string.IsNullOrWhiteSpace(dto.Code) ? null : dto.Code.Trim(),
            SortOrder = dto.SortOrder,
            AreaType = string.IsNullOrWhiteSpace(dto.AreaType) ? null : dto.AreaType.Trim(),
            IsActive = dto.IsActive,
            CreatedBy = CurrentUserEmail,
        };
        db.PosServiceAreas.Add(entity);
        await db.SaveChangesAsync();
        return Ok(AppResponse<AreaDto>.Success(
            new AreaDto(entity.Id, entity.Name, entity.Code, entity.SortOrder, entity.AreaType, entity.IsActive)));
    }

    /// <summary>Sắp xếp thứ tự nhóm/khu vực — đặt trước route {id}.</summary>
    [HttpPut("service-areas/sort")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("layoutChanged")]
    [RequireModulePermission(FloorSetupModule, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> SortAreas([FromBody] AreaSortBatchDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (dto?.Items == null || dto.Items.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Không có thứ tự"));

        var saved = 0;
        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;
        foreach (var item in dto.Items)
        {
            if (item.Id == Guid.Empty) continue;
            saved += await db.PosServiceAreas
                .Where(a => a.Id == item.Id && a.StoreId == storeId && a.Deleted == null)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(a => a.SortOrder, item.SortOrder)
                    .SetProperty(a => a.UpdatedAt, now)
                    .SetProperty(a => a.UpdatedBy, by));
        }

        if (saved == 0)
            return BadRequest(AppResponse<object>.Fail("Không khớp khu vực nào"));
        return Ok(AppResponse<object>.Success(new { saved }));
    }

    [HttpPut("service-areas/{id:guid}")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("layoutChanged")]
    [RequireModulePermission(FloorSetupModule, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<AreaDto>>> UpdateArea(Guid id, [FromBody] AreaSaveDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<AreaDto>.Fail("Thiếu cửa hàng"));
        if (dto == null)
            return BadRequest(AppResponse<AreaDto>.Fail("Thiếu dữ liệu"));

        var name = dto.Name?.Trim() ?? "";
        if (name.Length == 0)
            return BadRequest(AppResponse<AreaDto>.Fail("Tên khu vực bắt buộc"));

        var code = string.IsNullOrWhiteSpace(dto.Code) ? null : dto.Code.Trim();
        var areaType = string.IsNullOrWhiteSpace(dto.AreaType) ? null : dto.AreaType.Trim();
        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;

        var n = await db.PosServiceAreas
            .Where(a => a.Id == id && a.StoreId == storeId && a.Deleted == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(a => a.Name, name)
                .SetProperty(a => a.Code, code)
                .SetProperty(a => a.SortOrder, dto.SortOrder)
                .SetProperty(a => a.AreaType, areaType)
                .SetProperty(a => a.IsActive, dto.IsActive)
                .SetProperty(a => a.UpdatedAt, now)
                .SetProperty(a => a.UpdatedBy, by));
        if (n == 0)
            return NotFound(AppResponse<AreaDto>.Fail("Không tìm thấy khu vực"));
        ZKTecoADMS.Api.Controllers.Filters.ActivityTrail.Updated(HttpContext, "PosServiceArea", id, name, ("Name", null, name), ("IsActive", null, dto.IsActive ? "Có" : "Không"));

        return Ok(AppResponse<AreaDto>.Success(
            new AreaDto(id, name, code, dto.SortOrder, areaType, dto.IsActive)));
    }

    [HttpDelete("service-areas/{id:guid}")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("layoutChanged")]
    [RequireModulePermission(FloorSetupModule, ModulePermissionAction.Edit)]
    [RequireAnyModulePermission(ModulePermissionAction.Delete, "PosSell", FloorSetupModule)]
    public async Task<ActionResult<AppResponse<object>>> DeleteArea(Guid id)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        // Trong khóa sơ đồ: máy khác không mở bàn / thêm món / đặt bàn chen giữa lúc kiểm tra và xóa.
        return await RunFloorOpAsync(storeId, () => DeleteAreaCore(id, storeId));
    }

    async Task<ActionResult<AppResponse<object>>> DeleteAreaCore(Guid id, Guid storeId)
    {
        var exists = await db.PosServiceAreas.AnyAsync(a =>
            a.Id == id && a.StoreId == storeId && a.Deleted == null);
        if (!exists)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy khu vực"));

        var resourceIds = await db.PosServiceResources
            .Where(r => r.AreaId == id && r.StoreId == storeId && r.Deleted == null)
            .Select(r => r.Id)
            .ToListAsync();

        if (await ResourcesBusyReasonAsync(db, storeId, resourceIds, many: true) is { } busy)
            return BadRequest(AppResponse<object>.Fail(busy));

        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;

        // Soft-delete toàn bộ bàn/ghế/phòng trong nhóm (trống).
        if (resourceIds.Count > 0)
        {
            await db.PosServiceResources
                .Where(r => resourceIds.Contains(r.Id) && r.StoreId == storeId && r.Deleted == null)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(r => r.Deleted, now)
                    .SetProperty(r => r.DeletedBy, by)
                    .SetProperty(r => r.UpdatedAt, now)
                    .SetProperty(r => r.UpdatedBy, by));
        }

        var n = await db.PosServiceAreas
            .Where(a => a.Id == id && a.StoreId == storeId && a.Deleted == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(a => a.Deleted, now)
                .SetProperty(a => a.DeletedBy, by)
                .SetProperty(a => a.UpdatedAt, now)
                .SetProperty(a => a.UpdatedBy, by));

        if (n == 0)
            return NotFound(AppResponse<object>.Fail("Không xóa được khu vực"));
        var areaName = await db.PosServiceAreas.IgnoreQueryFilters().AsNoTracking()
            .Where(a => a.Id == id).Select(a => a.Name).FirstOrDefaultAsync();
        ZKTecoADMS.Api.Controllers.Filters.ActivityTrail.Deleted(HttpContext, "PosServiceArea", id,
            resourceIds.Count > 0 ? $"{areaName} (kèm {resourceIds.Count} bàn / phòng)" : areaName);

        return Ok(AppResponse<object>.Success(new { deleted = true, id }));
    }

    [HttpGet("service-resources")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<ResourceDto>>>> GetResources(
        [FromQuery] Guid? areaId = null,
        [FromQuery] bool heal = true)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<ResourceDto>>.Fail("Thiếu cửa hàng"));

        await ExpireOverdueReservationsAsync(storeId);

        var q = db.PosServiceResources.AsNoTracking()
            .Include(r => r.Area)
            .Where(r => r.StoreId == storeId && r.Deleted == null);
        var restricted = await GetRestrictedAreaIdsAsync(storeId);
        if (restricted != null)
            q = q.Where(r => restricted.Contains(r.AreaId));
        q = ApplyResourceBranchScope(q);
        if (areaId.HasValue)
        {
            if (restricted != null && !restricted.Contains(areaId.Value))
                return Ok(AppResponse<List<ResourceDto>>.Success([]));
            q = q.Where(r => r.AreaId == areaId);
        }

        var resources = await q.OrderBy(r => r.SortOrder).ThenBy(r => r.Code).ToListAsync();
        var resourceIds = resources.Select(r => r.Id).ToList();
        var openSessions = await db.PosResourceSessions.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused)
                && resourceIds.Contains(s.ResourceId))
            .ToListAsync();

        // Heal orphan chỉ khi heal=true (mở sơ đồ / thao tác). Poll silent gửi heal=false.
        var orphanOrderIds = openSessions
            .Where(s => s.SaleOrderId.HasValue)
            .Select(s => s.SaleOrderId!.Value)
            .Distinct()
            .ToList();
        if (heal && (orphanOrderIds.Count > 0 || openSessions.Any(s => !s.SaleOrderId.HasValue)))
        {
            var draftAlive = await db.PosSaleOrders.AsNoTracking()
                .Where(o => orphanOrderIds.Contains(o.Id) && o.StoreId == storeId
                    && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft)
                .Select(o => o.Id)
                .ToListAsync();
            var draftSet = draftAlive.ToHashSet();
            var orphanSessionIds = openSessions
                .Where(s => !s.SaleOrderId.HasValue || !draftSet.Contains(s.SaleOrderId.Value))
                .Select(s => s.Id)
                .ToList();
            if (orphanSessionIds.Count > 0)
            {
                var nowHeal = DateTime.UtcNow;
                var dirtyResourceIds = openSessions
                    .Where(s => orphanSessionIds.Contains(s.Id))
                    .Select(s => s.ResourceId)
                    .Distinct()
                    .ToList();
                // ExecuteUpdate — tránh lỗi tracking AsNoTracking khi heal.
                await db.PosResourceSessions
                    .Where(s => orphanSessionIds.Contains(s.Id) && s.StoreId == storeId
                        && s.Deleted == null
                        && (s.Status == PosResourceSessionStatus.Open
                            || s.Status == PosResourceSessionStatus.Paused))
                    .ExecuteUpdateAsync(s => s
                        .SetProperty(x => x.Status, PosResourceSessionStatus.Closed)
                        .SetProperty(x => x.EndedAt, nowHeal)
                        .SetProperty(x => x.UpdatedAt, nowHeal)
                        .SetProperty(x => x.UpdatedBy, CurrentUserEmail));
                if (dirtyResourceIds.Count > 0)
                {
                    await db.PosServiceResources
                        .Where(r => dirtyResourceIds.Contains(r.Id) && r.StoreId == storeId
                            && r.Deleted == null)
                        .ExecuteUpdateAsync(r => r
                            .SetProperty(x => x.NeedsCleaning, false)
                            .SetProperty(x => x.UpdatedAt, nowHeal)
                            .SetProperty(x => x.UpdatedBy, CurrentUserEmail));
                }
                openSessions = await db.PosResourceSessions.AsNoTracking()
                    .Where(s => s.StoreId == storeId && s.Deleted == null
                        && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused)
                        && resourceIds.Contains(s.ResourceId))
                    .ToListAsync();
                resources = await q.OrderBy(r => r.SortOrder).ThenBy(r => r.Code).ToListAsync();
            }
        }

        // Ưu tiên phiên đã xin tạm tính — tránh chọn nhầm phiên mới hơn chưa gắn cờ.
        var openByResource = openSessions.GroupBy(s => s.ResourceId)
            .ToDictionary(
                g => g.Key,
                g => g.OrderByDescending(x => x.BillRequested)
                    .ThenByDescending(x => x.StartedAt)
                    .First());

        var orderIds = openByResource.Values
            .Where(s => s.SaleOrderId.HasValue)
            .Select(s => s.SaleOrderId!.Value)
            .Distinct()
            .ToList();
        // Chỉ meta đơn Draft còn sống — đơn đã TT không được hiện Occupied.
        var orderMeta = orderIds.Count == 0
            ? new Dictionary<Guid, (string OrderNo, decimal Subtotal, int LineCount, int PendingKitchen,
                string? LockedByDeviceId, string? LockedByDeviceName, string? LockedByDisplayName,
                DateTime? LockExpiresAt, DateTime? LockedAt)>()
            : await db.PosSaleOrders.AsNoTracking()
                .Where(o => orderIds.Contains(o.Id) && o.StoreId == storeId
                    && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft)
                .Select(o => new
                {
                    o.Id,
                    o.OrderNo,
                    Subtotal = o.Lines.Where(l => l.Deleted == null).Sum(l => l.LineTotal),
                    LineCount = o.Lines.Count(l => l.Deleted == null),
                    PendingKitchen = o.Lines.Count(l =>
                        l.Deleted == null && ((l.Qty - l.KitchenSentQty) > 0.0001m || l.KitchenContentPending)),
                    o.LockedByDeviceId,
                    o.LockedByDeviceName,
                    o.LockedByDisplayName,
                    o.LockExpiresAt,
                    o.LockedAt,
                })
                .ToDictionaryAsync(
                    x => x.Id,
                    x => (x.OrderNo, x.Subtotal, x.LineCount, x.PendingKitchen,
                        x.LockedByDeviceId, x.LockedByDeviceName, x.LockedByDisplayName,
                        x.LockExpiresAt, x.LockedAt));

        // Gói giờ (đếm ngược) đang chạy trên đơn của bàn: thời điểm hết gói sớm nhất.
        var packageTimers = orderIds.Count == 0
            ? []
            : await (from l in db.PosSaleOrderLines.AsNoTracking()
                     join p in db.PosProducts.AsNoTracking() on l.ProductId equals p.Id
                     where orderIds.Contains(l.SaleOrderId) && l.StoreId == storeId && l.Deleted == null
                         && p.TimePackageMinutes > 0 && l.ServiceStartedAt != null && l.ServiceEndedAt == null
                     select new { l.SaleOrderId, l.ServiceStartedAt, l.Qty, p.TimePackageMinutes, p.Name, p.TimeAlertBeforeMinutes })
                .ToListAsync();
        var timerByOrder = packageTimers
            .Select(t => new
            {
                t.SaleOrderId,
                Ends = t.ServiceStartedAt!.Value.AddMinutes((double)(t.TimePackageMinutes * Math.Max(1m, t.Qty))),
                t.Name,
                t.TimeAlertBeforeMinutes,
            })
            .GroupBy(t => t.SaleOrderId)
            .ToDictionary(g => g.Key, g => g.OrderBy(x => x.Ends).First());

        // Draft mồ côi trên bàn (không phải đơn phiên hiện tại) — tránh hiện Holding giả.
        // Không lọc theo còn món: bàn vừa claim (chưa chọn món) vẫn phải lộ khóa ngay,
        // nếu không máy khác chỉ thấy «đang sửa» sau khi có món đầu tiên.
        var orphanDraftMeta = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null
                && o.Status == PosSaleOrderStatus.Draft
                && o.ServiceResourceId != null
                && resourceIds.Contains(o.ServiceResourceId.Value)
                && (o.Lines.Any(l => l.Deleted == null)
                    || (o.LockExpiresAt != null && o.SplitFromOrderId == null)))
            .Select(o => new
            {
                ResourceId = o.ServiceResourceId!.Value,
                o.Id,
                o.OrderNo,
                LineCount = o.Lines.Count(l => l.Deleted == null),
                Subtotal = o.Lines.Where(l => l.Deleted == null).Sum(l => l.LineTotal),
                PendingKitchen = o.Lines.Count(l =>
                    l.Deleted == null && ((l.Qty - l.KitchenSentQty) > 0.0001m || l.KitchenContentPending)),
                o.LockedByDeviceId,
                o.LockedByDeviceName,
                o.LockedByDisplayName,
                o.LockExpiresAt,
                o.LockedAt,
                IsSplit = o.SplitFromOrderId != null,
            })
            .ToListAsync();
        // Tiền giờ đang chạy (karaoke / bi-a): dòng tính giờ chỉ lưu tiền lúc thêm / lúc mở phòng — sơ đồ
        // trước hiện số cũ (phòng hát 71 giờ hiện 30.000đ phí mở phòng). Cộng phần tiền giờ tính tới hiện tại.
        var liveExtraByOrder = await LiveTimedExtraAsync(storeId,
            orderIds.Concat(orphanDraftMeta.Select(x => x.Id)).Distinct().ToList());
        decimal LiveExtra(Guid orderId) => liveExtraByOrder.GetValueOrDefault(orderId);
        orderMeta = orderMeta.ToDictionary(kv => kv.Key, kv =>
        {
            var v = kv.Value;
            v.Subtotal += LiveExtra(kv.Key);
            return v;
        });
        orphanDraftMeta = orphanDraftMeta
            .Select(x => x with { Subtotal = x.Subtotal + LiveExtra(x.Id) })
            .ToList();

        var orphanByResource = orphanDraftMeta
            .GroupBy(x => x.ResourceId)
            .ToDictionary(
                g => g.Key,
                g => g.OrderByDescending(x => x.LineCount).First());
        var draftsByResource = orphanDraftMeta
            .GroupBy(x => x.ResourceId)
            .ToDictionary(g => g.Key, g => g.ToList());

        // Phiên còn Open nhưng đơn không còn Draft → bỏ khỏi map (không hiện đang dùng).
        foreach (var kv in openByResource.ToList())
        {
            var sess = kv.Value;
            if (!sess.SaleOrderId.HasValue) continue;
            if (!orderMeta.ContainsKey(sess.SaleOrderId.Value))
                openByResource.Remove(kv.Key);
        }

        var reservations = await db.PosResourceReservations.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null
                && x.Status == PosResourceReservationStatus.Booked
                && resourceIds.Contains(x.ResourceId))
            .OrderByDescending(x => x.ReservedAt)
            .ToListAsync();

        // Heal: classic / timed đang chồng phiên → Seated. Không đụng lịch timed tương lai.
        if (reservations.Count > 0)
        {
            var bookResourceIds = reservations.Select(b => b.ResourceId).Distinct().ToList();
            // Phiên chỉ chồng lịch khi bắt đầu quanh giờ đặt (≥ đầu khung lịch) → bỏ lịch sử cũ. Trước đây
            // màn sơ đồ bàn (hỏi mỗi 8–12 giây) tải MỌI phiên từ trước tới nay của các bàn có lịch đặt.
            var sessionsFrom = reservations
                .Min(b => BookingWindow(b).Start < b.ReservedAt ? BookingWindow(b).Start : b.ReservedAt)
                .AddHours(-1);
            var sessionsAfterBook = await db.PosResourceSessions.AsNoTracking()
                .Where(s => bookResourceIds.Contains(s.ResourceId) && s.Deleted == null
                    && s.StartedAt >= sessionsFrom)
                .Select(s => new { s.ResourceId, s.StartedAt })
                .ToListAsync();
            var nowHealBook = DateTime.UtcNow;
            var staleIds = reservations
                .Where(b => sessionsAfterBook.Any(s =>
                    s.ResourceId == b.ResourceId
                    && ReservationConflictsWithLiveSession(b, s.StartedAt, nowHealBook)))
                .Select(b => b.Id)
                .ToList();
            if (staleIds.Count > 0)
            {
                await db.PosResourceReservations
                    .Where(x => staleIds.Contains(x.Id) && x.Deleted == null
                        && x.Status == PosResourceReservationStatus.Booked)
                    .ExecuteUpdateAsync(s => s
                        .SetProperty(x => x.Status, PosResourceReservationStatus.Seated)
                        .SetProperty(x => x.UpdatedAt, nowHealBook)
                        .SetProperty(x => x.UpdatedBy, CurrentUserEmail)
                        .SetProperty(x => x.Deleted, nowHealBook));
                reservations = reservations.Where(b => !staleIds.Contains(b.Id)).ToList();
            }
        }

        var nowFloor = DateTime.UtcNow;
        var reserveByResource = reservations.GroupBy(x => x.ResourceId)
            .ToDictionary(g => g.Key, g => PickFloorBooking(g, nowFloor)!);

        var list = resources.Select(r =>
        {
            openByResource.TryGetValue(r.Id, out var sess);
            reserveByResource.TryGetValue(r.Id, out var booking);

            var elapsed = 0;
            decimal subtotal = 0;
            var lineCount = 0;
            var pendingKitchen = 0;
            string? orderNo = null;
            string? lockedByDeviceId = null;
            string? lockedByDeviceName = null;
            string? lockedByDisplayName = null;
            DateTime? lockExpiresAt = null;
            DateTime? lockedAt = null;
            Guid? displayOrderId = sess?.SaleOrderId;
            if (sess != null)
            {
                elapsed = PosServiceBillingHelper.CalcElapsedMinutes(
                    sess.StartedAt,
                    null,
                    sess.AccumulatedPauseMinutes,
                    sess.Status == PosResourceSessionStatus.Paused ? sess.PausedAt : null);
                if (sess.SaleOrderId.HasValue &&
                    orderMeta.TryGetValue(sess.SaleOrderId.Value, out var meta))
                {
                    orderNo = meta.OrderNo;
                    subtotal = meta.Subtotal;
                    lineCount = meta.LineCount;
                    pendingKitchen = meta.PendingKitchen;
                    lockedByDeviceId = meta.LockedByDeviceId;
                    lockedByDeviceName = meta.LockedByDeviceName;
                    lockedByDisplayName = meta.LockedByDisplayName;
                    lockExpiresAt = meta.LockExpiresAt;
                    lockedAt = meta.LockedAt;
                }
            }

            // Đơn mồ côi còn món trên bàn nhưng phiên đang trống → hiện Occupied đúng sự thật.
            // sessHasOrderMeta=false (phiên không gắn đơn / đơn không resolve được) → không có gì
            // để bảo vệ, lấy khóa của mồ côi luôn kể cả khi mồ côi chưa có món (mới Lấy quyền).
            var sessHasOrderMeta = sess?.SaleOrderId.HasValue == true
                && orderMeta.ContainsKey(sess.SaleOrderId.Value);
            if (orphanByResource.TryGetValue(r.Id, out var orphan)
                && (sess == null || sess.SaleOrderId != orphan.Id)
                && (!sessHasOrderMeta || orphan.LineCount > lineCount))
            {
                lineCount = orphan.LineCount;
                subtotal = orphan.Subtotal;
                pendingKitchen = Math.Max(pendingKitchen, orphan.PendingKitchen);
                orderNo ??= orphan.OrderNo;
                displayOrderId ??= orphan.Id;
                lockedByDeviceId = orphan.LockedByDeviceId;
                lockedByDeviceName = orphan.LockedByDeviceName;
                lockedByDisplayName = orphan.LockedByDisplayName;
                lockExpiresAt = orphan.LockExpiresAt;
                lockedAt = orphan.LockedAt;
            }
            else if (displayOrderId == null
                     && orphanByResource.TryGetValue(r.Id, out var orphanOnly)
                     && orphanOnly.LineCount > 0)
            {
                displayOrderId = orphanOnly.Id;
            }

            // Khóa hết TTL hoặc heartbeat cũ → «tạm rời», không hiện «đang sửa».
            var nowUtc = DateTime.UtcNow;
            var tableSessionOpen =
                IsActiveTableEdit(lockExpiresAt, lockedAt, nowUtc);
            if (!tableSessionOpen)
            {
                lockedByDeviceId = null;
                lockedByDeviceName = null;
                lockedByDisplayName = null;
                lockExpiresAt = null;
            }

            var preOrderCount = 0;
            if (!string.IsNullOrWhiteSpace(booking?.PreOrderJson))
            {
                try
                {
                    using var doc = System.Text.Json.JsonDocument.Parse(booking.PreOrderJson);
                    if (doc.RootElement.ValueKind == System.Text.Json.JsonValueKind.Array)
                        preOrderCount = doc.RootElement.GetArrayLength();
                }
                catch { /* ignore */ }
            }

            string status;
            // Lịch đặt (kể cả slot tương lai) thắng phiếu trống / holding 0 món —
            // không để phiên walk-in che ô ĐẶT trên sơ đồ bán.
            if (booking != null && lineCount <= 0) status = "Reserved";
            else if (sess == null && lineCount <= 0) status = "Free";
            else if (sess == null && lineCount > 0) status = "Occupied"; // draft mồ côi còn món
            else if (sess!.Status == PosResourceSessionStatus.Paused) status = "Paused";
            else if (sess.BillRequested) status = "BillRequested";
            else if (lineCount <= 0 && !tableSessionOpen) status = "Parked";
            else if (lineCount <= 0) status = "Holding";
            else status = "Occupied";

            var hasParkedBill = sess != null && !tableSessionOpen
                && status is "Parked" or "Occupied";

            draftsByResource.TryGetValue(r.Id, out var tableDrafts);
            var bills = (tableDrafts ?? [])
                .Where(x => x.LineCount > 0 || !x.IsSplit)
                .Select(x => new ResourceDraftBillDto(
                    x.Id, x.OrderNo, x.Subtotal, x.LineCount, x.IsSplit))
                .ToList();
            if (sess?.SaleOrderId is Guid soid
                && orderMeta.TryGetValue(soid, out var sm)
                && bills.All(b => b.Id != soid))
            {
                bills.Insert(0, new ResourceDraftBillDto(
                    soid, sm.OrderNo, sm.Subtotal, sm.LineCount, false));
            }
            if (bills.Count > 1)
            {
                lineCount = bills.Sum(b => b.LineCount);
                subtotal = bills.Sum(b => b.Subtotal);
            }

            return new ResourceDto(
                r.Id, r.AreaId, r.Area?.Name ?? "", r.Code, r.Name,
                r.ResourceKind.ToString(), r.Capacity, r.SortOrder, r.DefaultHourlyRate,
                r.IsActive,
                status,
                sess?.Id, displayOrderId ?? sess?.SaleOrderId, sess?.StartedAt,
                elapsed, subtotal, lineCount, pendingKitchen,
                sess?.GuestCount ?? booking?.GuestCount ?? 0,
                sess?.BillRequested ?? false,
                r.NeedsCleaning,
                orderNo,
                r.LayoutX, r.LayoutY, r.LayoutW, r.LayoutH,
                booking?.Id, booking?.CustomerName, booking?.Phone,
                booking?.GuestCount ?? 0, preOrderCount,
                // Giữ chỗ: hiện giờ khách đến (không phải lúc bấm đặt) — sơ đồ coi ReservedAt là giờ đến.
                booking == null ? null : (IsHoldBooking(booking) ? HoldArrival(booking) : booking.ReservedAt),
                booking == null || IsHoldBooking(booking) ? null : booking.ReservedUntil,
                lockedByDeviceId, lockedByDeviceName, lockedByDisplayName, lockExpiresAt,
                tableSessionOpen, hasParkedBill,
                sess?.AccumulatedPauseMinutes ?? 0,
                sess?.Status == PosResourceSessionStatus.Paused ? sess.PausedAt : null,
                r.DefaultServiceProductId,
                booking?.DepositPaid ?? 0,
                booking?.DepositAmount ?? 0,
                booking?.DepositStatus.ToString(),
                bills.Count == 0 ? 1 : bills.Count,
                bills,
                TimerEndsAt: sess?.SaleOrderId is Guid tso && timerByOrder.TryGetValue(tso, out var tm)
                    ? tm.Ends.AddMinutes(sess.AccumulatedPauseMinutes) : null,
                TimerName: sess?.SaleOrderId is Guid tso2 && timerByOrder.TryGetValue(tso2, out var tm2) ? tm2.Name : null,
                TimerAlertBeforeMinutes: sess?.SaleOrderId is Guid tso3 && timerByOrder.TryGetValue(tso3, out var tm3)
                    ? tm3.TimeAlertBeforeMinutes : 5,
                BillingLockedAt: sess?.BillingLockedAt,
                PauseLog: sess?.PauseLogJson);
        }).ToList();

        return Ok(AppResponse<List<ResourceDto>>.Success(list));
    }

    // Thiết lập sơ đồ (khu / bàn / vị trí) = quyền Sửa «Thiết lập SBOX»; thu ngân / phục vụ chỉ thao tác bán.
    [HttpPost("service-resources")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("layoutChanged")]
    [RequireModulePermission(FloorSetupModule, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> CreateResource([FromBody] ResourceSaveDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (dto == null)
            return BadRequest(AppResponse<object>.Fail("Thiếu dữ liệu"));
        var areaOk = await db.PosServiceAreas.AnyAsync(a =>
            a.Id == dto.AreaId && a.StoreId == storeId && a.Deleted == null);
        if (!areaOk) return BadRequest(AppResponse<object>.Fail("Khu vực không hợp lệ"));

        var code = dto.Code?.Trim() ?? "";
        var name = dto.Name?.Trim() ?? "";
        if (code.Length == 0 || name.Length == 0)
            return BadRequest(AppResponse<object>.Fail("Mã và tên bắt buộc"));

        var dup = await db.PosServiceResources.AnyAsync(r =>
            r.StoreId == storeId && r.Code == code && r.Deleted == null);
        if (dup) return BadRequest(AppResponse<object>.Fail("Mã bàn/phòng đã tồn tại"));

        var kind = ParseResourceKind(dto.ResourceKind);
        Guid? defaultServiceProductId = dto.DefaultServiceProductId is null
            || dto.DefaultServiceProductId == Guid.Empty
            ? null
            : dto.DefaultServiceProductId;
        if (defaultServiceProductId.HasValue)
        {
            var productOk = await db.PosProducts.AnyAsync(p =>
                p.Id == defaultServiceProductId && p.StoreId == storeId && p.Deleted == null
                && p.ProductType == PosProductType.Service
                && timedModes.Contains(p.ServiceBillingMode));
            if (!productOk)
                return BadRequest(AppResponse<object>.Fail(
                    "SP tính giờ của bàn không hợp lệ (cần dịch vụ theo giờ/phút/block/ngày)"));
        }

        var entity = new PosServiceResource
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            BranchId = NewResourceBranchId(
                ZKTecoADMS.Api.Controllers.Base.BranchScopeExtensions.BranchContext(HttpContext)),
            AreaId = dto.AreaId,
            Code = code,
            Name = name,
            ResourceKind = kind,
            Capacity = Math.Max(1, dto.Capacity),
            SortOrder = dto.SortOrder,
            DefaultHourlyRate = dto.DefaultHourlyRate,
            DefaultServiceProductId = defaultServiceProductId,
            IsActive = dto.IsActive,
            LayoutX = dto.LayoutX,
            LayoutY = dto.LayoutY,
            LayoutW = dto.LayoutW ?? 120,
            LayoutH = dto.LayoutH ?? 100,
            QrOrderToken = Guid.NewGuid().ToString("N")[..12],
            CreatedBy = CurrentUserEmail,
        };
        db.PosServiceResources.Add(entity);
        try
        {
            await db.SaveChangesAsync();
        }
        catch (DbUpdateException ex) when (IsResourceCodeConflict(ex))
        {
            // Hai máy tạo cùng mã cùng lúc, hoặc máy chủ chưa chạy scripts/fix_pos_service_resource_code_index.sql
            // (chỉ mục cũ tính cả bàn đã xóa mềm) → báo trùng mã thay vì lỗi 500; «Tạo nhanh» tự thử số kế tiếp.
            return BadRequest(AppResponse<object>.Fail("Mã bàn/phòng đã tồn tại"));
        }
        return Ok(AppResponse<object>.Success(new { id = entity.Id, name = entity.Name, code = entity.Code }));
    }

    /// <summary>Lỗi trùng chỉ mục duy nhất (cửa hàng, mã bàn).</summary>
    private static bool IsResourceCodeConflict(Exception ex)
    {
        for (var e = ex; e != null; e = e.InnerException)
            if (e is Npgsql.PostgresException { SqlState: "23505" } pg
                && (pg.ConstraintName ?? pg.MessageText).Contains("PosServiceResources_StoreId_Code"))
                return true;
        return false;
    }

    [HttpPut("service-resources/{id:guid}")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("layoutChanged", "resource")]
    [RequireModulePermission(FloorSetupModule, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> UpdateResource(Guid id, [FromBody] ResourceSaveDto? dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (dto == null)
            return BadRequest(AppResponse<object>.Fail("Thiếu dữ liệu"));

        var areaOk = await db.PosServiceAreas.AnyAsync(a =>
            a.Id == dto.AreaId && a.StoreId == storeId && a.Deleted == null);
        if (!areaOk) return BadRequest(AppResponse<object>.Fail("Khu vực không hợp lệ"));

        var code = dto.Code?.Trim() ?? "";
        var name = dto.Name?.Trim() ?? "";
        if (code.Length == 0 || name.Length == 0)
            return BadRequest(AppResponse<object>.Fail("Mã và tên bắt buộc"));

        var stored = await db.PosServiceResources.AsNoTracking()
            .Where(r => r.Id == id && r.StoreId == storeId && r.Deleted == null)
            .Select(r => new { r.DefaultServiceProductId })
            .FirstOrDefaultAsync();
        if (stored == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy"));

        var dup = await db.PosServiceResources.AnyAsync(r =>
            r.StoreId == storeId && r.Code == code && r.Id != id && r.Deleted == null);
        if (dup) return BadRequest(AppResponse<object>.Fail("Mã bàn/phòng đã tồn tại"));

        var kind = ParseResourceKind(dto.ResourceKind);
        var capacity = Math.Max(1, dto.Capacity);
        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;
        var layoutW = dto.LayoutW ?? 120;
        var layoutH = dto.LayoutH ?? 100;
        Guid? defaultServiceProductId = !dto.DefaultServiceProductIdSent
            ? stored.DefaultServiceProductId
            : dto.DefaultServiceProductId is null || dto.DefaultServiceProductId == Guid.Empty
                ? null
                : dto.DefaultServiceProductId;
        // Không gửi / gửi lại đúng SP đang lưu → không kiểm lại (SP đã xóa không chặn sửa tên bàn).
        if (defaultServiceProductId.HasValue && defaultServiceProductId != stored.DefaultServiceProductId)
        {
            var productOk = await db.PosProducts.AnyAsync(p =>
                p.Id == defaultServiceProductId && p.StoreId == storeId && p.Deleted == null
                && p.ProductType == PosProductType.Service
                && timedModes.Contains(p.ServiceBillingMode));
            if (!productOk)
                return BadRequest(AppResponse<object>.Fail(
                    "SP tính giờ của bàn không hợp lệ (cần dịch vụ theo giờ/phút/block/ngày)"));
        }

        // ExecuteUpdate — ghi thẳng DB (cùng cách đã sửa layoutX/Y).
        int n;
        try
        {
        n = await db.PosServiceResources
            .Where(r => r.Id == id && r.StoreId == storeId && r.Deleted == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(r => r.AreaId, dto.AreaId)
                .SetProperty(r => r.Code, code)
                .SetProperty(r => r.Name, name)
                .SetProperty(r => r.ResourceKind, kind)
                .SetProperty(r => r.Capacity, capacity)
                .SetProperty(r => r.SortOrder, dto.SortOrder)
                .SetProperty(r => r.DefaultHourlyRate, dto.DefaultHourlyRate)
                .SetProperty(r => r.DefaultServiceProductId, defaultServiceProductId)
                .SetProperty(r => r.IsActive, dto.IsActive)
                .SetProperty(r => r.LayoutW, layoutW)
                .SetProperty(r => r.LayoutH, layoutH)
                .SetProperty(r => r.UpdatedAt, now)
                .SetProperty(r => r.UpdatedBy, by));
        }
        catch (Exception ex) when (IsResourceCodeConflict(ex))
        {
            return BadRequest(AppResponse<object>.Fail("Mã bàn/phòng đã tồn tại"));
        }

        if (n == 0)
            return NotFound(AppResponse<object>.Fail("Không cập nhật được"));
        ZKTecoADMS.Api.Controllers.Filters.ActivityTrail.Updated(HttpContext, "PosServiceResource", id, name, ("Name", null, name), ("IsActive", null, dto.IsActive ? "Có" : "Không"));

        if (dto.LayoutX.HasValue)
        {
            var lx = dto.LayoutX;
            await db.PosServiceResources
                .Where(r => r.Id == id && r.StoreId == storeId && r.Deleted == null)
                .ExecuteUpdateAsync(s => s.SetProperty(r => r.LayoutX, lx));
        }
        if (dto.LayoutY.HasValue)
        {
            var ly = dto.LayoutY;
            await db.PosServiceResources
                .Where(r => r.Id == id && r.StoreId == storeId && r.Deleted == null)
                .ExecuteUpdateAsync(s => s.SetProperty(r => r.LayoutY, ly));
        }

        return Ok(AppResponse<object>.Success(new { id, name, code, updated = n }));
    }

    [HttpDelete("service-resources/{id:guid}")]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("layoutChanged", "resource")]
    [RequireModulePermission(FloorSetupModule, ModulePermissionAction.Edit)]
    [RequireAnyModulePermission(ModulePermissionAction.Delete, "PosSell", FloorSetupModule)]
    public async Task<ActionResult<AppResponse<object>>> DeleteResource(Guid id)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        return await RunFloorOpAsync(storeId, () => DeleteResourceCore(id, storeId));
    }

    async Task<ActionResult<AppResponse<object>>> DeleteResourceCore(Guid id, Guid storeId)
    {
        if (await ResourcesBusyReasonAsync(db, storeId, [id], many: false) is { } busy)
            return BadRequest(AppResponse<object>.Fail(busy));

        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;
        var n = await db.PosServiceResources
            .Where(r => r.Id == id && r.StoreId == storeId && r.Deleted == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(r => r.Deleted, now)
                .SetProperty(r => r.DeletedBy, by)
                .SetProperty(r => r.UpdatedAt, now)
                .SetProperty(r => r.UpdatedBy, by));
        if (n == 0)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy"));
        var resourceName = await db.PosServiceResources.IgnoreQueryFilters().AsNoTracking()
            .Where(r => r.Id == id).Select(r => r.Name).FirstOrDefaultAsync();
        ZKTecoADMS.Api.Controllers.Filters.ActivityTrail.Deleted(HttpContext, "PosServiceResource", id, resourceName);

        return Ok(AppResponse<object>.Success(new { deleted = true, id }));
    }

    // ── Sessions ─────────────────────────────────────────────────────────────

    public record OpenSessionDto(
        Guid ResourceId,
        Guid? CustomerId = null,
        string? Note = null,
        string? DeviceId = null,
        string? DeviceName = null,
        int? GuestCount = null,
        // Bàn mở lúc mất mạng đẩy lên: chỉ nhận bàn còn trống — bàn đã có món ở máy khác thì báo trùng, không gộp.
        bool RequireFree = false);
    public record SessionDto(
        Guid Id, Guid ResourceId, string ResourceCode, string ResourceName,
        Guid? SaleOrderId, string? OrderNo, Guid? CustomerId, string? CustomerName,
        DateTime StartedAt, DateTime? EndedAt, string Status, int ElapsedMinutes, string? Note);

    /// <summary>Đã chạy lại OpenSession một lần vì máy khác vừa mở cùng bàn (chống lặp vô hạn).</summary>
    bool _openSessionRaceRetried;

    [HttpPost("resource-sessions/open")]
    [RequireAnyModulePermission(ModulePermissionAction.Create, "PosSell", "PosProducts")]
    public async Task<ActionResult<AppResponse<object>>> OpenSession([FromBody] OpenSessionDto dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (await RequireResourcesEnabledAsync(storeId) is { } denied)
            return denied;
        var resource = await db.PosServiceResources
            .AsTracking()
            .FirstOrDefaultAsync(r => r.Id == dto.ResourceId && r.StoreId == storeId
                && r.Deleted == null && r.IsActive);
        if (resource == null)
            return BadRequest(AppResponse<object>.Fail("Bàn/phòng không hợp lệ"));
        if (!await CanOperateAreaAsync(storeId, resource.AreaId))
            return BadRequest(AppResponse<object>.Fail("Bạn không được phép mở bàn ở khu vực này"));

        // Classic / timed đang diễn ra → Seated. Giữ nguyên lịch timed tương lai trên ghế.
        await ClearBookedReservationsOnResourceAsync(storeId, resource.Id, asSeated: true);

        var existing = await db.PosResourceSessions
            .AsTracking()
            .FirstOrDefaultAsync(s =>
                s.ResourceId == dto.ResourceId
                && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused)
                && s.Deleted == null);
        if (existing != null)
        {
            PosSaleOrder? existingOrder = null;
            if (existing.SaleOrderId.HasValue)
            {
                existingOrder = await db.PosSaleOrders
                    .AsTracking()
                    .FirstOrDefaultAsync(o => o.Id == existing.SaleOrderId && o.StoreId == storeId);
            }

            // Đơn đã thanh toán/hủy → đóng phiên orphan rồi mở mới bên dưới.
            if (existingOrder == null
                || existingOrder.Deleted != null
                || existingOrder.Status != PosSaleOrderStatus.Draft)
            {
                existing.Status = PosResourceSessionStatus.Closed;
                existing.EndedAt = DateTime.UtcNow;
                existing.UpdatedAt = DateTime.UtcNow;
                existing.UpdatedBy = CurrentUserEmail;
                resource.NeedsCleaning = false;
                resource.UpdatedAt = DateTime.UtcNow;
                await db.SaveChangesAsync();
            }
            else
            {
                var lineCount = await db.PosSaleOrderLines.CountAsync(l =>
                    l.SaleOrderId == existing.SaleOrderId && l.StoreId == storeId && l.Deleted == null);

                // Phiên trống (Holding) — nếu còn draft mồ côi có món trên bàn → gắn lại đơn đó.
                if (lineCount <= 0)
                {
                    var orphanBusy = await db.PosSaleOrders
                        .AsTracking()
                        .Where(o => o.StoreId == storeId && o.Deleted == null
                            && o.Status == PosSaleOrderStatus.Draft
                            && o.ServiceResourceId == resource.Id
                            && o.Id != existingOrder!.Id
                            && o.Lines.Any(l => l.Deleted == null))
                        .OrderByDescending(o => o.UpdatedAt ?? o.CreatedAt)
                        .FirstOrDefaultAsync();
                    if (orphanBusy != null && dto.RequireFree)
                        return Conflict(AppResponse<object>.Fail("Bàn đã có khách ở máy khác"));
                    if (orphanBusy != null)
                    {
                        var orphanActor = new PosDraftLockHelper.LockActor(
                            CurrentUserId, EmployeeId,
                            LockDisplayName,
                            dto.DeviceId, dto.DeviceName);
                        if (PosDraftLockHelper.IsLockActive(orphanBusy)
                            && !PosDraftLockHelper.IsHeldBy(orphanBusy, orphanActor))
                        {
                            var who = PosDraftLockHelper.HolderLabel(orphanBusy);
                            return BadRequest(AppResponse<object>.Fail(
                                $"Bàn đang được mở bởi {who} — bấm «Thoát bàn» trên máy đó rồi thử lại"));
                        }

                        // Soft-delete draft Holding trống, gắn phiên vào đơn còn món.
                        var nowHeal = DateTime.UtcNow;
                        existingOrder.Deleted = nowHeal;
                        existingOrder.DeletedBy = CurrentUserEmail;
                        existingOrder.UpdatedAt = nowHeal;
                        existingOrder.ServiceResourceId = null;
                        existingOrder.ResourceSessionId = null;

                        // Cọc đặt chỗ đã trừ vào đơn trống → chuyển sang đơn còn món của bàn (như gộp bàn), không treo
                        // trên đơn đã xóa.
                        await db.PosResourceReservations
                            .Where(r => r.StoreId == storeId && r.DepositAppliedOrderId == existingOrder.Id
                                && r.DepositStatus == PosReservationDepositStatus.Applied)
                            .ExecuteUpdateAsync(s => s
                                .SetProperty(r => r.DepositAppliedOrderId, orphanBusy.Id)
                                .SetProperty(r => r.UpdatedAt, nowHeal));
                        existing.SaleOrderId = orphanBusy.Id;
                        existing.UpdatedAt = nowHeal;
                        orphanBusy.ResourceSessionId = existing.Id;
                        orphanBusy.ServiceResourceId = resource.Id;
                        orphanBusy.UpdatedAt = nowHeal;
                        var orphanLines = await db.PosSaleOrderLines.CountAsync(l =>
                            l.SaleOrderId == orphanBusy.Id && l.StoreId == storeId && l.Deleted == null);
                        PosDraftLockHelper.TryAcquire(
                            orphanBusy, orphanActor, force: false, bumpVersion: false,
                            lineCount: orphanLines);
                        await db.SaveChangesAsync();
                        NotifyFloorChanged(storeId, "openSession",
                            orderId: orphanBusy.Id, resourceId: resource.Id, sessionId: existing.Id);
                        return Ok(AppResponse<object>.Success(new
                        {
                            sessionId = existing.Id,
                            saleOrderId = orphanBusy.Id,
                            orderNo = orphanBusy.OrderNo,
                            resourceId = resource.Id,
                            resourceCode = resource.Code,
                            resourceName = resource.Name,
                            startedAt = existing.StartedAt,
                            guestCount = existing.GuestCount,
                            resumedOrphan = true,
                        }));
                    }

                    var resumeActor = new PosDraftLockHelper.LockActor(
                        CurrentUserId, EmployeeId,
                        LockDisplayName,
                        dto.DeviceId, dto.DeviceName);
                    if (existingOrder != null
                        && PosDraftLockHelper.IsLockActive(existingOrder)
                        && !PosDraftLockHelper.IsHeldBy(existingOrder, resumeActor))
                    {
                        var who = PosDraftLockHelper.HolderLabel(existingOrder);
                        return BadRequest(AppResponse<object>.Fail(
                            $"Bàn đang được mở bởi {who} — bấm «Thoát bàn» trên máy đó rồi thử lại"));
                    }

                    var nowResume = DateTime.UtcNow;
                    if ((nowResume - existing.StartedAt).TotalMinutes > 5)
                    {
                        existing.StartedAt = nowResume;
                        existing.AccumulatedPauseMinutes = 0;
                        existing.PauseLogJson = null;
                        existing.UpdatedAt = nowResume;
                        if (existingOrder != null)
                        {
                            existingOrder.ServiceStartedAt = nowResume;
                            existingOrder.UpdatedAt = nowResume;
                        }
                    }
                    if (existingOrder != null)
                    {
                        PosDraftLockHelper.TryAcquire(
                            existingOrder, resumeActor, force: false, bumpVersion: false, lineCount: 0);
                        await TryAutoAddHourlyLineAsync(storeId, resource, existingOrder, existing.StartedAt);
                    }
                    await db.SaveChangesAsync();
                    NotifyFloorChanged(storeId, "openSession",
                        orderId: existing.SaleOrderId, resourceId: resource.Id, sessionId: existing.Id);
                    return Ok(AppResponse<object>.Success(new
                    {
                        sessionId = existing.Id,
                        saleOrderId = existing.SaleOrderId,
                        orderNo = existingOrder?.OrderNo,
                        resourceId = resource.Id,
                        resourceCode = resource.Code,
                        resourceName = resource.Name,
                        startedAt = existing.StartedAt,
                        guestCount = existing.GuestCount,
                        resumedEmpty = true,
                    }));
                }

                return BadRequest(AppResponse<object>.Fail("Bàn/phòng đang được sử dụng"));
            }
        }

        try
        {
            await using var tx = await db.Database.BeginTransactionAsync();
            // Hai máy cùng bấm một bàn trống: cả hai qua bước kiểm «phiên đang mở» ở trên (ngoài transaction, không
            // khóa) → 2 phiên Open + 2 đơn nháp cho một bàn, sơ đồ chỉ hiện một, món gọi ở máy kia «biến mất».
            // Khóa thao tác bàn của cửa hàng rồi kiểm lại; máy thua chạy lại từ đầu để vào nhánh «bàn đã có phiên».
            await PosFloorOpGuard.LockStoreFloorAsync(db, storeId);
            if (!_openSessionRaceRetried
                && await db.PosResourceSessions.AsNoTracking().AnyAsync(s =>
                    s.ResourceId == resource.Id
                    && (s.Status == PosResourceSessionStatus.Open || s.Status == PosResourceSessionStatus.Paused)
                    && s.Deleted == null))
            {
                await tx.RollbackAsync();
                _openSessionRaceRetried = true;
                db.ChangeTracker.Clear();
                return await OpenSession(dto);
            }
            var now = DateTime.UtcNow;

            // Draft mồ côi còn món trên bàn (đóng phiên giữ đơn / race) → mở lại đơn đó, không tạo Holding trống.
            var orphanWithLines = await db.PosSaleOrders
                .AsTracking()
                .Where(o => o.StoreId == storeId && o.Deleted == null
                    && o.Status == PosSaleOrderStatus.Draft
                    && o.ServiceResourceId == resource.Id
                    && o.Lines.Any(l => l.Deleted == null))
                .OrderByDescending(o => o.UpdatedAt ?? o.CreatedAt)
                .FirstOrDefaultAsync();
            if (orphanWithLines != null && dto.RequireFree)
                return Conflict(AppResponse<object>.Fail("Bàn đã có khách ở máy khác"));
            if (orphanWithLines != null)
            {
                var resumeActor = new PosDraftLockHelper.LockActor(
                    CurrentUserId, EmployeeId,
                    LockDisplayName,
                    dto.DeviceId, dto.DeviceName);
                if (PosDraftLockHelper.IsLockActive(orphanWithLines)
                    && !PosDraftLockHelper.IsHeldBy(orphanWithLines, resumeActor))
                {
                    var who = PosDraftLockHelper.HolderLabel(orphanWithLines);
                    return BadRequest(AppResponse<object>.Fail(
                        $"Bàn đang được mở bởi {who} — bấm «Thoát bàn» trên máy đó rồi thử lại"));
                }

                var orphanLineCount = await db.PosSaleOrderLines.CountAsync(l =>
                    l.SaleOrderId == orphanWithLines.Id && l.StoreId == storeId && l.Deleted == null);
                PosDraftLockHelper.TryAcquire(
                    orphanWithLines, resumeActor, force: false, bumpVersion: false,
                    lineCount: orphanLineCount);

                var orphanSession = new PosResourceSession
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ResourceId = resource.Id,
                    SaleOrderId = orphanWithLines.Id,
                    CustomerId = orphanWithLines.CustomerId ?? dto.CustomerId,
                    StartedAt = orphanWithLines.ServiceStartedAt ?? now,
                    Status = PosResourceSessionStatus.Open,
                    GuestCount = ResolveOpenGuestCount(dto.GuestCount),
                    Note = dto.Note?.Trim(),
                    IsActive = true,
                    CreatedBy = CurrentUserEmail,
                    CreatedAt = now,
                };
                db.PosResourceSessions.Add(orphanSession);
                await db.SaveChangesAsync();

                orphanWithLines.ResourceSessionId = orphanSession.Id;
                orphanWithLines.ServiceResourceId = resource.Id;
                orphanWithLines.UpdatedAt = now;
                await db.SaveChangesAsync();
                await tx.CommitAsync();

                NotifyFloorChanged(storeId, "openSession",
                    orderId: orphanWithLines.Id, resourceId: resource.Id, sessionId: orphanSession.Id);
                return Ok(AppResponse<object>.Success(new
                {
                    sessionId = orphanSession.Id,
                    saleOrderId = orphanWithLines.Id,
                    orderNo = orphanWithLines.OrderNo,
                    resourceId = resource.Id,
                    resourceCode = resource.Code,
                    resourceName = resource.Name,
                    startedAt = orphanSession.StartedAt,
                    guestCount = orphanSession.GuestCount,
                    resumedOrphan = true,
                }));
            }

            var (orderNo, invoiceSlot) = await AllocateTableDraftNoAsync(storeId);

            // Bước 1: tạo Draft trước — không gắn ResourceSessionId (tránh vòng FK).
            var order = new PosSaleOrder
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                OrderNo = orderNo,
                InvoiceSlot = invoiceSlot,
                Status = PosSaleOrderStatus.Draft,
                PaymentMethod = "Tiền mặt",
                CustomerId = dto.CustomerId,
                CustomerName = "Bán cho người tiêu dùng",
                ServiceResourceId = resource.Id,
                // Bàn gắn chi nhánh → đơn ghi về chi nhánh đó (null → chi nhánh đang thao tác, interceptor gán).
                BranchId = resource.BranchId,
                ServiceStartedAt = now,
                SaleDate = now,
                SalesChannel = "Tại chỗ",
                IsActive = true,
                CreatedBy = CurrentUserEmail,
                CreatedAt = now,
            };
            var lockDisplay = LockDisplayName;
            PosDraftLockHelper.AssignOnCreate(
                order,
                new PosDraftLockHelper.LockActor(
                    CurrentUserId, EmployeeId, lockDisplay!, dto.DeviceId, dto.DeviceName));
            if (dto.CustomerId.HasValue)
            {
                var cust = await db.PosCustomers.AsNoTracking()
                    .FirstOrDefaultAsync(c => c.Id == dto.CustomerId && c.StoreId == storeId && c.Deleted == null);
                if (cust != null) order.CustomerName = cust.Name;
            }

            db.PosSaleOrders.Add(order);
            await db.SaveChangesAsync();

            // Bước 2: tạo phiên gắn đơn đã lưu.
            var session = new PosResourceSession
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ResourceId = resource.Id,
                SaleOrderId = order.Id,
                CustomerId = dto.CustomerId,
                StartedAt = now,
                Status = PosResourceSessionStatus.Open,
                GuestCount = ResolveOpenGuestCount(dto.GuestCount),
                Note = dto.Note?.Trim(),
                IsActive = true,
                CreatedBy = CurrentUserEmail,
                CreatedAt = now,
            };
            db.PosResourceSessions.Add(session);
            await db.SaveChangesAsync();

            // Bước 3: cập nhật ngược ResourceSessionId trên đơn.
            order.ResourceSessionId = session.Id;
            order.UpdatedAt = now;
            await TryAutoAddHourlyLineAsync(storeId, resource, order, now);
            PosOrderSurchargeHelper.Seed(order, (await LoadSellSettingsAsync(storeId))?.ExtraJson);
            await db.SaveChangesAsync();
            await tx.CommitAsync();

            NotifyFloorChanged(storeId, "openSession",
                orderId: order.Id, resourceId: resource.Id, sessionId: session.Id);

            return Ok(AppResponse<object>.Success(new
            {
                sessionId = session.Id,
                saleOrderId = order.Id,
                orderNo = order.OrderNo,
                resourceId = resource.Id,
                resourceCode = resource.Code,
                resourceName = resource.Name,
                startedAt = session.StartedAt,
                guestCount = session.GuestCount,
            }));
        }
        catch (DbUpdateException ex)
        {
            var detail = ex.InnerException?.Message ?? ex.Message;
            // 23505 = unique_violation Postgres
            var msg = detail.Contains("23505", StringComparison.Ordinal)
                ? "Mã đơn tạm bị trùng — thử lại lần nữa"
                : "Không mở được bàn. Thử lại hoặc tải lại sơ đồ.";
            return BadRequest(AppResponse<object>.Fail(msg));
        }
    }

    /// <summary>
    /// Tự thêm SP tính giờ khi mở bàn trống (resource override → settings cửa hàng).
    /// Bỏ qua nếu đã có dòng timed hoặc chưa cấu hình / tắt hourly.
    /// </summary>
    async Task TryAutoAddHourlyLineAsync(
        Guid storeId, PosServiceResource resource, PosSaleOrder order, DateTime startedAt)
    {
        var settings = await db.PosStoreSellSettings.AsNoTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null);
        if (settings?.EnableHourlyBilling != true) return;

        var lineProductIds = await db.PosSaleOrderLines.AsNoTracking()
            .Where(l => l.SaleOrderId == order.Id && l.Deleted == null)
            .Select(l => l.ProductId)
            .ToListAsync();
        if (lineProductIds.Count > 0)
        {
            var hasTimed = await db.PosProducts.AsNoTracking().AnyAsync(p =>
                lineProductIds.Contains(p.Id)
                && p.ProductType == PosProductType.Service
                && timedModes.Contains(p.ServiceBillingMode));
            if (hasTimed) return;
        }

        async Task<PosProduct?> TimedProductAsync(Guid? id) =>
            id is not { } pid || pid == Guid.Empty
                ? null
                : await db.PosProducts.AsNoTracking().FirstOrDefaultAsync(p =>
                    p.Id == pid && p.StoreId == storeId && p.Deleted == null && p.IsActive
                    && p.ProductType == PosProductType.Service
                    && timedModes.Contains(p.ServiceBillingMode));

        // SP của bàn → SP mặc định cửa hàng. SP đã xóa / đổi sang không tính giờ thì bỏ qua (trước đây dừng luôn,
        // không thử nhánh 1 dịch vụ tính giờ bên dưới → mở phòng không tự tính giờ).
        var product = await TimedProductAsync(resource.DefaultServiceProductId)
                      ?? await TimedProductAsync(settings.DefaultHourlyProductId);
        if (product == null)
        {
            // Chưa chọn SP tính giờ mặc định nhưng cửa hàng chỉ có đúng 1 dịch vụ tính giờ (karaoke / bi-a mới
            // tạo) → dùng luôn. Trước đây mở phòng không tự tính giờ — thu ngân quên bấm «Tiền giờ» là mất tiền giờ.
            var timed = await db.PosProducts.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive
                    && p.ProductType == PosProductType.Service && timedModes.Contains(p.ServiceBillingMode))
                .Select(p => p.Id)
                .Take(2)
                .ToListAsync();
            if (timed.Count != 1) return;
            product = await TimedProductAsync(timed[0]);
            if (product == null) return;
        }

        var unitPrice = product.BasePrice;
        if (unitPrice <= 0 && resource.DefaultHourlyRate is > 0)
            unitPrice = resource.DefaultHourlyRate.Value;

        var billable = PosServiceBillingHelper.CalcBillableMinutes(
            0,
            product.ServiceBillingMode,
            product.MinBillMinutes,
            product.BillRoundMinutes,
            product.GraceMinutes,
            product.RoundAfterMinutes);
        var included = product.OpeningMinutes is > 0 ? product.OpeningMinutes.Value : 0;
        var extra = Math.Max(0, billable - included);
        var qty = extra <= 0
            ? 0m
            : PosServiceBillingHelper.CalcBillableQty(
                product.ServiceBillingMode, extra, extra, product.BillRoundMinutes);
        var lineTotal = product.OpeningFee + qty * unitPrice;

        db.PosSaleOrderLines.Add(new PosSaleOrderLine
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            SaleOrderId = order.Id,
            ProductId = product.Id,
            ProductName = product.Name,
            UnitName = PosServiceBillingMath.TimedUnitName(product.ServiceBillingMode, product.BaseUnitName),
            Qty = qty,
            UnitPrice = unitPrice,
            DiscountAmount = 0,
            LineTotal = lineTotal,
            DurationMinutes = billable,
            BillableMinutes = billable,
            ServiceStartedAt = startedAt,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
            CreatedAt = DateTime.UtcNow,
        });
        order.SubTotal += lineTotal;
        order.UpdatedAt = DateTime.UtcNow;
    }

    [HttpPost("resource-sessions/{id:guid}/close")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> CloseSession(Guid id)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        var session = await db.PosResourceSessions
            .AsTracking()
            .FirstOrDefaultAsync(s => s.Id == id && s.StoreId == storeId && s.Deleted == null);
        if (session == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy phiên"));
        if (session.Status == PosResourceSessionStatus.Closed)
            return Ok(AppResponse<object>.Success(new { alreadyClosed = true, saleOrderId = session.SaleOrderId }));

        session.Status = PosResourceSessionStatus.Closed;
        session.EndedAt = DateTime.UtcNow;
        session.UpdatedAt = DateTime.UtcNow;
        session.UpdatedBy = CurrentUserEmail;

        if (session.SaleOrderId.HasValue)
        {
            var order = await db.PosSaleOrders
                .AsTracking()
                .FirstOrDefaultAsync(o => o.Id == session.SaleOrderId && o.StoreId == storeId);
            if (order != null)
            {
                order.ServiceEndedAt = session.EndedAt;
                order.UpdatedAt = DateTime.UtcNow;
                order.UpdatedBy = CurrentUserEmail;
            }
        }

        var hadLines = session.SaleOrderId.HasValue && await db.PosSaleOrderLines.AnyAsync(l =>
            l.SaleOrderId == session.SaleOrderId && l.StoreId == storeId && l.Deleted == null);

        var res = await db.PosServiceResources
            .AsTracking()
            .FirstOrDefaultAsync(r => r.Id == session.ResourceId && r.StoreId == storeId);
        if (res != null)
        {
            // Thanh toán xong → bàn trống dùng ngay (không «cần dọn»).
            res.NeedsCleaning = false;
            res.UpdatedAt = DateTime.UtcNow;
        }

        // Đóng bàn trống: soft-delete draft BAN* để không để đơn mồ côi.
        if (!hadLines && session.SaleOrderId.HasValue)
        {
            var orphanDraft = await db.PosSaleOrders
                .AsTracking()
                .FirstOrDefaultAsync(o => o.Id == session.SaleOrderId && o.StoreId == storeId
                    && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft);
            if (orphanDraft != null)
            {
                orphanDraft.Deleted = DateTime.UtcNow;
                orphanDraft.DeletedBy = CurrentUserEmail;
                orphanDraft.UpdatedAt = DateTime.UtcNow;
                orphanDraft.UpdatedBy = CurrentUserEmail;
                PosDraftLockHelper.Release(orphanDraft);
                await ReleaseAppliedDepositsAsync(db, storeId, orphanDraft.Id, CurrentUserEmail);
            }
        }

        await db.SaveChangesAsync();
        var elapsed = PosServiceBillingHelper.CalcElapsedMinutes(session.StartedAt, session.EndedAt);
        NotifyFloorChanged(storeId, "closeSession",
            orderId: session.SaleOrderId, resourceId: session.ResourceId, sessionId: session.Id);
        return Ok(AppResponse<object>.Success(new
        {
            sessionId = session.Id,
            saleOrderId = session.SaleOrderId,
            endedAt = session.EndedAt,
            elapsedMinutes = elapsed,
            needsCleaning = hadLines,
        }));
    }

    /// <summary>
    /// Trả bàn về trống: đóng mọi phiên Open/Paused + soft-delete mọi draft trống gắn bàn.
    /// Dùng ExecuteUpdate để chắc chắn ghi DB (tránh tracker stale).
    /// </summary>
    [HttpPost("service-resources/{id:guid}/free")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> FreeResource(
        Guid id, [FromQuery] string? deviceId = null, [FromQuery] string? deviceName = null)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        return await RunFloorOpAsync(storeId, () => FreeResourceCore(id, storeId, deviceId, deviceName));
    }

    async Task<ActionResult<AppResponse<object>>> FreeResourceCore(
        Guid id, Guid storeId, string? deviceId, string? deviceName)
    {

        var resource = await db.PosServiceResources.AsNoTracking()
            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);
        if (resource == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy bàn/phòng"));

        // Chặn trả trống khi còn draft có món — tránh mất bàn trên sơ đồ trong khi đơn vẫn còn dòng.
        var busyDrafts = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null
                && o.Status == PosSaleOrderStatus.Draft
                && o.ServiceResourceId == id
                && o.Lines.Any(l => l.Deleted == null))
            .Select(o => new { o.OrderNo, LineCount = o.Lines.Count(l => l.Deleted == null) })
            .Take(5)
            .ToListAsync();
        if (busyDrafts.Count > 0)
        {
            var detail = string.Join(", ",
                busyDrafts.Select(d =>
                    $"{(string.IsNullOrWhiteSpace(d.OrderNo) ? "Đơn tạm" : d.OrderNo)} ({d.LineCount} món)"));
            return BadRequest(AppResponse<object>.Fail(
                $"Bàn còn món — không trả trống được. Còn: {detail}. Mở bàn → thanh toán hoặc xóa món trước."));
        }

        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;

        // Đơn tạm (kể cả trống) máy khác vừa mở để gọi món → không trả bàn sau lưng máy đó.
        var liveDraftIds = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null
                && o.Status == PosSaleOrderStatus.Draft && o.ServiceResourceId == id)
            .Select(o => (Guid?)o.Id)
            .ToListAsync();
        await PosFloorOpGuard.LockOrderRowsAsync(db, liveDraftIds);
        var freeActor = FloorActor(deviceId, deviceName);
        foreach (var held in await db.PosSaleOrders.AsNoTracking()
                     .Where(o => liveDraftIds.Contains(o.Id) && o.Deleted == null)
                     .ToListAsync())
        {
            if (PosFloorOpGuard.Check(held, freeActor, null) is { } lockErr
                && held.Status == PosSaleOrderStatus.Draft)
                return Conflict(AppResponse<object>.Fail(lockErr));
        }

        // 1) Đóng mọi phiên đang mở trên bàn (không phụ thuộc StoreId lệch).
        var closed = await db.PosResourceSessions
            .Where(s => s.ResourceId == id && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open
                    || s.Status == PosResourceSessionStatus.Paused))
            .ExecuteUpdateAsync(s => s
                .SetProperty(x => x.Status, PosResourceSessionStatus.Closed)
                .SetProperty(x => x.EndedAt, now)
                .SetProperty(x => x.UpdatedAt, now)
                .SetProperty(x => x.UpdatedBy, by));

        // 2) Soft-delete draft trống gắn bàn (kể cả đơn mồ côi không còn phiên).
        var emptyDraftIds = await db.PosSaleOrders
            .Where(o => o.StoreId == storeId && o.Deleted == null
                && o.Status == PosSaleOrderStatus.Draft
                && o.ServiceResourceId == id
                && !o.Lines.Any(l => l.Deleted == null))
            .Select(o => o.Id)
            .ToListAsync();

        var draftsRemoved = 0;
        if (emptyDraftIds.Count > 0)
        {
            // Xét lại lúc ghi: chỉ xóa đơn còn là đơn tạm và vẫn trống (máy khác vừa thêm món thì giữ).
            draftsRemoved = await db.PosSaleOrders
                .Where(o => emptyDraftIds.Contains(o.Id) && o.StoreId == storeId
                    && o.Status == PosSaleOrderStatus.Draft && o.Deleted == null
                    && !o.Lines.Any(l => l.Deleted == null))
                .ExecuteUpdateAsync(o => o
                    .SetProperty(x => x.Deleted, now)
                    .SetProperty(x => x.DeletedBy, by)
                    .SetProperty(x => x.UpdatedAt, now)
                    .SetProperty(x => x.UpdatedBy, by)
                    .SetProperty(x => x.ServiceEndedAt, now)
                    .SetProperty(x => x.LockedByUserId, (Guid?)null)
                    .SetProperty(x => x.LockedByEmployeeId, (Guid?)null)
                    .SetProperty(x => x.LockedByDeviceId, (string?)null)
                    .SetProperty(x => x.LockedByDeviceName, (string?)null)
                    .SetProperty(x => x.LockedByDisplayName, (string?)null)
                    .SetProperty(x => x.LockedAt, (DateTime?)null)
                    .SetProperty(x => x.LockExpiresAt, (DateTime?)null));
            if (draftsRemoved > 0)
            {
                // Bàn nhận từ lịch có cọc rồi trả trống: cọc về «Đang giữ» để hoàn / giữ ở lịch đặt.
                foreach (var did in emptyDraftIds)
                    await ReleaseAppliedDepositsAsync(db, storeId, did, by);
                await db.SaveChangesAsync();
            }
        }

        await db.PosServiceResources
            .Where(r => r.Id == id && r.StoreId == storeId && r.Deleted == null)
            .ExecuteUpdateAsync(r => r
                .SetProperty(x => x.NeedsCleaning, false)
                .SetProperty(x => x.UpdatedAt, now)
                .SetProperty(x => x.UpdatedBy, by));

        // 3) Xác nhận không còn phiên mở.
        var stillOpen = await db.PosResourceSessions.AsNoTracking()
            .AnyAsync(s => s.ResourceId == id && s.Deleted == null
                && (s.Status == PosResourceSessionStatus.Open
                    || s.Status == PosResourceSessionStatus.Paused));

        if (closed > 0 || draftsRemoved > 0)
        {
            var freedName = await db.PosServiceResources.AsNoTracking()
                .Where(r => r.Id == id).Select(r => r.Name).FirstOrDefaultAsync();
            ZKTecoADMS.Api.Controllers.Filters.ActivityTrail.Updated(HttpContext, "PosServiceResource", id, freedName,
                ("Status", "Đang dùng", "Trống (trả bàn)"));
        }
        NotifyFloorChanged(storeId, "freeResource", resourceId: id);
        return Ok(AppResponse<object>.Success(new
        {
            resourceId = id,
            closedSessions = closed,
            draftsRemoved,
            occupancyStatus = stillOpen ? "Holding" : "Free",
            freed = !stillOpen,
        }));
    }

    [HttpGet("resource-sessions/open")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<SessionDto>>>> ListOpenSessions()
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<SessionDto>>.Fail("Thiếu cửa hàng"));
        var list = await db.PosResourceSessions.AsNoTracking()
            .Include(s => s.Resource)
            .Include(s => s.SaleOrder)
            .Include(s => s.Customer)
            .Where(s => s.StoreId == storeId && s.Deleted == null
                && s.Status == PosResourceSessionStatus.Open)
            .OrderBy(s => s.StartedAt)
            .ToListAsync();

        var dtos = list.Select(s => new SessionDto(
            s.Id, s.ResourceId, s.Resource?.Code ?? "", s.Resource?.Name ?? "",
            s.SaleOrderId, s.SaleOrder?.OrderNo, s.CustomerId, s.Customer?.Name ?? s.SaleOrder?.CustomerName,
            s.StartedAt, s.EndedAt, s.Status.ToString(),
            PosServiceBillingHelper.CalcElapsedMinutes(
                s.StartedAt, null, s.AccumulatedPauseMinutes,
                s.Status == PosResourceSessionStatus.Paused ? s.PausedAt : null),
            s.Note)).ToList();
        return Ok(AppResponse<List<SessionDto>>.Success(dtos));
    }

    /// <summary>
    /// Mã đơn tạm cho bàn/phòng — không dùng TMP01..TMP24 (xung đột slot bán hàng
    /// và bản ghi soft-delete vẫn giữ OrderNo trên unique index).
    /// </summary>
    async Task<(string OrderNo, int? InvoiceSlot)> AllocateTableDraftNoAsync(Guid storeId)
    {
        // Cùng format HĐ ngắn: HD + ddMMyyyy + 0001…1111 (reset theo ngày VN).
        var orderNo = await PosSaleStockHelper.NextOrderNoAsync(db, storeId);
        return (orderNo, null);
    }

    async Task<string> NextDraftOrderNoAsync(Guid storeId)
    {
        var today = DateTime.UtcNow.ToString("yyMMdd");
        var prefix = $"TMP{today}";
        // Tính cả phiếu đã xóa — không cấp lại số của phiếu đã xóa (lịch sử đối soát có hai phiếu cùng số).
        var last = await db.PosSaleOrders.IgnoreQueryFilters().AsNoTracking()
            .Where(o => o.StoreId == storeId && o.OrderNo.StartsWith(prefix))
            .OrderByDescending(o => o.OrderNo)
            .Select(o => o.OrderNo)
            .FirstOrDefaultAsync();
        var seq = 1;
        if (last != null && last.Length > prefix.Length
            && int.TryParse(last[prefix.Length..], out var n))
            seq = n + 1;
        return $"{prefix}{seq:D4}";
    }

    // ── Gym session packs ────────────────────────────────────────────────────

    public record SessionBalanceDto(
        Guid Id, Guid CustomerId, string CustomerName, Guid? ProductId, string PackageName,
        int TotalSessions, int RemainingSessions, int UsedSessions, DateTime? ExpiresAt,
        DateTime CreatedAt);

    public record SessionTxnDto(
        Guid Id, Guid BalanceId, string PackageName, string TransactionType,
        int SessionDelta, int RemainingAfter, DateTime At, DateTime? UsedAt,
        Guid? EmployeeId, string? EmployeeName, string? Note, Guid? SaleOrderId, string? OrderNo);

    public record SessionOrderDto(
        Guid Id, string OrderNo, string Status, decimal Total, decimal PaidAmount,
        DateTime? SaleDate, IReadOnlyList<string> Items);

    public record RedeemSessionDto(
        Guid BalanceId,
        int Sessions = 1,
        string? Note = null,
        Guid? SaleOrderId = null,
        Guid? EmployeeId = null,
        DateTime? UsedAt = null,
        string? ClientRequestId = null);

    /// <summary>Lần trừ buổi đã ghi với cùng mã yêu cầu (gửi lại sau khi mất phản hồi) → trả lại kết quả cũ.</summary>
    async Task<ActionResult<AppResponse<object>>?> RedeemReplayAsync(Guid storeId, string? rid)
    {
        if (string.IsNullOrEmpty(rid)) return null;
        var prior = await db.PosCustomerSessionTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId && t.ClientRequestId == rid && t.Deleted == null)
            .Select(t => new { t.BalanceId, t.UsedAt, t.EmployeeName })
            .FirstOrDefaultAsync();
        if (prior == null) return null;
        var remaining = await db.PosCustomerSessionBalances.AsNoTracking()
            .Where(b => b.Id == prior.BalanceId && b.StoreId == storeId)
            .Select(b => b.RemainingSessions)
            .FirstOrDefaultAsync();
        return Ok(AppResponse<object>.Success(new
        {
            balanceId = prior.BalanceId,
            remaining,
            usedAt = prior.UsedAt,
            employeeName = prior.EmployeeName,
            commissionAmount = (decimal?)null,
            replayed = true,
        }));
    }

    [HttpGet("session-balances")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<SessionBalanceDto>>>> GetSessionBalances(
        [FromQuery] Guid? customerId = null,
        [FromQuery] bool activeOnly = true)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<SessionBalanceDto>>.Fail("Thiếu cửa hàng"));
        var q = db.PosCustomerSessionBalances.AsNoTracking()
            .Include(b => b.Customer)
            .Where(b => b.StoreId == storeId && b.Deleted == null);
        if (customerId.HasValue) q = q.Where(b => b.CustomerId == customerId);
        if (activeOnly) q = q.Where(b => b.RemainingSessions > 0);

        var list = await q.OrderByDescending(b => b.CreatedAt)
            .Select(b => new SessionBalanceDto(
                b.Id, b.CustomerId, b.Customer != null ? b.Customer.Name : "",
                b.ProductId, b.PackageName, b.TotalSessions, b.RemainingSessions,
                b.TotalSessions - b.RemainingSessions, b.ExpiresAt, b.CreatedAt))
            .ToListAsync();
        return Ok(AppResponse<List<SessionBalanceDto>>.Success(list));
    }

    /// <summary>Lịch sử mua + sổ buổi của khách — dùng lúc bán hàng.</summary>
    [HttpGet("session-balances/history")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetCustomerSessionHistory(
        [FromQuery] Guid customerId)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        if (customerId == Guid.Empty)
            return BadRequest(AppResponse<object>.Fail("Thiếu khách hàng"));

        var balances = await db.PosCustomerSessionBalances.AsNoTracking()
            .Where(b => b.StoreId == storeId && b.CustomerId == customerId && b.Deleted == null)
            .OrderByDescending(b => b.CreatedAt)
            .Select(b => new SessionBalanceDto(
                b.Id, b.CustomerId, "",
                b.ProductId, b.PackageName, b.TotalSessions, b.RemainingSessions,
                b.TotalSessions - b.RemainingSessions, b.ExpiresAt, b.CreatedAt))
            .ToListAsync();

        var txnRows = await (
            from t in db.PosCustomerSessionTransactions.AsNoTracking()
            join b in db.PosCustomerSessionBalances.AsNoTracking() on t.BalanceId equals b.Id
            join o in db.PosSaleOrders.AsNoTracking() on t.SaleOrderId equals o.Id into og
            from o in og.DefaultIfEmpty()
            where t.StoreId == storeId && t.CustomerId == customerId && t.Deleted == null
            orderby (t.UsedAt ?? t.CreatedAt) descending
            select new
            {
                t.Id, t.BalanceId, b.PackageName, t.TransactionType,
                t.SessionDelta, t.RemainingAfter, t.CreatedAt, t.UsedAt,
                t.EmployeeId, t.EmployeeName, t.Note, t.SaleOrderId,
                OrderNo = o != null ? o.OrderNo : null,
            }
        ).Take(80).ToListAsync();
        var txns = txnRows.Select(t => new SessionTxnDto(
            t.Id, t.BalanceId, t.PackageName, t.TransactionType.ToString(),
            t.SessionDelta, t.RemainingAfter, t.CreatedAt, t.UsedAt,
            t.EmployeeId, t.EmployeeName, t.Note, t.SaleOrderId, t.OrderNo)).ToList();

        var rawOrders = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.CustomerId == customerId && o.Deleted == null)
            .OrderByDescending(o => o.SaleDate ?? o.CreatedAt)
            .Take(20)
            .Select(o => new { o.Id, o.OrderNo, o.Status, o.Total, o.PaidAmount, o.SaleDate, o.CreatedAt })
            .ToListAsync();
        var orderIds = rawOrders.Select(o => o.Id).ToList();
        var lineMap = await db.PosSaleOrderLines.AsNoTracking()
            .Where(l => orderIds.Contains(l.SaleOrderId) && l.Deleted == null)
            .Select(l => new { l.SaleOrderId, l.ProductName, l.Qty })
            .ToListAsync();
        var orders = rawOrders.Select(o => new SessionOrderDto(
            o.Id, o.OrderNo, o.Status.ToString(), o.Total, o.PaidAmount,
            o.SaleDate ?? o.CreatedAt,
            lineMap.Where(l => l.SaleOrderId == o.Id)
                .Select(l => $"{l.ProductName} × {l.Qty:0.##}")
                .ToList())).ToList();

        return Ok(AppResponse<object>.Success(new
        {
            remainingSessions = balances
                .Where(b => !PosCustomerSessionBalance.IsUnlimitedCount(b.TotalSessions))
                .Sum(b => b.RemainingSessions),
            usedSessions = balances.Sum(b => b.UsedSessions),
            balances,
            transactions = txns,
            orders,
        }));
    }

    public record BillingPreviewDto(
        string Mode = "PerBlock",
        decimal UnitPrice = 0,
        int? MinBillMinutes = null,
        int? BillRoundMinutes = null,
        int? GraceMinutes = null,
        int? RoundAfterMinutes = null,
        decimal OpeningFee = 0,
        int? OpeningMinutes = null,
        int[]? ElapsedMinutes = null);

    /// <summary>Xem trước tiền giờ (karaoke/bi-a/KS) theo phút sử dụng.</summary>
    [HttpPost("service-billing/preview")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public ActionResult<AppResponse<object>> PreviewServiceBilling([FromBody] BillingPreviewDto dto)
    {
        if (!Enum.TryParse<PosServiceBillingMode>(dto.Mode, true, out var mode))
            mode = PosServiceBillingMode.PerBlock;
        var samples = dto.ElapsedMinutes is { Length: > 0 }
            ? dto.ElapsedMinutes
            : PosServiceBillingMath.DefaultPreviewSamples;
        var rows = PosServiceBillingHelper.Preview(
            mode, dto.UnitPrice, dto.MinBillMinutes, dto.BillRoundMinutes,
            dto.GraceMinutes, dto.RoundAfterMinutes, dto.OpeningFee, dto.OpeningMinutes, samples);
        return Ok(AppResponse<object>.Success(new
        {
            mode = mode.ToString(),
            unitPrice = dto.UnitPrice,
            openingFee = dto.OpeningFee,
            openingMinutes = dto.OpeningMinutes,
            billRoundMinutes = dto.BillRoundMinutes,
            rows,
        }));
    }

    [HttpPost("session-balances/redeem")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> RedeemSession([FromBody] RedeemSessionDto dto)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<object>.Fail("Thiếu cửa hàng"));
        // Trừ buổi theo thẻ khách đang có — không chặn theo cờ ngành: khách đã trả tiền trước, cửa hàng đổi ngành
        // vẫn phải trừ được buổi còn lại.
        // Bấm lại sau khi hết giờ chờ (lệnh đầu đã ghi): trước đây khách mất 2 buổi.
        var rid = dto.ClientRequestId?.Trim();
        if (rid is { Length: > 80 }) rid = null;
        if (await RedeemReplayAsync(storeId, rid) is { } replay) return replay;
        var sessions = Math.Max(1, dto.Sessions);
        // DbContext mặc định NoTracking — bắt buộc AsTracking để SaveChangesAsync thực sự trừ buổi.
        var balance = await db.PosCustomerSessionBalances.AsTracking()
            .FirstOrDefaultAsync(b => b.Id == dto.BalanceId && b.StoreId == storeId && b.Deleted == null);
        if (balance == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy gói buổi"));
        if (balance.ExpiresAt.HasValue && balance.ExpiresAt.Value < DateTime.UtcNow)
            return BadRequest(AppResponse<object>.Fail("Gói buổi đã hết hạn"));
        if (balance.RemainingSessions < sessions)
            return BadRequest(AppResponse<object>.Fail($"Chỉ còn {balance.RemainingSessions} buổi"));
        // Như check-in ở máy quét: thẻ đang bảo lưu không trừ buổi (hết bảo lưu vẫn được cộng đủ ngày vào hạn), thẻ
        // khung giờ (tập sáng) không trừ ngoài giờ.
        var redeemAt = dto.UsedAt?.ToUniversalTime() ?? DateTime.UtcNow;
        if (ZKTecoADMS.Application.Interfaces.GymVisitRules.IsFrozen(balance, redeemAt))
            return BadRequest(AppResponse<object>.Fail("Thẻ / gói đang bảo lưu — mở bảo lưu trước khi trừ buổi"));
        if (!ZKTecoADMS.Application.Interfaces.GymVisitRules.IsWithinHours(balance.AccessHours, redeemAt))
            return BadRequest(AppResponse<object>.Fail("Thẻ / gói chỉ dùng trong khung giờ đã đăng ký"));

        string? employeeName = null;
        if (dto.EmployeeId is Guid empId)
        {
            var emp = await db.Employees.AsNoTracking()
                .FirstOrDefaultAsync(e => e.Id == empId && e.Deleted == null);
            if (emp == null)
                return BadRequest(AppResponse<object>.Fail("Không tìm thấy nhân viên"));
            employeeName = $"{emp.LastName} {emp.FirstName}".Trim();
        }
        else
        {
            var settings = await db.PosStoreSellSettings.AsNoTracking()
                .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null);
            if (settings is { RequireStaffOnService: true })
                return BadRequest(AppResponse<object>.Fail("Chọn nhân viên làm buổi này"));
        }

        var usedAt = redeemAt;

        // Trừ trong giao dịch: UPDATE có điều kiện giữ khóa dòng tới lúc lưu xong dòng trừ buổi (hai máy trừ cùng lúc
        // không còn ghi đè nhau), lưu lỗi thì hoàn tác cả phần trừ.
        await using var redeemTx = PosFloorOpGuard.IsPostgres(db) ? await db.Database.BeginTransactionAsync() : null;
        if (await ZKTecoADMS.Infrastructure.Services.PosSessionBalanceOps.TryTakeAsync(db, balance, sessions, CurrentUserEmail) == null)
            return BadRequest(AppResponse<object>.Fail("Gói vừa được trừ ở máy khác — không còn đủ buổi, tải lại để xem số buổi còn"));

        var redeemTxnId = Guid.NewGuid();
        db.PosCustomerSessionTransactions.Add(new PosCustomerSessionTransaction
        {
            Id = redeemTxnId,
            StoreId = storeId,
            BalanceId = balance.Id,
            CustomerId = balance.CustomerId,
            SaleOrderId = dto.SaleOrderId,
            TransactionType = PosSessionTxnType.Redeem,
            SessionDelta = -sessions,
            RemainingAfter = balance.RemainingSessions,
            UsedAt = usedAt,
            EmployeeId = dto.EmployeeId,
            EmployeeName = employeeName,
            Note = dto.Note?.Trim(),
            ClientRequestId = rid,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        });
        // Gói liệu trình tính hoa hồng mỗi buổi → hoa hồng cho NV làm buổi này.
        PosSaleCommissionLine? commission = null;
        if (dto.EmployeeId is Guid perfEmpId)
        {
            commission = await PosStaffCommissionHelper.AddSessionCommissionAsync(
                db, storeId, balance, redeemTxnId, sessions, perfEmpId, employeeName, usedAt, CurrentUserEmail);
        }
        try
        {
            await db.SaveChangesAsync();
        }
        catch (DbUpdateException ex) when (rid != null && ex.InnerException is Npgsql.PostgresException { SqlState: "23505" })
        {
            // Hai lệnh cùng mã chạy song song: lệnh kia đã ghi → hoàn tác phần trừ của lệnh này, trả kết quả lệnh kia.
            if (redeemTx != null) await redeemTx.RollbackAsync();
            db.ChangeTracker.Clear();
            return await RedeemReplayAsync(storeId, rid) ?? Conflict(AppResponse<object>.Fail("Đang trừ buổi ở lệnh khác — tải lại"));
        }
        if (redeemTx != null) await redeemTx.CommitAsync();
        return Ok(AppResponse<object>.Success(new
        {
            balanceId = balance.Id,
            remaining = balance.RemainingSessions,
            usedAt,
            employeeName,
            commissionAmount = commission?.CommissionAmount,
        }));
    }

    /// <summary>Cộng buổi khi bán gói (gọi từ sale complete).</summary>
    public static async Task GrantSessionPacksOnSaleCompleteAsync(
        ZKTecoDbContext dbContext,
        Guid storeId,
        PosSaleOrder order,
        List<PosSaleOrderLine> lines,
        string? actorEmail)
    {
        if (!order.CustomerId.HasValue) return;

        // Không xét cờ «gói buổi» của ngành: món là gói (SessionPackCount > 0) thì khách đã trả tiền gói → luôn cộng
        // buổi. Trước đây ngành tắt gói buổi (đổi Salon → Nhà hàng…) vẫn bán được thẻ, thu tiền mà không cộng buổi.

        var productIds = lines.Select(l => l.ProductId).Distinct().ToList();
        var products = await dbContext.PosProducts.AsNoTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);

        var comboIds = products.Values
            .Where(p => p.ProductType == PosProductType.Combo)
            .Select(p => p.Id)
            .ToList();
        var comboComps = comboIds.Count == 0
            ? []
            : await dbContext.PosProductComboLines.AsNoTracking()
                .Include(c => c.ComponentProduct)
                .Where(c => comboIds.Contains(c.ComboProductId) && c.Deleted == null
                    && c.ComponentProduct != null
                    && c.ComponentProduct.Deleted == null
                    && c.ComponentProduct.SessionPackCount > 0)
                .ToListAsync();

        foreach (var line in lines)
        {
            if (!products.TryGetValue(line.ProductId, out var product)) continue;
            var lineQty = (int)Math.Max(1, Math.Round(line.Qty));

            if (PosCustomerSessionBalance.IsUnlimitedCount(product.SessionPackCount))
            {
                // Thẻ tập theo thời gian: SL 3 thẻ tháng = 3 tháng; gia hạn nối tiếp thẻ còn hạn.
                var days = (product.SessionPackValidDays > 0 ? product.SessionPackValidDays : 30) * lineQty;
                await AddMembershipAsync(dbContext, storeId, order, product, product.Name, days, actorEmail);
                continue;
            }

            if (product.SessionPackCount > 0)
            {
                AddGrantedPack(dbContext, storeId, order, product, product.Name,
                    product.SessionPackCount * lineQty, product.SessionPackValidDays, actorEmail);
                continue;
            }

            if (product.ProductType != PosProductType.Combo) continue;
            foreach (var comp in comboComps.Where(c => c.ComboProductId == product.Id))
            {
                var child = comp.ComponentProduct;
                if (child == null || child.SessionPackCount <= 0) continue;
                if (PosCustomerSessionBalance.IsUnlimitedCount(child.SessionPackCount))
                {
                    var days = (child.SessionPackValidDays > 0 ? child.SessionPackValidDays : 30)
                        * (int)Math.Max(1, Math.Round(comp.Qty)) * lineQty;
                    await AddMembershipAsync(dbContext, storeId, order, child,
                        $"{child.Name} · {product.Name}", days, actorEmail);
                    continue;
                }
                var grant = child.SessionPackCount
                    * (int)Math.Max(1, Math.Round(comp.Qty))
                    * lineQty;
                if (grant <= 0) continue;
                AddGrantedPack(dbContext, storeId, order, child,
                    $"{child.Name} · {product.Name}",
                    grant, child.SessionPackValidDays, actorEmail);
            }
        }
    }

    /// <summary>
    /// Hủy đơn đã bán thẻ tập / gói buổi → thu hồi thẻ / gói cấp từ đơn đó (trước đây hủy đơn, hoàn tiền
    /// nhưng khách vẫn giữ thẻ). Buổi đã dùng vẫn giữ trong lịch sử; ghi giao dịch điều chỉnh để tra lại.
    /// </summary>
    /// <summary>
    /// Gói / thẻ cấp từ đơn đã được dùng buổi nào chưa (lượt trừ buổi còn hiệu lực).
    /// Đơn có gói đã dùng dở thì không cho hủy: hủy sẽ hoàn đủ tiền và xóa luôn buổi khách đã làm.
    /// </summary>
    public static async Task<List<(string PackageName, int Used, int Total)>> UsedSessionPacksOnOrderAsync(
        ZKTecoDbContext dbContext, Guid storeId, Guid orderId)
    {
        var balanceIds = await dbContext.PosCustomerSessionTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId && t.SaleOrderId == orderId
                && t.TransactionType == PosSessionTxnType.Purchase && t.Deleted == null)
            .Select(t => t.BalanceId)
            .Distinct()
            .ToListAsync();
        if (balanceIds.Count == 0) return [];
        var used = await dbContext.PosCustomerSessionTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId && balanceIds.Contains(t.BalanceId) && t.Deleted == null
                && t.TransactionType == PosSessionTxnType.Redeem)
            .GroupBy(t => t.BalanceId)
            .Select(g => new { BalanceId = g.Key, Used = -g.Sum(x => x.SessionDelta) })
            .ToListAsync();
        if (used.Count == 0) return [];
        var balances = await dbContext.PosCustomerSessionBalances.AsNoTracking()
            .Where(b => balanceIds.Contains(b.Id) && b.StoreId == storeId && b.Deleted == null)
            .Select(b => new { b.Id, b.PackageName, b.TotalSessions })
            .ToListAsync();
        return balances
            .Select(b => (b.PackageName ?? "Gói buổi", used.FirstOrDefault(u => u.BalanceId == b.Id)?.Used ?? 0, b.TotalSessions))
            .Where(x => x.Item2 > 0)
            .ToList();
    }

    /// <summary>
    /// Trả hàng dòng gói buổi (lẻ hoặc trong combo): thu hồi số buổi tương ứng SL trả từ gói cấp bởi đơn này.
    /// <paramref name="apply"/> = false chỉ kiểm (trước transaction); true thì trừ buổi + ghi sổ điều chỉnh.
    /// Trả về lỗi khi khách đã dùng vào phần buổi đang trả (hoàn tiền mà vẫn giữ buổi đã làm).
    /// </summary>
    public static async Task<string?> RevokeSessionPacksOnReturnAsync(
        ZKTecoDbContext db, Guid storeId, Guid orderId,
        IReadOnlyCollection<(Guid ProductId, decimal Qty)> returned, string? actorEmail, bool apply,
        string? returnNo = null)
    {
        if (returned.Count == 0) return null;
        var tag = string.IsNullOrWhiteSpace(returnNo) ? "" : $" {ReturnPackTag(returnNo)}";
        var ids = returned.Select(r => r.ProductId).Distinct().ToList();
        var sold = await db.PosProducts.IgnoreQueryFilters().AsNoTracking()
            .Where(p => ids.Contains(p.Id) && p.StoreId == storeId)
            .Select(p => new { p.Id, p.Name, p.ProductType, p.SessionPackCount, p.SessionPackValidDays })
            .ToListAsync();
        var comboIds = sold.Where(p => p.ProductType == PosProductType.Combo).Select(p => p.Id).ToList();
        var comps = comboIds.Count == 0
            ? []
            : await db.PosProductComboLines.AsNoTracking()
                .Where(c => comboIds.Contains(c.ComboProductId) && c.Deleted == null
                    && c.ComponentProduct != null && c.ComponentProduct.SessionPackCount > 0)
                .Select(c => new { c.ComboProductId, c.ComponentProductId, c.Qty, c.ComponentProduct!.SessionPackCount,
                    c.ComponentProduct.SessionPackValidDays })
                .ToListAsync();

        // Gói cần thu: packProductId → (số buổi, thẻ thời gian?, số ngày hạn cần rút của thẻ thời gian)
        var need = new Dictionary<Guid, (decimal Sessions, bool Unlimited, decimal Days)>();
        void Add(Guid packId, int packCount, int validDays, decimal units)
        {
            var unlimited = PosCustomerSessionBalance.IsUnlimitedCount(packCount);
            var cur = need.GetValueOrDefault(packId);
            need[packId] = (cur.Sessions + (unlimited ? 0 : packCount * units), unlimited || cur.Unlimited,
                cur.Days + (unlimited ? Math.Max(0, validDays) * units : 0));
        }
        foreach (var (productId, qty) in returned)
        {
            var p = sold.FirstOrDefault(x => x.Id == productId);
            if (p == null) continue;
            if (p.SessionPackCount > 0) Add(p.Id, p.SessionPackCount, p.SessionPackValidDays, qty);
            else if (p.ProductType == PosProductType.Combo)
                foreach (var c in comps.Where(c => c.ComboProductId == p.Id))
                    Add(c.ComponentProductId, c.SessionPackCount, c.SessionPackValidDays, Math.Max(1, Math.Round(c.Qty)) * qty);
        }
        if (need.Count == 0) return null;

        var balanceIds = await db.PosCustomerSessionTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId && t.SaleOrderId == orderId
                && t.TransactionType == PosSessionTxnType.Purchase && t.Deleted == null)
            .Select(t => t.BalanceId).Distinct().ToListAsync();
        var q = db.PosCustomerSessionBalances
            .Where(b => balanceIds.Contains(b.Id) && b.StoreId == storeId && b.Deleted == null);
        var balances = apply ? await q.AsTracking().ToListAsync() : await q.AsNoTracking().ToListAsync();
        var redeemed = await db.PosCustomerSessionTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId && balanceIds.Contains(t.BalanceId) && t.Deleted == null
                && t.TransactionType == PosSessionTxnType.Redeem)
            .Select(t => t.BalanceId).Distinct().ToListAsync();
        var now = DateTime.UtcNow;

        foreach (var (packId, (sessions, unlimited, days)) in need)
        {
            var mine = balances.Where(b => b.ProductId == packId).OrderByDescending(b => b.RemainingSessions).ToList();
            if (mine.Count == 0) continue; // đơn cũ chưa cấp gói (bán khách lẻ) → không có gì để thu
            var name = mine[0].PackageName ?? "Gói buổi";
            if (unlimited)
            {
                // Trả một phần thẻ nhiều tháng (bán «Thẻ tháng» × 3 = một thẻ 90 ngày, trả 1): rút ngắn hạn thẻ tương
                // ứng thay vì xóa cả thẻ. Chỉ khi phần rút còn ở tương lai (khách chưa tập vào phần đó).
                var cutDays = (int)Math.Round(days);
                var card = mine.Count == 1 ? mine[0] : null;
                if (card?.ExpiresAt is DateTime exp && cutDays > 0)
                {
                    var newExp = exp.AddDays(-cutDays);
                    if (newExp > now && newExp > card.CreatedAt.AddDays(1))
                    {
                        if (!apply) continue;
                        card.ExpiresAt = newExp;
                        card.UpdatedAt = now;
                        card.UpdatedBy = actorEmail;
                        db.PosCustomerSessionTransactions.Add(new PosCustomerSessionTransaction
                        {
                            Id = Guid.NewGuid(),
                            StoreId = storeId,
                            BalanceId = card.Id,
                            CustomerId = card.CustomerId,
                            SaleOrderId = orderId,
                            TransactionType = PosSessionTxnType.Adjust,
                            SessionDelta = 0,
                            RemainingAfter = card.RemainingSessions,
                            Note = $"Trả hàng — rút {cutDays} ngày thẻ {name} (hạn {newExp.AddHours(7):dd/MM/yyyy}){tag}",
                            IsActive = true,
                            CreatedBy = actorEmail,
                        });
                        continue;
                    }
                }
                if (mine.Any(b => redeemed.Contains(b.Id)))
                    return $"Không trả được: thẻ «{name}» đã được dùng — trả hàng sẽ hoàn tiền mà khách vẫn giữ lượt đã dùng.";
                if (!apply) continue;
                foreach (var b in mine) Revoke(b, b.RemainingSessions, $"Trả hàng — thu hồi thẻ {name}{tag}", delete: true);
                continue;
            }
            var n = (int)Math.Ceiling(sessions);
            var remaining = mine.Sum(b => b.RemainingSessions);
            if (remaining < n)
                return $"Không trả được: gói «{name}» chỉ còn {remaining} buổi (khách đã dùng {mine.Sum(b => b.TotalSessions) - remaining}) " +
                       $"mà trả hàng cần thu hồi {n} buổi. Điều chỉnh gói ở hồ sơ khách rồi lập phiếu chi trả khách.";
            if (!apply) continue;
            foreach (var b in mine)
            {
                if (n <= 0) break;
                var take = Math.Min(n, b.RemainingSessions);
                if (take <= 0) continue;
                n -= take;
                Revoke(b, take, $"Trả hàng — thu hồi {take} buổi {name}{tag}",
                    delete: take == b.RemainingSessions && !redeemed.Contains(b.Id));
            }
        }
        return null;

        void Revoke(PosCustomerSessionBalance b, int take, string note, bool delete)
        {
            b.RemainingSessions -= take;
            b.UpdatedAt = now;
            b.UpdatedBy = actorEmail;
            if (delete)
            {
                b.IsActive = false;
                b.Deleted = now;
                b.DeletedBy = actorEmail;
            }
            db.PosCustomerSessionTransactions.Add(new PosCustomerSessionTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                BalanceId = b.Id,
                CustomerId = b.CustomerId,
                SaleOrderId = orderId,
                TransactionType = PosSessionTxnType.Adjust,
                SessionDelta = -take,
                RemainingAfter = b.RemainingSessions,
                Note = note,
                IsActive = true,
                CreatedBy = actorEmail,
            });
        }
    }

    /// <summary>Đánh dấu dòng sổ gói buổi do phiếu trả <paramref name="returnNo"/> thu hồi (để hủy phiếu thì trả lại).</summary>
    internal static string ReturnPackTag(string returnNo) => $"[phiếu {returnNo.Trim()}]";

    /// <summary>
    /// Hủy phiếu trả: trả lại gói / thẻ mà phiếu đó đã thu hồi (cộng lại buổi, khôi phục thẻ đã xóa, kéo dài lại hạn
    /// thẻ đã rút). Trước đây hủy phiếu trả thì đơn lại tính đủ tiền mà khách mất gói.
    /// </summary>
    internal static async Task RestoreSessionPacksOnReturnCancelAsync(
        ZKTecoDbContext db, Guid storeId, Guid orderId, string returnNo, string? actorEmail)
    {
        var tag = ReturnPackTag(returnNo);
        var rows = await db.PosCustomerSessionTransactions.AsTracking()
            .Where(t => t.StoreId == storeId && t.SaleOrderId == orderId && t.Deleted == null
                && t.TransactionType == PosSessionTxnType.Adjust && t.Note != null && t.Note.EndsWith(tag))
            .ToListAsync();
        if (rows.Count == 0) return;
        var balanceIds = rows.Select(r => r.BalanceId).Distinct().ToList();
        var balances = await db.PosCustomerSessionBalances.IgnoreQueryFilters().AsTracking()
            .Where(b => balanceIds.Contains(b.Id) && b.StoreId == storeId)
            .ToDictionaryAsync(b => b.Id);
        var now = DateTime.UtcNow;
        var dayCut = new System.Text.RegularExpressions.Regex(@"rút (\d+) ngày");
        foreach (var r in rows)
        {
            r.Deleted = now;
            r.DeletedBy = actorEmail;
            r.IsActive = false;
            if (!balances.TryGetValue(r.BalanceId, out var b)) continue;
            if (r.SessionDelta < 0) b.RemainingSessions += -r.SessionDelta;
            var m = dayCut.Match(r.Note ?? "");
            if (m.Success && b.ExpiresAt is DateTime exp && int.TryParse(m.Groups[1].Value, out var d))
                b.ExpiresAt = exp.AddDays(d);
            if (b.Deleted != null)
            {
                b.Deleted = null;
                b.DeletedBy = null;
                b.IsActive = true;
            }
            b.UpdatedAt = now;
            b.UpdatedBy = actorEmail;
        }
    }

    public static async Task RevokeSessionPacksOnSaleCancelAsync(
        ZKTecoDbContext dbContext, Guid storeId, Guid orderId, string? actorEmail)
    {
        var balanceIds = await dbContext.PosCustomerSessionTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId && t.SaleOrderId == orderId
                && t.TransactionType == PosSessionTxnType.Purchase && t.Deleted == null)
            .Select(t => t.BalanceId)
            .Distinct()
            .ToListAsync();
        await RestoreSessionRedeemsOnOrderAsync(dbContext, storeId, orderId, actorEmail, balanceIds);
        if (balanceIds.Count == 0) return;
        var balances = await dbContext.PosCustomerSessionBalances.AsTracking()
            .Where(b => balanceIds.Contains(b.Id) && b.StoreId == storeId && b.Deleted == null)
            .ToListAsync();
        var now = DateTime.UtcNow;
        foreach (var b in balances)
        {
            var removed = b.RemainingSessions;
            b.RemainingSessions = 0;
            b.IsActive = false;
            b.Deleted = now;
            b.DeletedBy = actorEmail;
            dbContext.PosCustomerSessionTransactions.Add(new PosCustomerSessionTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                BalanceId = b.Id,
                CustomerId = b.CustomerId,
                SaleOrderId = orderId,
                TransactionType = PosSessionTxnType.Adjust,
                SessionDelta = -removed,
                RemainingAfter = 0,
                Note = $"Hủy đơn — thu hồi {b.PackageName}",
                IsActive = true,
                CreatedBy = actorEmail,
            });
        }
    }

    /// <summary>
    /// Hủy đơn (đã thanh toán hoặc đơn tạm) có buổi trừ từ gói của khách gắn vào đơn (spa trừ 1 buổi liệu trình vào
    /// hóa đơn): trả lại buổi, bỏ dòng trừ buổi (không còn tính «đã dùng») và hoa hồng của buổi đó. Trước đây chỉ thu
    /// hồi gói bán trong đơn — khách mất buổi đã trừ. Gói bán trong chính đơn này (<paramref name="revokedBalanceIds"/>)
    /// bị thu hồi cả gói nên bỏ qua. Gọi trước SaveChanges.
    /// </summary>
    public static async Task RestoreSessionRedeemsOnOrderAsync(
        ZKTecoDbContext dbContext, Guid storeId, Guid orderId, string? actorEmail,
        IReadOnlyCollection<Guid>? revokedBalanceIds = null)
    {
        var redeems = await dbContext.PosCustomerSessionTransactions.AsTracking()
            .Where(t => t.StoreId == storeId && t.SaleOrderId == orderId && t.Deleted == null
                && t.TransactionType == PosSessionTxnType.Redeem)
            .ToListAsync();
        if (revokedBalanceIds is { Count: > 0 })
            redeems = redeems.Where(t => !revokedBalanceIds.Contains(t.BalanceId)).ToList();
        if (redeems.Count == 0) return;
        var ids = redeems.Select(t => t.BalanceId).Distinct().ToList();
        var balances = await dbContext.PosCustomerSessionBalances.AsTracking()
            .Where(b => ids.Contains(b.Id) && b.StoreId == storeId && b.Deleted == null)
            .ToDictionaryAsync(b => b.Id);
        var now = DateTime.UtcNow;
        foreach (var t in redeems)
        {
            t.Deleted = now;
            t.DeletedBy = actorEmail;
            t.IsActive = false;
            if (!balances.TryGetValue(t.BalanceId, out var b)) continue;
            var back = -t.SessionDelta;
            if (back <= 0) continue;
            b.RemainingSessions += back;
            b.UpdatedAt = now;
            b.UpdatedBy = actorEmail;
            dbContext.PosCustomerSessionTransactions.Add(new PosCustomerSessionTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                BalanceId = b.Id,
                CustomerId = b.CustomerId,
                SaleOrderId = orderId,
                TransactionType = PosSessionTxnType.Adjust,
                SessionDelta = back,
                RemainingAfter = b.RemainingSessions,
                Note = $"Hủy đơn — trả lại {back} buổi {b.PackageName}",
                IsActive = true,
                CreatedBy = actorEmail,
            });
        }
        var txIds = redeems.Select(t => (Guid?)t.Id).ToList();
        await dbContext.PosSaleCommissionLines
            .Where(c => c.StoreId == storeId && c.Deleted == null && txIds.Contains(c.SessionTransactionId))
            .ExecuteUpdateAsync(s => s.SetProperty(c => c.Deleted, now).SetProperty(c => c.DeletedBy, actorEmail)
                .SetProperty(c => c.IsActive, false));
    }

    /// <summary>Thẻ tập theo thời gian — bắt đầu từ lúc hết hạn thẻ cùng loại còn hiệu lực (gia hạn nối tiếp).</summary>
    static async Task AddMembershipAsync(
        ZKTecoDbContext dbContext,
        Guid storeId,
        PosSaleOrder order,
        PosProduct product,
        string packageName,
        int days,
        string? actorEmail)
    {
        if (!order.CustomerId.HasValue || days <= 0) return;
        var now = DateTime.UtcNow;
        var customerId = order.CustomerId.Value;
        // Nối tiếp mọi thẻ thời gian còn hạn CÙNG khung giờ tập (trước chỉ cùng sản phẩm: đang có thẻ 1 tháng
        // mua thẻ 3 tháng → thẻ mới tính từ hôm nay, chồng lên thẻ cũ, khách mất thời gian đã trả).
        var hours = product.GymAccessHours ?? "";
        var dbLatest = await dbContext.PosCustomerSessionBalances.AsNoTracking()
            .Where(b => b.StoreId == storeId && b.CustomerId == customerId && (b.AccessHours ?? "") == hours
                && b.Deleted == null && b.TotalSessions >= PosCustomerSessionBalance.UnlimitedSessions
                && b.ExpiresAt != null && b.ExpiresAt > now)
            .MaxAsync(b => (DateTime?)b.ExpiresAt);
        // Cùng đơn có thể bán 2 dòng thẻ giống nhau → xét cả bản ghi vừa thêm chưa lưu.
        var pendingLatest = dbContext.ChangeTracker.Entries<PosCustomerSessionBalance>()
            .Where(e => e.State == EntityState.Added && e.Entity.CustomerId == customerId
                && (e.Entity.AccessHours ?? "") == hours
                && PosCustomerSessionBalance.IsUnlimitedCount(e.Entity.TotalSessions))
            .Select(e => e.Entity.ExpiresAt)
            .Max();
        var start = new[] { now, dbLatest ?? now, pendingLatest ?? now }.Max();
        AddGrantedPack(dbContext, storeId, order, product, packageName,
            PosCustomerSessionBalance.UnlimitedSessions, 0, actorEmail, start.AddDays(days));
    }

    static void AddGrantedPack(
        ZKTecoDbContext dbContext,
        Guid storeId,
        PosSaleOrder order,
        PosProduct product,
        string packageName,
        int grant,
        int validDays,
        string? actorEmail,
        DateTime? expiresAt = null)
    {
        if (grant <= 0 || !order.CustomerId.HasValue) return;
        var unlimited = PosCustomerSessionBalance.IsUnlimitedCount(grant);
        var balance = new PosCustomerSessionBalance
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            CustomerId = order.CustomerId.Value,
            ProductId = product.Id,
            PackageName = packageName,
            TotalSessions = grant,
            RemainingSessions = grant,
            ExpiresAt = expiresAt ?? (validDays > 0 ? DateTime.UtcNow.AddDays(validDays) : null),
            // Thẻ sáng / giờ thấp điểm: khung giờ theo hàng lúc bán.
            AccessHours = product.GymAccessHours,
            IsActive = true,
            CreatedBy = actorEmail,
        };
        dbContext.PosCustomerSessionBalances.Add(balance);
        dbContext.PosCustomerSessionTransactions.Add(new PosCustomerSessionTransaction
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            BalanceId = balance.Id,
            CustomerId = order.CustomerId.Value,
            SaleOrderId = order.Id,
            TransactionType = PosSessionTxnType.Purchase,
            SessionDelta = grant,
            RemainingAfter = grant,
            Note = unlimited
                ? $"Mua thẻ {packageName} (hạn {balance.ExpiresAt!.Value.AddHours(7):dd/MM/yyyy})"
                : $"Mua gói {packageName}",
            IsActive = true,
            CreatedBy = actorEmail,
        });
    }

    /// <summary>
    /// Phần tiền giờ chưa ghi vào dòng của các dịch vụ tính giờ ĐANG CHẠY trên đơn nháp:
    /// (tiền giờ tính tới hiện tại) − (thành tiền đang lưu). Trả về theo đơn.
    /// </summary>
    async Task<Dictionary<Guid, decimal>> LiveTimedExtraAsync(Guid storeId, List<Guid> orderIds)
    {
        if (orderIds.Count == 0) return [];
        var timedModes = PosServiceBillingHelper.TimedModes;
        var rows = await (from l in db.PosSaleOrderLines.AsNoTracking()
                          join pr in db.PosProducts.AsNoTracking() on l.ProductId equals pr.Id
                          where orderIds.Contains(l.SaleOrderId) && l.StoreId == storeId && l.Deleted == null
                              && l.ServiceEndedAt == null
                              && pr.ProductType == PosProductType.Service
                              && timedModes.Contains(pr.ServiceBillingMode)
                          select new { Line = l, Product = pr })
            .ToListAsync();
        if (rows.Count == 0) return [];
        var orders = await db.PosSaleOrders.AsNoTracking()
            .Where(o => orderIds.Contains(o.Id) && o.StoreId == storeId)
            .Select(o => new { o.Id, o.ServiceStartedAt, o.ResourceSessionId, o.ServiceResourceId, o.SplitFromOrderId })
            .ToDictionaryAsync(o => o.Id);
        var sellSettings = await db.PosStoreSellSettings.AsNoTracking()
            .FirstOrDefaultAsync(s => s.StoreId == storeId && s.Deleted == null);
        var hotelPolicy = HotelStayPolicy.ForStore(sellSettings?.SellProfile == PosSellProfile.Hotel, sellSettings?.ExtraJson);
        // Phiên bàn của từng đơn: cùng cách chọn lúc chốt đơn (phiên gắn đơn, hoặc phiên đang mở của bàn).
        var sessionIds = orders.Values.Where(o => o.ResourceSessionId != null).Select(o => o.ResourceSessionId!.Value).ToList();
        var resourceIds = orders.Values.Where(o => o.ResourceSessionId == null && o.SplitFromOrderId == null
            && o.ServiceResourceId != null).Select(o => o.ServiceResourceId!.Value).Distinct().ToList();
        var sessions = await db.PosResourceSessions.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null
                && (sessionIds.Contains(x.Id)
                    || (resourceIds.Contains(x.ResourceId)
                        && (x.Status == PosResourceSessionStatus.Open || x.Status == PosResourceSessionStatus.Paused))))
            .ToListAsync();
        var now = DateTime.UtcNow;
        foreach (var sess in sessions) PosServiceBillingHelper.FinalizeOpenPause(sess, now); // chỉ trong bộ nhớ
        PosResourceSession? SessionOf(Guid orderId)
        {
            if (!orders.TryGetValue(orderId, out var o)) return null;
            if (o.ResourceSessionId is Guid sid) return sessions.FirstOrDefault(x => x.Id == sid);
            if (o.SplitFromOrderId != null || o.ServiceResourceId is not Guid rid) return null;
            return sessions.Where(x => x.ResourceId == rid).OrderByDescending(x => x.StartedAt).FirstOrDefault();
        }

        var result = new Dictionary<Guid, decimal>();
        foreach (var r in rows)
        {
            var orderStart = orders.TryGetValue(r.Line.SaleOrderId, out var om) ? om.ServiceStartedAt : null;
            if (PosSalesController.TimedLineStart(r.Line.ServiceStartedAt, orderStart, sellSettings, now) is not DateTime started)
                continue;
            var session = SessionOf(r.Line.SaleOrderId);
            // Tạm dừng cả bàn + tạm dừng riêng của dòng, đêm khách sạn, phụ thu khung giờ, topping — như lúc thanh
            // toán (trước đây chỉ tính phút thô: bàn đang dừng vẫn thấy tiền chạy, phòng KS hiện theo giờ).
            var (_, _, _, live, _) = PosSalesController.ComputeTimedLine(
                r.Product, r.Line, started, now, session?.AccumulatedPauseMinutes ?? 0, session?.PauseLogJson,
                hotelPolicy, pausedAt: r.Line.ServicePausedAt);
            var extra = live - r.Line.LineTotal;
            if (extra > 0) result[r.Line.SaleOrderId] = result.GetValueOrDefault(r.Line.SaleOrderId) + extra;
        }
        return result;
    }
}
