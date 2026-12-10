using System.Security.Cryptography;

namespace ZKTecoADMS.Application.Commands.IClock.HikEvent;

/// <summary>
/// Sinh khóa cho URL máy Hikvision đẩy sự kiện. Đường này tự chọn được nên dùng token riêng từng máy,
/// thay vì chỉ định danh bằng sê-ri như <c>/iclock</c> của ZKTeco.
/// </summary>
public static class HikEventToken
{
    /// <summary>Tiền tố mã nội bộ khi người dùng không biết sê-ri máy Hikvision.</summary>
    public const string SerialPrefix = "HIK-";

    /// <summary>32 ký tự hex = 128 bit, không dò được, vẫn gõ / dán được vào máy.</summary>
    public static string New() =>
        Convert.ToHexString(RandomNumberGenerator.GetBytes(16)).ToLowerInvariant();

    /// <summary>Mã nội bộ cho máy chưa biết sê-ri — vẫn phải có vì sê-ri là khóa tra thiết bị.</summary>
    public static string NewSerialNumber() =>
        SerialPrefix + Convert.ToHexString(RandomNumberGenerator.GetBytes(5)).ToUpperInvariant();

    public static string PathFor(string token) => $"/hik/event/{token}";
}
