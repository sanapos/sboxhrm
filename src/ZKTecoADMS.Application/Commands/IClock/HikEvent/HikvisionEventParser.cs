using System.Globalization;
using System.Text;
using System.Text.Json;

namespace ZKTecoADMS.Application.Commands.IClock.HikEvent;

/// <summary>Một lượt chấm đọc được từ sự kiện Hikvision.</summary>
public sealed record HikPunch(
    string Pin,
    DateTime Time,
    int State,
    int VerifyMode,
    string? PersonName,
    int MajorEventType,
    int SubEventType);

/// <summary>
/// Luật nhận sự kiện. Mã sự kiện (major/sub) khác nhau theo model và firmware, nên để cấu hình được:
/// chạy thật rồi xem log <c>[HIK EVENT]</c> mới chốt danh sách.
/// </summary>
public sealed record HikPunchRules
{
    /// <summary>Chỉ nhận các <c>majorEventType</c> này. Mặc định 5 (Event). Sự kiện không ghi major thì luôn nhận.</summary>
    public int[] MajorEventTypes { get; init; } = [5];

    /// <summary>Nếu đặt, CHỈ nhận các <c>subEventType</c> này. Rỗng = nhận tất cả.</summary>
    public int[] OnlySubEventTypes { get; init; } = [];

    /// <summary>Bỏ các <c>subEventType</c> này (ví dụ sự kiện từ chối vẫn kèm mã nhân viên).</summary>
    public int[] SkipSubEventTypes { get; init; } = [];

    public static readonly HikPunchRules Default = new();
}

public sealed record HikEventParseResult
{
    public List<HikPunch> Punches { get; init; } = [];

    /// <summary>Tổng số sự kiện đọc được trong gói tin (kể cả sự kiện bị bỏ).</summary>
    public int EventCount { get; init; }

    /// <summary>Lý do từng sự kiện bị bỏ — để dò cấu hình máy khi chưa ra lượt chấm nào.</summary>
    public List<string> Skipped { get; init; } = [];

    public string? DeviceIp { get; init; }
    public string? DeviceId { get; init; }

    /// <summary>Khác null = không đọc được gói tin (không phải «đọc được nhưng không có lượt chấm»).</summary>
    public string? Error { get; init; }
}

/// <summary>
/// Đọc sự kiện máy chấm công Hikvision gửi theo kiểu HTTP listening (ISAPI
/// <c>/ISAPI/Event/notification/httpHosts</c>) và chuyển thành lượt chấm.
/// Thuần hàm, không phụ thuộc hạ tầng — kiểm thử bằng gói tin mẫu.
/// </summary>
public static class HikvisionEventParser
{
    /// <summary>Máy chấm công Việt Nam chạy giờ +07:00; hệ thống lưu giờ VN dạng Unspecified như máy ZKTeco.</summary>
    private static readonly TimeSpan VietnamOffset = TimeSpan.FromHours(7);

    /// <summary>Phần JSON của Hikvision chỉ cỡ vài KB và nằm đầu gói tin; phần sau là ảnh JPEG.</summary>
    private const int MaxTextScanBytes = 256 * 1024;

    private const string AttlogDateTimeFormat = "yyyy-MM-dd HH:mm:ss";

    public static HikEventParseResult Parse(
        byte[] body,
        string? contentType,
        HikPunchRules? rules = null,
        DateTime? nowVietnam = null)
    {
        rules ??= HikPunchRules.Default;

        var (json, extractError) = ExtractJson(body, contentType);
        if (json is null)
            return new HikEventParseResult { Error = extractError };

        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(json);
        }
        catch (JsonException ex)
        {
            return new HikEventParseResult { Error = $"JSON không đọc được: {ex.Message}" };
        }

