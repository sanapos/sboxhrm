using System.Globalization;
using System.Text;
using Xunit;
using ZKTecoADMS.Application.Commands.IClock.HikEvent;

namespace ZKTecoADMS.Tests;

/// <summary>
/// Đọc gói tin máy chấm công Hikvision (MinMoe) đẩy về theo kiểu HTTP listening.
/// Gói tin mẫu dựng theo tài liệu ISAPI; mã sự kiện thật còn phải đối chiếu với máy thật.
/// </summary>
public class HikvisionEventParserTests
{
    private const string FaceEventJson = """
    {
      "ipAddress": "192.168.1.64",
      "portNo": 80,
      "protocol": "HTTP",
      "macAddress": "a4:14:37:00:11:22",
      "channelID": 1,
      "dateTime": "2026-11-21T09:12:33+07:00",
      "activePostCount": 1,
      "eventType": "AccessControllerEvent",
      "eventState": "active",
      "eventDescription": "Access Controller Event",
      "deviceID": "sbox-cua-truoc",
      "AccessControllerEvent": {
        "deviceName": "Access Control Terminal",
        "majorEventType": 5,
        "subEventType": 75,
        "cardReaderKind": 1,
        "cardReaderNo": 1,
        "verifyNo": 1,
        "employeeNoString": "1001",
        "serialNo": 2451,
        "userType": "normal",
        "currentVerifyMode": "face",
        "attendanceStatus": "checkIn",
        "mask": "no",
        "name": "Nguyen Van A",
        "picturesNumber": 1
      }
    }
    """;

    private static byte[] Json(string text) => Encoding.UTF8.GetBytes(text);

    [Fact]
    public void Doc_duoc_luot_cham_khuon_mat()
    {
        var result = HikvisionEventParser.Parse(Json(FaceEventJson), "application/json");

        Assert.Null(result.Error);
        Assert.Equal(1, result.EventCount);
        var punch = Assert.Single(result.Punches);

        Assert.Equal("1001", punch.Pin);
        Assert.Equal(new DateTime(2026, 11, 21, 9, 12, 33), punch.Time);
        Assert.Equal(DateTimeKind.Unspecified, punch.Time.Kind);
        Assert.Equal(0, punch.State);
        Assert.Equal(15, punch.VerifyMode); // 15 = khuôn mặt theo mã ZKTeco
        Assert.Equal("Nguyen Van A", punch.PersonName);
        Assert.Equal(5, punch.MajorEventType);
        Assert.Equal(75, punch.SubEventType);
        Assert.Equal("192.168.1.64", result.DeviceIp);
        Assert.Equal("sbox-cua-truoc", result.DeviceId);
    }

    [Fact]
    public void Doi_gio_may_gui_ve_gio_Viet_Nam()
    {
        // Máy đặt sai múi giờ (UTC) vẫn phải ra giờ VN, vì hệ thống lưu giờ VN dạng Unspecified.
        var json = FaceEventJson.Replace("2026-11-21T09:12:33+07:00", "2026-11-21T02:12:33+00:00");

        var punch = Assert.Single(HikvisionEventParser.Parse(Json(json), "application/json").Punches);

        Assert.Equal(new DateTime(2026, 11, 21, 9, 12, 33), punch.Time);
    }

    [Fact]
    public void Khong_co_mui_gio_thi_coi_la_gio_Viet_Nam()
    {
        var json = FaceEventJson.Replace("2026-11-21T09:12:33+07:00", "2026-11-21T09:12:33");

        var punch = Assert.Single(HikvisionEventParser.Parse(Json(json), "application/json").Punches);

        Assert.Equal(new DateTime(2026, 11, 21, 9, 12, 33), punch.Time);
    }

    [Fact]
    public void Cham_ra_thanh_state_1()
    {
        var json = FaceEventJson.Replace("\"attendanceStatus\": \"checkIn\"", "\"attendanceStatus\": \"checkOut\"");

        var punch = Assert.Single(HikvisionEventParser.Parse(Json(json), "application/json").Punches);

        Assert.Equal(1, punch.State);
    }

    [Fact]
    public void Che_do_xac_thuc_nhieu_lua_chon_thi_khong_doan()
    {
        var json = FaceEventJson.Replace("\"currentVerifyMode\": \"face\"",
            "\"currentVerifyMode\": \"cardOrFaceOrFp\"");

        var punch = Assert.Single(HikvisionEventParser.Parse(Json(json), "application/json").Punches);

        Assert.Equal(99, punch.VerifyMode); // không rõ, không được ghi bừa là khuôn mặt
    }

    [Fact]
    public void Nguoi_la_khong_tinh_la_luot_cham()
    {
        // MinMoe nhận không ra người thì không có mã nhân viên.
        var json = FaceEventJson.Replace("\"employeeNoString\": \"1001\"", "\"employeeNoString\": \"\"");

        var result = HikvisionEventParser.Parse(Json(json), "application/json");

        Assert.Null(result.Error);
        Assert.Empty(result.Punches);
        Assert.Contains(result.Skipped, s => s.Contains("không có mã nhân viên"));
    }

    [Fact]
    public void Ma_nhan_vien_toan_so_0_khong_tinh()
    {
        var json = FaceEventJson.Replace("\"employeeNoString\": \"1001\"", "\"employeeNoString\": \"0\"");

        Assert.Empty(HikvisionEventParser.Parse(Json(json), "application/json").Punches);
    }

