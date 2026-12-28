using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Services;

/// <summary>Các loại thông báo hiện trên màn thiết lập; «Bán hàng» tách thành 4 nhóm con (<see cref="NotificationCategoryCodes.PosTopics"/>).</summary>
public static class NotificationTopics
{
    public sealed record Item(string Code, string Name, string? Description, string? Icon, int Order, bool DefaultEnabled);

    static readonly (string Code, string Name, string Description, string Icon)[] Pos =
    [
        (NotificationCategoryCodes.PosTable, "Đơn khách đặt và phục vụ bàn",
            "Đơn QR, đơn online, đặt bàn, gọi nhân viên, gửi thu ngân, món đã xong", "table_restaurant"),
        (NotificationCategoryCodes.PosSale, "Đơn bán vừa thu tiền", "Từng hóa đơn vừa thanh toán, lịch chăm sóc khách báo giá", "receipt_long"),
        (NotificationCategoryCodes.PosStock, "Kho hàng", "Hàng cần nhập thêm, sắp hết hạn, phiếu nhập hoàn tất", "inventory_2"),
        (NotificationCategoryCodes.PosAlert, "Cảnh báo bán hàng",
            "Hủy đơn đã thu tiền, hủy món đã báo bếp, giảm giá lớn, lệch tiền ca, khách chuyển tiền hai lần", "shield"),
    ];

    /// <summary>Thứ tự nhân 10 để 4 nhóm con chen đúng chỗ của «Bán hàng».</summary>
    public static List<Item> From(IEnumerable<NotificationCategory> categories) =>
        categories.SelectMany(c => c.Code.Equals("pos", StringComparison.OrdinalIgnoreCase)
                ? Pos.Select((p, i) => new Item(p.Code, p.Name, p.Description, p.Icon, c.DisplayOrder * 10 + i, c.DefaultEnabled))
                : [new Item(c.Code, c.DisplayName, c.Description, c.Icon, c.DisplayOrder * 10, c.DefaultEnabled)])
            .OrderBy(t => t.Order).ToList();
}
