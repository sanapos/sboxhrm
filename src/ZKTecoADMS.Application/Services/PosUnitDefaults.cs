using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Services;

/// <summary>
/// Đơn vị của hàng mới khi không ai ghi đơn vị. Quán ăn bán theo phần: trước đây ngành nào cũng «Cái» nên cả thực đơn thành
/// «Cái» mà chủ quán không để ý. Khớp posDefaultUnitName ở hai app.
/// </summary>
public static class PosUnitDefaults
{
    public static string For(PosSellProfile? profile, PosProductType type) =>
        profile == PosSellProfile.Restaurant && type != PosProductType.Material ? "Phần" : "Cái";
}
