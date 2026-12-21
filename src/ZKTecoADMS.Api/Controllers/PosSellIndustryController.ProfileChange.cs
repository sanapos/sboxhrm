using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Đổi ngành không làm mất chức năng đang có dữ liệu / đã thu tiền: gói buổi khách còn dư, dịch vụ tính giờ,
/// báo chế biến đang dùng. Trước đây đổi ngành tắt cứng theo bảng mặc định — Salon → Nhà hàng: khách còn 8 buổi
/// không trừ được, bán thẻ buổi vẫn thu tiền mà không cộng buổi.
/// </summary>
public partial class PosSellIndustryController
{
    public record ProfileChangeImpactItem(string Key, string Label, string Detail, bool Kept);

    /// <summary>
    /// Chức năng sẽ tắt khi đổi sang <paramref name="to"/> mà cửa hàng đang có dữ liệu — app hiện để người dùng
    /// xác nhận trước khi đổi. <c>kept</c> = máy chủ tự giữ lại (không tắt).
    /// </summary>
    [HttpGet("sell-settings/profile-change-impact")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<ProfileChangeImpactItem>>>> ProfileChangeImpact([FromQuery] string? to)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<ProfileChangeImpactItem>>.Fail("Thiếu cửa hàng"));
        if (!TryParseSellProfile(to, out var profile))
            return BadRequest(AppResponse<List<ProfileChangeImpactItem>>.Fail($"Hồ sơ ngành không hợp lệ: {to}"));
        var current = await LoadSellSettingsAsync(storeId)
                      ?? PosServiceBillingHelper.CreateDefault(storeId, CurrentUserEmail);
        if (current.SellProfile == profile)
            return Ok(AppResponse<List<ProfileChangeImpactItem>>.Success([]));
        var after = PosSellProfileDefaults.Create(storeId, null, profile);
        after.ExtraJson = current.ExtraJson;
        var items = await ProfileChangeImpactAsync(storeId, current, after);
        return Ok(AppResponse<List<ProfileChangeImpactItem>>.Success(items));
    }

    /// <summary>
    /// So thiết lập trước / sau đổi ngành với dữ liệu thật; mục «đáng tiền» (gói buổi, tính giờ, báo chế biến) tự
    /// giữ — áp vào <paramref name="after"/> khi <paramref name="apply"/>.
    /// </summary>
    async Task<List<ProfileChangeImpactItem>> ProfileChangeImpactAsync(
        Guid storeId, PosStoreSellSettings before, PosStoreSellSettings after, bool apply = false)
    {
        var items = new List<ProfileChangeImpactItem>();
        var now = DateTime.UtcNow;

        // 1) Gói buổi / thẻ tháng: khách đã trả tiền trước — ngành mới tắt (hoặc cửa hàng chưa bật mà khách đã có
        // buổi, vd. bán thẻ khi đang ở ngành khác) thì vẫn bật để màn bán còn nút trừ buổi / check-in.
        if (!after.EnableSessionPacks)
        {
            var customers = await db.PosCustomerSessionBalances.AsNoTracking()
                .Where(b => b.StoreId == storeId && b.Deleted == null && b.RemainingSessions > 0
                            && (b.ExpiresAt == null || b.ExpiresAt > now))
                .Select(b => b.CustomerId).Distinct().CountAsync();
            var packProducts = await db.PosProducts.AsNoTracking()
                .CountAsync(p => p.StoreId == storeId && p.Deleted == null && p.IsActive && p.SessionPackCount > 0);
            if (customers > 0 || (before.EnableSessionPacks && packProducts > 0))
            {
                if (apply) after.EnableSessionPacks = true;
                var parts = new List<string>();
                if (customers > 0) parts.Add($"{customers} khách còn buổi / thẻ chưa dùng hết");
                if (packProducts > 0) parts.Add($"{packProducts} gói đang bán");
                items.Add(new("sessionPacks", "Gói buổi / thẻ thành viên", string.Join(", ", parts), true));
            }
        }

        // 2) Tính tiền theo giờ: còn dịch vụ giờ / block / ngày đang bán và ngành mới vẫn dùng bàn / phòng.
        if (before.EnableHourlyBilling && !after.EnableHourlyBilling)
        {
            var timed = await db.PosProducts.AsNoTracking()
                .CountAsync(p => p.StoreId == storeId && p.Deleted == null && p.IsActive
                                 && p.ProductType == PosProductType.Service && timedModes.Contains(p.ServiceBillingMode));
            if (timed > 0)
            {
                var keep = after.EnableResources;
                if (apply && keep) after.EnableHourlyBilling = true;
                items.Add(new("hourlyBilling", "Tính tiền theo giờ",
                    keep
                        ? $"{timed} dịch vụ tính giờ đang bán — vẫn tính theo giờ"
                        : $"{timed} dịch vụ tính giờ sẽ bán theo giá cố định (ngành mới không dùng bàn / phòng)",
                    keep));
            }
        }

        // 3) Báo chế biến: nhà hàng (nút «Theo ngành») đang gửi bếp → ngành khác vẫn giữ nút Báo chế biến.
        if (before.SellProfile == PosSellProfile.Restaurant && after.SellProfile != PosSellProfile.Restaurant
            && InvoiceActionButton(before.ExtraJson) == null)
        {
            var since = now.AddDays(-30);
            var used = await db.PosSaleOrderLines.AsNoTracking()
                .AnyAsync(l => l.StoreId == storeId && l.KitchenSentAt != null && l.KitchenSentAt > since);
            if (used)
            {
                if (apply) after.ExtraJson = WithInvoiceActionButton(after.ExtraJson, "kitchen");
                items.Add(new("kitchen", "Báo chế biến (bếp / bar)", "Cửa hàng đang gửi món xuống bếp — giữ nút Báo chế biến", true));
            }
        }

        // 4) Tính tiền phòng theo đêm: khách sạn (chưa tự lưu quy tắc) dùng mặc định nhận 14:00 / trả 12:00. Đổi sang
        // ngành khác mà còn dịch vụ thuê theo ngày thì máy chủ chuyển âm thầm sang khối 24 giờ (khách 20:00 → 13:00
        // hôm sau thôi phụ thu trả muộn) — ghi lại quy tắc đêm vào thiết lập để giá phòng không đổi.
        if (before.SellProfile == PosSellProfile.Hotel && after.SellProfile != PosSellProfile.Hotel
            && after.EnableResources && !HotelStayPolicy.HasSection(after.ExtraJson))
        {
            var dayProducts = await db.PosProducts.AsNoTracking()
                .CountAsync(p => p.StoreId == storeId && p.Deleted == null && p.IsActive
                                 && p.ProductType == PosProductType.Service
                                 && p.ServiceBillingMode == PosServiceBillingMode.PerDay);
            if (dayProducts > 0)
            {
                if (apply) after.ExtraJson = WithHotelNightMode(after.ExtraJson);
                items.Add(new("hotelNights", "Tính tiền phòng theo đêm",
                    $"{dayProducts} dịch vụ thuê theo ngày — giữ giờ nhận / trả phòng như khách sạn", true));
            }
        }

        // 5) Sơ đồ bàn / phòng: còn bàn, QR gọi món tại bàn — KHÔNG tự giữ (đổi sang bán lẻ là chủ ý), chỉ cảnh báo.
        if (before.EnableResources && !after.EnableResources)
        {
            var resources = await db.PosServiceResources.AsNoTracking()
                .CountAsync(r => r.StoreId == storeId && r.Deleted == null && r.IsActive);
            if (resources > 0)
                items.Add(new("resources", "Sơ đồ bàn / phòng",
                    before.EnableQrTableOrder
                        ? $"{resources} bàn / phòng ẩn khỏi màn bán; QR gọi món tại bàn ngừng nhận đơn"
                        : $"{resources} bàn / phòng ẩn khỏi màn bán (không xóa, bật lại được)",
                    false));
        }
        return items;
    }

    public record FeatureUsageDto(
        bool FnbItems, bool TimedProducts, bool DayProducts, bool PackProducts, bool SessionBalances,
        bool Shipments, bool Reservations, bool StayGuests);

    /// <summary>
    /// Cửa hàng đang có dữ liệu của chức năng nào — app hiện menu / báo cáo / bộ lọc theo dữ liệu thật thay vì theo
    /// tên ngành (cafe đổi sang bán lẻ vẫn xem được tồn NVL; khách sạn đổi sang phòng giờ vẫn có sổ lưu trú).
    /// </summary>
    [HttpGet("sell-settings/feature-usage")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<FeatureUsageDto>>> FeatureUsage()
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<FeatureUsageDto>.Fail("Thiếu cửa hàng"));
        var now = DateTime.UtcNow;
        var products = db.PosProducts.AsNoTracking().Where(p => p.StoreId == storeId && p.Deleted == null);
        var fnb = await products.AnyAsync(p => p.ProductType == PosProductType.Material || p.ProductType == PosProductType.Topping);
        var timed = await products.AnyAsync(p => p.ProductType == PosProductType.Service && timedModes.Contains(p.ServiceBillingMode));
        var day = await products.AnyAsync(p => p.ProductType == PosProductType.Service && p.ServiceBillingMode == PosServiceBillingMode.PerDay);
        var packs = await products.AnyAsync(p => p.SessionPackCount > 0);
        var balances = await db.PosCustomerSessionBalances.AsNoTracking()
            .AnyAsync(b => b.StoreId == storeId && b.Deleted == null && b.RemainingSessions > 0
                           && (b.ExpiresAt == null || b.ExpiresAt > now));
        var since = now.AddDays(-90);
        var shipments = await db.PosSaleOrders.AsNoTracking()
            .AnyAsync(o => o.StoreId == storeId && o.Deleted == null && o.DeliveryTrackingCode != null && o.CreatedAt > since);
        var reservations = await db.PosResourceReservations.AsNoTracking()
            .AnyAsync(r => r.StoreId == storeId && r.Deleted == null
                           && (r.Status == PosResourceReservationStatus.Booked || r.ReservedAt > since));
        var stay = await db.PosStayGuests.AsNoTracking()
            .AnyAsync(g => g.StoreId == storeId && g.Deleted == null && g.CreatedAt > now.AddDays(-365));
        return Ok(AppResponse<FeatureUsageDto>.Success(
            new(fnb, timed, day, packs, balances, shipments, reservations, stay)));
    }

    /// <summary>Giá trị «Nút dưới hóa đơn» đã chọn; null = theo ngành.</summary>
    static string? InvoiceActionButton(string? extraJson)
    {
        if (string.IsNullOrWhiteSpace(extraJson)) return null;
        try
        {
            using var doc = System.Text.Json.JsonDocument.Parse(extraJson);
            return doc.RootElement.ValueKind == System.Text.Json.JsonValueKind.Object
                   && doc.RootElement.TryGetProperty("invoiceActionButton", out var v)
                   && v.ValueKind == System.Text.Json.JsonValueKind.String
                   && v.GetString() is "kitchen" or "warehouse" or "none"
                ? v.GetString()
                : null;
        }
        catch (System.Text.Json.JsonException)
        {
            return null;
        }
    }

    /// <summary>Ghi mục «hotel» = quy tắc mặc định (tính theo đêm) nếu chưa có.</summary>
    internal static string? WithHotelNightMode(string? extraJson)
    {
        var p = HotelStayPolicy.Default;
        static string T(int m) => $"{m / 60:00}:{m % 60:00}";
        return WithJsonProp(extraJson, "hotel", new System.Text.Json.Nodes.JsonObject
        {
            ["nightMode"] = true,
            ["checkIn"] = T(p.CheckInMinute),
            ["checkOut"] = T(p.CheckOutMinute),
            ["lateHalfUntil"] = T(p.LateHalfUntilMinute),
            ["earlyHalfFrom"] = T(p.EarlyHalfFromMinute),
            ["graceMinutes"] = p.GraceMinutes,
            ["halfFraction"] = p.HalfFraction,
        });
    }

    static string? WithInvoiceActionButton(string? extraJson, string value) =>
        WithJsonProp(extraJson, "invoiceActionButton", System.Text.Json.Nodes.JsonValue.Create(value));

    static string? WithJsonProp(string? extraJson, string key, System.Text.Json.Nodes.JsonNode? value)
    {
        System.Text.Json.Nodes.JsonObject? root;
        try
        {
            root = string.IsNullOrWhiteSpace(extraJson)
                ? new System.Text.Json.Nodes.JsonObject()
                : System.Text.Json.Nodes.JsonNode.Parse(extraJson) as System.Text.Json.Nodes.JsonObject;
        }
        catch (System.Text.Json.JsonException)
        {
            return extraJson;
        }
        if (root == null) return extraJson;
        root[key] = value;
        return root.ToJsonString();
    }
}
