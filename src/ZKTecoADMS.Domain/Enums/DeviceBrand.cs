namespace ZKTecoADMS.Domain.Enums;

/// <summary>
/// Hãng máy chấm công — quyết định đường dữ liệu chấm công đi vào hệ thống.
/// </summary>
public enum DeviceBrand
{
    /// <summary>
    /// ZKTeco và các hãng dựng trên bo ZKTeco (Ronald Jack, Wise Eye, MitaPro…):
    /// máy tự gọi ra <c>/iclock/cdata</c> theo giao thức PUSH/ADMS. Mặc định cho toàn bộ máy cũ.
    /// </summary>
    ZKTeco = 0,

    /// <summary>
    /// Hikvision (MinMoe DS-K1T34x, DS-K1A8xx…): máy đẩy sự kiện ISAPI (HTTP listening)
    /// vào <c>/hik/event/{token}</c>. Không nói được giao thức PUSH của ZKTeco.
    /// </summary>
    Hikvision = 1
}
