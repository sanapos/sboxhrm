using System.Text.Json;
using System.Text.Json.Serialization;

namespace SboxPrintAgent;

public sealed class AppSettings
{
    public const string DefaultApiBaseUrl = BuildServer.DefaultApiBaseUrl;
    static readonly object SaveLock = new();

    public string ApiBaseUrl { get; set; } = DefaultApiBaseUrl;
    public string StoreCode { get; set; } = "";
    public string Username { get; set; } = "";
    [JsonIgnore]
    public string Password { get; set; } = "";
    /// <summary>Giá trị ghi ra settings.json: đã mã hóa. Tệp bản cũ (chữ thường) vẫn đọc được.</summary>
    [JsonPropertyName("Password")]
    public string StoredPassword
    {
        get => LocalSecret.Wrap(Password);
        set => Password = LocalSecret.Unwrap(value);
    }
    public Guid StoreId { get; set; }
    public Guid AgentId { get; set; }
    public string DeviceId { get; set; } = "";
    public string AgentName { get; set; } = Environment.MachineName;
    public string SubnetPrefix { get; set; } = "";
    public bool AutoStartAgent { get; set; }
    /// <summary>Tự mở app khi khởi động Windows.</summary>
    public bool RunAtWindowsStartup { get; set; }
    public bool RememberPassword { get; set; } = true;
    public List<string> AssignedPrinterIds { get; set; } = new();
    /// <summary>Máy in đã gắn từ chính PC này (không lấy hết máy trên server).</summary>
    public List<string> LocalPrinterIds { get; set; } = new();
    /// <summary>Máy đã gỡ khỏi PC — không tự hiện lại dù USB/LAN vẫn thấy.</summary>
    public List<string> DetachedPrinterIds { get; set; } = new();
    public List<string> SettledJobIds { get; set; } = new();
    /// <summary>
    /// Khóa cổng in thẳng 127.0.0.1 (trình duyệt cùng máy phải gửi kèm). Tạo một lần, gửi lên máy chủ
    /// cùng heartbeat; máy chủ chỉ trả cho tài khoản cùng cửa hàng.
    /// </summary>
    public string LocalKey { get; set; } = "";
    /// <summary>Bản mới người dùng đã bấm «Để sau» — không hỏi lại cho bản này.</summary>
    public int SkippedUpdateVersionCode { get; set; }

    /// <summary>
    /// Thư mục dữ liệu của Agent (chứa settings.json và các tệp trạng thái khác).
    /// SBOX_AGENT_DATA_DIR (chỉ để thử) đổi chỗ khác, khỏi ghi đè Agent thật trên máy.
    /// </summary>
    public static string DataDirectory =>
        Environment.GetEnvironmentVariable("SBOX_AGENT_DATA_DIR") is { Length: > 0 } dir
            ? dir
            : System.IO.Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                BuildServer.DataFolderName);

    static string Path => System.IO.Path.Combine(DataDirectory, "settings.json");

    /// <summary>Cấu hình của bản HRM (thư mục cũ) — bản POS chỉ nhận lại nếu đã trỏ sboxpos.com.</summary>
    static string LegacyHrmPath =>
        System.IO.Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "SboxPrintAgent",
            "settings.json");

    public string EnsureDeviceId()
    {
        if (string.IsNullOrWhiteSpace(DeviceId))
        {
            DeviceId = "win-" + Guid.NewGuid().ToString("N")[..16];
            Save();
        }
        return DeviceId;
    }

    public List<Guid> AssignedGuids()
    {
        var list = new List<Guid>();
        foreach (var s in AssignedPrinterIds)
            if (Guid.TryParse(s, out var g)) list.Add(g);
        return list;
    }

    public HashSet<Guid> LocalPrinterGuidSet()
    {
        var set = new HashSet<Guid>();
        foreach (var s in LocalPrinterIds)
            if (Guid.TryParse(s, out var g)) set.Add(g);
        return set;
    }

    public HashSet<Guid> DetachedPrinterGuidSet()
    {
        var set = new HashSet<Guid>();
        foreach (var s in DetachedPrinterIds)
            if (Guid.TryParse(s, out var g)) set.Add(g);
        return set;
    }

    public bool IsDetached(Guid id) =>
        DetachedPrinterIds.Any(x => string.Equals(x, id.ToString("D"), StringComparison.OrdinalIgnoreCase));

    public void RememberLocalPrinter(Guid id)
    {
        var key = id.ToString("D");
        // Khóa chung với Save(): lệnh in chạy song song ghi cấu hình đúng lúc này sẽ gặp danh sách đang đổi.
        lock (SaveLock)
        {
            DetachedPrinterIds.RemoveAll(x => string.Equals(x, key, StringComparison.OrdinalIgnoreCase));
            if (!LocalPrinterIds.Contains(key, StringComparer.OrdinalIgnoreCase))
                LocalPrinterIds.Add(key);
            if (!AssignedPrinterIds.Contains(key, StringComparer.OrdinalIgnoreCase))
                AssignedPrinterIds.Add(key);
            Save();
        }
    }

    public void ForgetLocalPrinter(Guid id)
    {
        var key = id.ToString("D");
        lock (SaveLock)
        {
            LocalPrinterIds.RemoveAll(x => string.Equals(x, key, StringComparison.OrdinalIgnoreCase));
            AssignedPrinterIds.RemoveAll(x => string.Equals(x, key, StringComparison.OrdinalIgnoreCase));
            if (!DetachedPrinterIds.Contains(key, StringComparer.OrdinalIgnoreCase))
                DetachedPrinterIds.Add(key);
            Save();
        }
    }

    public static AppSettings Load()
    {
        try
        {
            var p = Path;
            if (!File.Exists(p) && BuildServer.IsPos && File.Exists(LegacyHrmPath))
            {
                var legacy = JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(LegacyHrmPath));
                if (legacy != null && legacy.ApiBaseUrl.Contains("sboxpos.com", StringComparison.OrdinalIgnoreCase))
                {
                    legacy.Save();
                    return legacy;
                }
            }
            if (!File.Exists(p)) return new AppSettings();
            var json = File.ReadAllText(p);
            var s = JsonSerializer.Deserialize<AppSettings>(json) ?? new AppSettings();
            // Migrate URL cũ → máy chủ mặc định của bản build
            if (string.IsNullOrWhiteSpace(s.ApiBaseUrl) ||
                s.ApiBaseUrl.Contains("api.sbox.vn", StringComparison.OrdinalIgnoreCase) ||
                s.ApiBaseUrl.Equals("https://api.sboxhrm.com", StringComparison.OrdinalIgnoreCase))
            {
                s.ApiBaseUrl = DefaultApiBaseUrl;
            }
            // Tệp bản cũ còn mật khẩu chữ thường → ghi lại dạng mã hóa ngay.
            if (s.Password.Length > 0 && !json.Contains(LocalSecret.Prefix, StringComparison.Ordinal)) s.Save();
            return s;
        }
        catch
        {
            return new AppSettings();
        }
    }

    /// <summary>
    /// Ghi cấu hình. Nhiều luồng in cùng lưu (lệnh đã in) → khóa + ghi tệp tạm rồi thay,
    /// mất điện giữa chừng không để lại settings.json dở dang.
    /// </summary>
    public void Save()
    {
        lock (SaveLock)
        {
            var dir = System.IO.Path.GetDirectoryName(Path)!;
            Directory.CreateDirectory(dir);
            var json = JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true });
            var tmp = Path + ".tmp";
            File.WriteAllText(tmp, json);
            File.Move(tmp, Path, overwrite: true);
        }
    }
}