    [Fact]
    public void Bao_dong_va_su_kien_khac_bi_bo()
    {
        // major 1 = báo động (mở cửa cưỡng bức…), không phải chấm công.
        var json = FaceEventJson.Replace("\"majorEventType\": 5", "\"majorEventType\": 1");

        var result = HikvisionEventParser.Parse(Json(json), "application/json");

        Assert.Empty(result.Punches);
        Assert.Contains(result.Skipped, s => s.Contains("không phải sự kiện chấm công"));
    }

    [Fact]
    public void Bo_duoc_ma_su_kien_theo_cau_hinh()
    {
        var rules = new HikPunchRules { SkipSubEventTypes = [75] };

        var result = HikvisionEventParser.Parse(Json(FaceEventJson), "application/json", rules);

        Assert.Empty(result.Punches);
        Assert.Contains(result.Skipped, s => s.Contains("danh sách bỏ"));
    }

    [Fact]
    public void Chi_nhan_ma_su_kien_trong_danh_sach()
    {
        var rules = new HikPunchRules { OnlySubEventTypes = [38] };

        var result = HikvisionEventParser.Parse(Json(FaceEventJson), "application/json", rules);

        Assert.Empty(result.Punches);
        Assert.Contains(result.Skipped, s => s.Contains("danh sách nhận"));
    }

    [Fact]
    public void Doc_duoc_multipart_kem_anh_chup()
    {
        // Hikvision gửi JSON ở phần đầu, ảnh JPEG ở các phần sau.
        const string boundary = "MIME_boundary";
        var head = Encoding.UTF8.GetBytes(
            $"--{boundary}\r\nContent-Disposition: form-data; name=\"event_log\"\r\n"
            + $"Content-Type: application/json\r\nContent-Length: {FaceEventJson.Length}\r\n\r\n"
            + FaceEventJson
            + $"\r\n--{boundary}\r\nContent-Disposition: form-data; name=\"Picture\"; filename=\"1.jpg\"\r\n"
            + "Content-Type: image/jpeg\r\n\r\n");
        var jpeg = new byte[] { 0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9 };
        var tail = Encoding.UTF8.GetBytes($"\r\n--{boundary}--\r\n");

        var body = head.Concat(jpeg).Concat(tail).ToArray();

        var result = HikvisionEventParser.Parse(body, $"multipart/form-data; boundary={boundary}");

        Assert.Null(result.Error);
        var punch = Assert.Single(result.Punches);
        Assert.Equal("1001", punch.Pin);
    }

    [Fact]
    public void May_gui_XML_thi_bao_ro_de_doi_cau_hinh()
    {
        var body = Json("<EventNotificationAlert><eventType>AccessControllerEvent</eventType></EventNotificationAlert>");

        var result = HikvisionEventParser.Parse(body, "application/xml");

        Assert.NotNull(result.Error);
        Assert.Contains("XML", result.Error);
    }

    [Fact]
    public void Than_rong_bao_loi()
    {
        var result = HikvisionEventParser.Parse([], "application/json");

        Assert.NotNull(result.Error);
        Assert.Empty(result.Punches);
    }

    [Fact]
    public void Doc_duoc_nhieu_su_kien_trong_mot_goi()
    {
        var second = FaceEventJson
            .Replace("\"employeeNoString\": \"1001\"", "\"employeeNoString\": \"1002\"")
            .Replace("2026-11-21T09:12:33+07:00", "2026-11-21T09:13:01+07:00");
        var body = Json($"[{FaceEventJson},{second}]");

        var result = HikvisionEventParser.Parse(body, "application/json");

        Assert.Equal(2, result.EventCount);
        Assert.Equal(["1001", "1002"], result.Punches.Select(p => p.Pin));
    }

    [Fact]
    public void Than_ATTLOG_dung_dinh_dang_ZKTeco()
    {
        var punches = HikvisionEventParser.Parse(Json(FaceEventJson), "application/json").Punches;

        var body = HikvisionEventParser.BuildAttlogBody(punches);

        // PostAttendancesStrategy cần ít nhất 4 trường cách nhau bằng Tab và giờ đúng yyyy-MM-dd HH:mm:ss.
        var fields = body.Split('\t');
        Assert.Equal(5, fields.Length);
        Assert.Equal("1001", fields[0]);
        Assert.True(DateTime.TryParseExact(fields[1], "yyyy-MM-dd HH:mm:ss",
            CultureInfo.InvariantCulture, DateTimeStyles.None, out var parsed));
        Assert.Equal(new DateTime(2026, 11, 21, 9, 12, 33), parsed);
        Assert.Equal("0", fields[2]);
        Assert.Equal("15", fields[3]);
    }

    [Fact]
    public void Nhieu_luot_cham_tach_dong()
    {
        var punches = new List<HikPunch>
        {
            new("1001", new DateTime(2026, 11, 21, 8, 0, 0), 0, 15, null, 5, 75),
            new("1002", new DateTime(2026, 11, 21, 8, 1, 0), 1, 1, null, 5, 75)
        };

        var lines = HikvisionEventParser.BuildAttlogBody(punches).Split('\n');

        Assert.Equal(2, lines.Length);
        Assert.StartsWith("1001\t2026-11-21 08:00:00\t0\t15", lines[0]);
        Assert.StartsWith("1002\t2026-11-21 08:01:00\t1\t1", lines[1]);
    }
}
