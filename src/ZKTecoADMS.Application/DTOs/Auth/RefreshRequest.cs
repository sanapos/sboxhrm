namespace ZKTecoADMS.Application.DTOs.Auth;

public class RefreshRequest
{
    public string RefreshToken { get; set; }

    /// <summary>Mã thiết bị truy cập — thiết bị đã bị gỡ trong «Thiết bị truy cập» phải đăng nhập lại.</summary>
    public string? DeviceKey { get; set; }

    /// <summary>
    /// App vừa chuyển sang khóa máy chung (một máy nhiều app SBOX): khóa cũ của nó / app anh em — máy chủ gộp về
    /// <see cref="DeviceKey"/> ngay khi làm mới phiên, không phải chờ đăng nhập lại.
    /// </summary>
    public List<string>? AliasKeys { get; set; }

    public string? ClientPlatform { get; set; }

    public string? DeviceName { get; set; }

}
