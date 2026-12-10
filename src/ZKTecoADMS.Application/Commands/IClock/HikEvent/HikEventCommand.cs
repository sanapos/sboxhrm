using ZKTecoADMS.Application.CQRS;

namespace ZKTecoADMS.Application.Commands.IClock.HikEvent;

/// <summary>
/// Máy chấm công Hikvision đẩy một gói sự kiện vào <c>POST /hik/event/{token}</c>.
/// Khác máy ZKTeco (định danh bằng <c>?SN=</c>), máy Hikvision định danh bằng token trong đường dẫn.
/// </summary>
/// <param name="Token">Khóa trong URL — tra ra thiết bị.</param>
/// <param name="ContentType">Kiểu nội dung: JSON thuần hoặc multipart (JSON + ảnh chụp).</param>
/// <param name="Body">Thân yêu cầu dạng byte (multipart có phần nhị phân nên không đọc thành chuỗi).</param>
/// <param name="RemoteIp">IP gọi tới — chỉ để ghi log.</param>
public record HikEventCommand(string Token, string? ContentType, byte[] Body, string? RemoteIp)
    : ICommand<HikEventResponse>;

/// <summary>Kết quả xử lý một gói sự kiện Hikvision.</summary>
/// <param name="DeviceFound">False = token không khớp thiết bị nào (controller trả 404).</param>
/// <param name="Punches">Số lượt chấm đã đẩy vào đường xử lý chấm công.</param>
/// <param name="Events">Số sự kiện đọc được trong gói tin.</param>
/// <param name="Message">Mô tả ngắn để ghi log và trả về khi thử bằng curl.</param>
public record HikEventResponse(bool DeviceFound, int Punches, int Events, string Message)
{
    public static HikEventResponse NotFound() => new(false, 0, 0, "Token không hợp lệ");
}
