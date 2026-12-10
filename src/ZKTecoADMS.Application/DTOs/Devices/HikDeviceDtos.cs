namespace ZKTecoADMS.Application.DTOs.Devices;

/// <summary>
/// Khai máy chấm công Hikvision. Khác máy ZKTeco, sê-ri không bắt buộc: máy Hikvision không định danh
/// bằng sê-ri khi đẩy sự kiện mà bằng token trong URL, nên để trống thì hệ thống tự sinh mã nội bộ.
/// </summary>
public record AddHikDeviceRequest(
    string DeviceName,
    string? SerialNumber,
    string? Location,
    string? Description);

/// <summary>
/// Thông tin cấu hình vào máy Hikvision (mục <c>Network → Advanced → HTTP Listening</c>).
/// Chứa token nên chỉ trả cho người quản lý cửa hàng, không đưa vào danh sách thiết bị chung.
/// </summary>
public class HikDeviceConnectionDto
{
    public Guid Id { get; set; }
    public string SerialNumber { get; set; } = string.Empty;
    public string DeviceName { get; set; } = string.Empty;

    /// <summary>Khóa bí mật — ai có là gửi được lượt chấm cho máy này.</summary>
    public string EventToken { get; set; } = string.Empty;

    /// <summary>Đường dẫn tương đối, ví dụ <c>/hik/event/ab12…</c>.</summary>
    public string EventPath { get; set; } = string.Empty;

    /// <summary>URL đầy đủ để dán vào máy — do API dựng theo tên miền đang gọi.</summary>
    public string? EventUrl { get; set; }

    public bool LinkedToStore { get; set; }
    public DateTime? LastOnline { get; set; }
}
