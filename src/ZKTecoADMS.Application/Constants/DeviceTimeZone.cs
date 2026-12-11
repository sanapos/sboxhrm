using System.Globalization;

namespace ZKTecoADMS.Application.Constants;

/// <summary>
/// Múi giờ của máy chấm công. Máy ZKTeco lấy giờ từ server trong lúc bắt tay
/// (<c>SyncTime=1</c> + <c>GET /iclock/cdata?SN=…&amp;type=time</c>), nên giờ server gửi xuống
/// PHẢI đúng múi giờ nơi đặt máy — mặc định Việt Nam, máy đặt ở nước ngoài thì đổi riêng từng máy.
/// </summary>
/// <remarks>
/// Lưu bằng PHÚT lệch so với UTC để đỡ được cả múi lẻ (Ấn Độ +5:30, Nepal +5:45),
/// không chỉ múi nguyên giờ.
/// <para>
/// QUAN TRỌNG: container API chạy giờ UTC (Dockerfile và docker-compose không đặt <c>TZ</c>),
/// nên tuyệt đối KHÔNG dùng <see cref="DateTime.Now"/> cho giờ gửi xuống máy — phải cộng
/// độ lệch vào <see cref="DateTime.UtcNow"/> như <see cref="NowFor"/> bên dưới.
/// </para>
/// </remarks>
public static class DeviceTimeZone
{
    /// <summary>Việt Nam, UTC+07:00 — mặc định của mọi máy chưa đặt múi giờ riêng.</summary>
    public const int VietnamMinutes = 7 * 60;

    /// <summary>UTC−12:00 (Baker Island) — biên dưới của múi giờ thật trên thế giới.</summary>
    public const int MinMinutes = -12 * 60;

    /// <summary>UTC+14:00 (Kiritimati) — biên trên của múi giờ thật trên thế giới.</summary>
    public const int MaxMinutes = 14 * 60;

    /// <summary>Múi giờ chỉ lệch theo bước 15 phút (Nepal +5:45 là múi lẻ nhất đang dùng).</summary>
    public const int StepMinutes = 15;

    /// <summary>Độ lệch hợp lệ: trong khoảng −12:00…+14:00 và chia hết cho 15 phút.</summary>
    public static bool IsValid(int minutes) =>
        minutes >= MinMinutes && minutes <= MaxMinutes && minutes % StepMinutes == 0;

    /// <summary>Độ lệch dùng thật: null hoặc giá trị rác → quay về giờ Việt Nam.</summary>
    public static int Normalize(int? minutes) =>
        minutes.HasValue && IsValid(minutes.Value) ? minutes.Value : VietnamMinutes;

    /// <summary>Giờ hiện tại ở nơi đặt máy. Tính từ UtcNow nên không phụ thuộc đồng hồ container.</summary>
    public static DateTime NowFor(int? minutes) => DateTime.UtcNow.AddMinutes(Normalize(minutes));

    /// <summary>Hậu tố múi giờ dạng ISO: <c>+07:00</c>, <c>-05:00</c>, <c>+05:45</c>.</summary>
    public static string OffsetSuffix(int? minutes)
    {
        var total = Normalize(minutes);
        var sign = total < 0 ? '-' : '+';
        var abs = Math.Abs(total);
        return string.Format(CultureInfo.InvariantCulture, "{0}{1:00}:{2:00}", sign, abs / 60, abs % 60);
    }

