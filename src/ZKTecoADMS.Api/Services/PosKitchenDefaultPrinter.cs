using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Quy tắc DUY NHẤT chọn «máy bếp mặc định» — máy nhận phiếu bếp của món chưa gán máy in. Dùng chung cho phiếu bếp
/// máy chủ tự gửi (<see cref="PosPrintDispatchService.ResolvePrintersAsync"/>) và trạm KDS nhận «món chưa gán»
/// (PosKdsController) — trước đây KDS chọn máy mặc định / vai trò tạo sớm, còn phiếu in chọn USB &gt; LAN &gt; BT &gt;
/// Sunmi, nên món hiện ở một trạm mà phiếu ra máy khác.
/// <para>Ứng viên: máy chưa xóa, đang bật, có vai trò Phiếu bếp (route chưa xóa, đang bật). Xếp theo thứ tự:</para>
/// <list type="number">
/// <item>(chỉ khi in) máy đang Lỗi / Mất kết nối xếp cuối — KDS bỏ qua bước này để món không nhảy trạm theo
/// tình trạng máy in;</item>
/// <item>cổng: USB → LAN → Bluetooth → máy tích hợp (Sunmi / iMin);</item>
/// <item>máy dùng chung (cloud) trước máy nội bộ của một thiết bị;</item>
/// <item>máy đánh dấu Mặc định (IsDefault) trước;</item>
/// <item>vai trò Phiếu bếp được gán sớm hơn trước;</item>
/// <item>SortOrder nhỏ hơn, cuối cùng theo Id (ổn định).</item>
/// </list>
/// </summary>
internal static class PosKitchenDefaultPrinter
{
    internal readonly record struct Candidate(
        Guid Id,
        PosPrinterConnectionType ConnectionType,
        bool IsDeviceLocal,
        bool IsDefault,
        PosPrinterHealthStatus Health,
        DateTime RouteCreatedAt,
        int SortOrder);

    public static int PortRank(PosPrinterConnectionType t) => t switch
    {
        PosPrinterConnectionType.Usb => 0,
        PosPrinterConnectionType.Lan => 1,
        PosPrinterConnectionType.Bluetooth => 2,
        _ => 3,
    };

    public static bool IsBroken(PosPrinterHealthStatus h) =>
        h is PosPrinterHealthStatus.Error or PosPrinterHealthStatus.Offline;

    /// <summary>Xếp ứng viên theo quy tắc trên; phần tử đầu là máy bếp mặc định.</summary>
    /// <param name="considerHealth">true khi gửi lệnh in (né máy đang hỏng), false cho trạm KDS.</param>
    public static List<T> Order<T>(IEnumerable<T> items, Func<T, Candidate> key, bool considerHealth) =>
        items.Select(x => (x, c: key(x)))
            .OrderBy(t => considerHealth && IsBroken(t.c.Health) ? 1 : 0)
            .ThenBy(t => PortRank(t.c.ConnectionType))
            .ThenBy(t => t.c.IsDeviceLocal ? 1 : 0)
            .ThenByDescending(t => t.c.IsDefault)
            .ThenBy(t => t.c.RouteCreatedAt)
            .ThenBy(t => t.c.SortOrder)
            .ThenBy(t => t.c.Id)
            .Select(t => t.x)
            .ToList();
}