        using (doc)
        {
            var events = new List<JsonElement>();
            CollectEvents(doc.RootElement, events);
            if (events.Count == 0)
                return new HikEventParseResult { Error = "Không thấy sự kiện nào trong gói tin" };

            var punches = new List<HikPunch>();
            var skipped = new List<string>();
            string? deviceIp = null;
            string? deviceId = null;

            foreach (var ev in events)
            {
                deviceIp ??= GetString(ev, "ipAddress");
                deviceId ??= GetString(ev, "deviceID") ?? GetString(ev, "deviceId");

                var ace = GetObject(ev, "AccessControllerEvent");
                var major = GetInt(ace, "majorEventType") ?? GetInt(ev, "majorEventType");
                var minor = GetInt(ace, "subEventType") ?? GetInt(ev, "subEventType") ?? 0;

                if (major.HasValue && rules.MajorEventTypes.Length > 0
                    && !rules.MajorEventTypes.Contains(major.Value))
                {
                    skipped.Add($"major={major} minor={minor}: không phải sự kiện chấm công");
                    continue;
                }

                if (rules.SkipSubEventTypes.Contains(minor))
                {
                    skipped.Add($"major={major} minor={minor}: nằm trong danh sách bỏ");
                    continue;
                }

                if (rules.OnlySubEventTypes.Length > 0 && !rules.OnlySubEventTypes.Contains(minor))
                {
                    skipped.Add($"major={major} minor={minor}: không nằm trong danh sách nhận");
                    continue;
                }

                var pin = ReadPin(ace, ev);
                if (string.IsNullOrEmpty(pin))
                {
                    // Người lạ, mở cửa bằng nút, báo động, nhịp tim của máy… đều không có mã nhân viên.
                    skipped.Add($"major={major} minor={minor}: không có mã nhân viên");
                    continue;
                }

                var time = ReadTime(ace, ev, nowVietnam);
                var state = ReadState(ace, ev);
                var verify = ReadVerifyMode(ace, ev);
                var name = GetString(ace, "name") ?? GetString(ace, "employeeName");

                punches.Add(new HikPunch(pin, time, state, verify, name, major ?? 0, minor));
            }

            return new HikEventParseResult
            {
                Punches = punches,
                EventCount = events.Count,
                Skipped = skipped,
                DeviceIp = deviceIp,
                DeviceId = deviceId
            };
        }
    }

    /// <summary>
    /// Dựng lại thân ATTLOG đúng định dạng ZKTeco để chạy chung đường xử lý đang có
    /// (<c>PostAttendancesStrategy</c>): <c>PIN\tyyyy-MM-dd HH:mm:ss\tstate\tverify\tworkcode</c>.
    /// </summary>
    public static string BuildAttlogBody(IEnumerable<HikPunch> punches)
    {
        var lines = punches.Select(p => string.Join('\t',
            p.Pin,
            p.Time.ToString(AttlogDateTimeFormat, CultureInfo.InvariantCulture),
            p.State.ToString(CultureInfo.InvariantCulture),
            p.VerifyMode.ToString(CultureInfo.InvariantCulture),
            "0"));
        return string.Join("\n", lines);
    }

    /// <summary>
    /// Lấy phần JSON ra khỏi gói tin. Hikvision gửi hoặc JSON thuần, hoặc multipart
    /// (phần đầu là JSON sự kiện, các phần sau là ảnh chụp lúc chấm).
    /// </summary>
    public static (string? Json, string? Error) ExtractJson(byte[] body, string? contentType)
    {
        if (body is null || body.Length == 0)
            return (null, "Thân yêu cầu rỗng");

        var head = Encoding.UTF8.GetString(body, 0, Math.Min(body.Length, MaxTextScanBytes));
        var ct = contentType ?? string.Empty;

        if (ct.Contains("multipart", StringComparison.OrdinalIgnoreCase))
        {
            var boundary = ReadBoundary(ct);
            string[] parts = boundary is null
                ? [head]
                : head.Split("--" + boundary, StringSplitOptions.None);

            foreach (var part in parts)
            {
                var json = FirstJsonObject(part);
                if (json is not null)
                    return (json, null);
            }

            return (null, "Multipart nhưng không có phần nào là JSON");
        }

        var direct = FirstJsonObject(head);
        if (direct is not null)
            return (direct, null);

        if (head.TrimStart().StartsWith('<'))
            return (null, "Máy đang gửi XML — đặt lại định dạng sự kiện sang JSON trên máy");

        return (null, "Thân yêu cầu không phải JSON");
    }

    private static string? ReadBoundary(string contentType)
    {
        var i = contentType.IndexOf("boundary=", StringComparison.OrdinalIgnoreCase);
        if (i < 0) return null;

        var value = contentType[(i + "boundary=".Length)..].Trim();
        var semi = value.IndexOf(';');
        if (semi >= 0) value = value[..semi];
        value = value.Trim().Trim('"');
        return string.IsNullOrEmpty(value) ? null : value;
    }

    /// <summary>
    /// Cắt giá trị JSON đầu tiên (object hoặc mảng) trong đoạn văn bản — bỏ phần đầu multipart và phần
    /// nhị phân phía sau. Dấu mở không đóng đúng (gặp trong dòng tiêu đề) thì thử dấu kế tiếp.
    /// </summary>
    private static string? FirstJsonObject(string text)
    {
        for (var from = 0; from < text.Length; from++)
        {
            var start = text.IndexOfAny(['{', '['], from);
            if (start < 0) return null;

            var value = ReadBalanced(text, start);
            if (value is not null) return value;

            from = start;
        }

        return null;
    }

    private static string? ReadBalanced(string text, int start)
    {
        var depth = 0;
        var inString = false;
        var escaped = false;

        for (var i = start; i < text.Length; i++)
        {
            var c = text[i];

            if (inString)
            {
                if (escaped) escaped = false;
                else if (c == '\\') escaped = true;
                else if (c == '"') inString = false;
                continue;
            }

            switch (c)
            {
                case '"':
                    inString = true;
                    break;
                case '{':
                case '[':
                    depth++;
                    break;
                case '}':
                case ']':
                    depth--;
                    if (depth == 0)
                        return text[start..(i + 1)];
                    if (depth < 0)
                        return null;
                    break;
            }
        }

        return null;
    }

    private static void CollectEvents(JsonElement element, List<JsonElement> into)
    {
        switch (element.ValueKind)
        {
            case JsonValueKind.Array:
                foreach (var item in element.EnumerateArray())
                    CollectEvents(item, into);
                return;

            case JsonValueKind.Object:
                // Một số firmware gói nhiều sự kiện trong một mảng.
                foreach (var listName in new[] { "eventList", "events", "EventList" })
                {
                    if (element.TryGetProperty(listName, out var list) && list.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var item in list.EnumerateArray())
                            CollectEvents(item, into);
                        return;
                    }
                }

                into.Add(element);
                return;
        }
    }

    private static string? ReadPin(JsonElement? ace, JsonElement ev)
    {
        var pin = GetString(ace, "employeeNoString")
                  ?? GetString(ace, "employeeNo")
                  ?? GetString(ace, "cardNo")
                  ?? GetString(ev, "employeeNoString")
                  ?? GetString(ev, "employeeNo");

        pin = pin?.Trim();
        if (string.IsNullOrEmpty(pin)) return null;

        // Mã 0 / rỗng = không xác định được người, không phải lượt chấm.
        if (pin.All(c => c == '0')) return null;

        return pin;
    }

    private static DateTime ReadTime(JsonElement? ace, JsonElement ev, DateTime? nowVietnam)
    {
        var raw = GetString(ev, "dateTime")
                  ?? GetString(ace, "time")
                  ?? GetString(ace, "dateTime")
                  ?? GetString(ev, "time");

        if (!string.IsNullOrWhiteSpace(raw))
        {
            if (DateTimeOffset.TryParse(raw, CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out var offset))
            {
                // Máy có thể gửi kèm múi giờ của nó — quy về giờ VN rồi bỏ múi giờ, giống dữ liệu máy ZKTeco.
                return DateTime.SpecifyKind(offset.ToOffset(VietnamOffset).DateTime, DateTimeKind.Unspecified);
            }

            if (DateTime.TryParse(raw, CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out var local))
            {
                return DateTime.SpecifyKind(local, DateTimeKind.Unspecified);
            }
        }

        return nowVietnam ?? DateTime.UtcNow.Add(VietnamOffset);
    }

    /// <summary>0 = vào, 1 = ra (như ZKTeco). Máy không bật chế độ chấm công thì không có trường này.</summary>
    private static int ReadState(JsonElement? ace, JsonElement ev)
    {
        var status = (GetString(ace, "attendanceStatus") ?? GetString(ev, "attendanceStatus"))?.Trim();
        if (string.IsNullOrEmpty(status)) return 0;

        return status.Contains("out", StringComparison.OrdinalIgnoreCase) ? 1 : 0;
    }

    /// <summary>Quy về mã verify của ZKTeco: 0 mật khẩu, 1 vân tay, 2 thẻ, 15 khuôn mặt, khác = không rõ.</summary>
    private static int ReadVerifyMode(JsonElement? ace, JsonElement ev)
    {
        const int unknown = 99;
        var mode = (GetString(ace, "currentVerifyMode") ?? GetString(ev, "currentVerifyMode"))?.Trim();
        if (string.IsNullOrEmpty(mode)) return unknown;

        // «cardOrFaceOrFp», «cardAndPw»… là chế độ máy cho phép, không phải cách đã dùng → không đoán.
        if (mode.Contains("Or", StringComparison.OrdinalIgnoreCase)
            || mode.Contains("And", StringComparison.OrdinalIgnoreCase))
            return unknown;

        if (mode.Contains("face", StringComparison.OrdinalIgnoreCase)) return 15;
        if (mode.Contains("fp", StringComparison.OrdinalIgnoreCase)
            || mode.Contains("finger", StringComparison.OrdinalIgnoreCase)) return 1;
        if (mode.Contains("card", StringComparison.OrdinalIgnoreCase)) return 2;
        if (mode.Contains("pw", StringComparison.OrdinalIgnoreCase)
            || mode.Contains("password", StringComparison.OrdinalIgnoreCase)) return 0;

        return unknown;
    }

    private static JsonElement? GetObject(JsonElement element, string name)
    {
        if (element.ValueKind == JsonValueKind.Object
            && element.TryGetProperty(name, out var value)
            && value.ValueKind == JsonValueKind.Object)
            return value;
        return null;
    }

    private static string? GetString(JsonElement? element, string name)
    {
        if (element is not { ValueKind: JsonValueKind.Object } obj) return null;
        if (!obj.TryGetProperty(name, out var value)) return null;

        return value.ValueKind switch
        {
            JsonValueKind.String => value.GetString(),
            JsonValueKind.Number => value.ToString(),
            _ => null
        };
    }

    private static int? GetInt(JsonElement? element, string name)
    {
        if (element is not { ValueKind: JsonValueKind.Object } obj) return null;
        if (!obj.TryGetProperty(name, out var value)) return null;

        return value.ValueKind switch
        {
            JsonValueKind.Number when value.TryGetInt32(out var n) => n,
            JsonValueKind.String when int.TryParse(value.GetString(), out var n) => n,
            _ => null
        };
    }
}