    /// <summary>
    /// Chuỗi giờ trả cho máy khi máy hỏi <c>?type=time</c>, ví dụ <c>2026-12-10T10:30:00+07:00</c>.
    /// </summary>
    public static string FormatDeviceTime(int? minutes) =>
        NowFor(minutes).ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture)
        + OffsetSuffix(minutes);

    /// <summary>
    /// Giá trị cho dòng <c>TimeZone=</c> trong cấu hình bắt tay. Firmware ZKTeco đọc dòng này
    /// dạng SỐ NGUYÊN GIỜ, nên múi lẻ 30/45 phút bị làm tròn về giờ gần nhất ở đây; giờ thật
    /// của máy vẫn đúng tới phút vì nó đến từ <see cref="FormatDeviceTime"/>.
    /// </summary>
    public static string OptionValue(int? minutes) =>
        ((int)Math.Round(Normalize(minutes) / 60.0, MidpointRounding.AwayFromZero))
        .ToString(CultureInfo.InvariantCulture);

    /// <summary>
    /// Dòng <c>TimeZone=</c> gửi cho MỌI máy lúc bắt tay: luôn 7 (Việt Nam) — múi giờ thật của
    /// từng máy đi qua header <c>Date</c> (xem <see cref="DateHeaderShiftMinutes"/>).
    /// </summary>
    /// <remarks>
    /// Máy ZKTeco tự chỉnh đồng hồ ở MỖI lần hỏi server: lấy header <c>Date</c> (giờ GMT) cộng múi giờ
    /// của nó. Máy SenseFace 2A dùng múi cài trong menu máy (+7 khi bán ở Việt Nam), bỏ qua cả
    /// <c>TimeZone=</c> server gửi lẫn lệnh <c>SET OPTION DateTime</c> (đã thử thật 11/12/2026: đổi
    /// sang Pháp, khởi động lại máy, đồng hồ vẫn giờ Việt Nam). Giữ <c>TimeZone=7</c> cho mọi máy và
    /// lệch header <c>Date</c> theo múi của máy thì cả máy đọc <c>TimeZone=</c> lẫn máy theo menu
    /// đều ra cùng một giờ: GMT + (múi − 7) + 7 = giờ nơi đặt máy.
    /// </remarks>
    public static string HandshakeOptionValue => OptionValue(VietnamMinutes);

    /// <summary>
    /// Số phút cộng vào header <c>Date</c> trả cho máy: 0 với máy ở Việt Nam / chưa đặt riêng,
    /// ví dụ −360 với máy ở Pháp (UTC+01:00) để máy cộng 7 giờ của nó là ra giờ Pháp.
    /// Giả định múi giờ trong menu máy vẫn là Việt Nam — không đổi múi trong menu máy nữa.
    /// </summary>
    public static int DateHeaderShiftMinutes(int? minutes) => Normalize(minutes) - VietnamMinutes;

    /// <summary>Nhãn tiếng Việt để ghi log / hiện lên giao diện: <c>UTC+07:00</c>.</summary>
    public static string Label(int? minutes) => "UTC" + OffsetSuffix(minutes);

    /// <summary>
    /// Giờ đóng thành một số nguyên theo đúng cách PUSH SDK quy định cho
    /// <c>SET OPTION DateTime=</c>:
    /// <c>((năm-2000)*12*31 + (tháng-1)*31 + (ngày-1)) * 86400 + giờ*3600 + phút*60 + giây</c>.
    ///
    /// Tháng tính chẵn 31 ngày và năm chẵn 12*31 ngày — đây KHÔNG phải số giây thật từ mốc nào,
    /// nên đừng thay bằng Unix timestamp: firmware giải ngược đúng theo công thức này.
    /// </summary>
    public static long Encode(DateTime local) =>
        ((((long)local.Year - 2000) * 12 * 31) + ((local.Month - 1) * 31) + (local.Day - 1)) * 86400L
        + (local.Hour * 3600L) + (local.Minute * 60L) + local.Second;

    /// <summary>Giải ngược <see cref="Encode"/> — dùng để kiểm tra và đọc log.</summary>
    public static DateTime Decode(long encoded)
    {
        var days = encoded / 86400L;
        var rest = encoded % 86400L;
        var year = (int)(days / (12 * 31)) + 2000;
        var dayOfYearBlock = days % (12 * 31);
        var month = (int)(dayOfYearBlock / 31) + 1;
        var day = (int)(dayOfYearBlock % 31) + 1;
        return new DateTime(year, month, day, (int)(rest / 3600), (int)(rest % 3600 / 60), (int)(rest % 60));
    }

    /// <summary>Giờ hiện tại của máy, đã mã hóa, sẵn sàng ghép vào lệnh SET OPTION.</summary>
    public static long EncodedNowFor(int? minutes) => Encode(NowFor(minutes));
}
