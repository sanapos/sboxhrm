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

    /// <summary>Mật khẩu (giải mã khi đọc). Trên đĩa chỉ lưu bản mã DPAPI <see cref="PasswordProtected"/>.</summary>
    [JsonIgnore]
    public string Password
    {
        get => Dpapi.Unprotect(PasswordProtected);
        set => PasswordProtected = string.IsNullOrEmpty(value) ? "" : Dpapi.Protect(value);
    }

    /// <summary>Mật khẩu đã mã hóa DPAPI (chỉ tài khoản Windows này giải được).</summary>
    public string PasswordProtected { get; set; } = "";

    /// <summary>Bản ≤1.5 lưu mật khẩu dạng chữ thường ở khóa "Password" — chỉ đọc để chuyển sang bản mã.</summary>
    [JsonPropertyName("Password")]
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? LegacyPlainPassword { get; set; }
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
    /// <summary>«In xong» chưa báo được lên server: "jobId|unixMs" — gửi lại khi có mạng.</summary>
    public List<string> PendingCompletes { get; set; } = new();
    /// <summary>
    /// Khóa cổng in thẳng 127.0.0.1 (trình duyệt cùng máy phải gửi kèm). Tạo một lần, gửi lên máy chủ
    /// cùng heartbeat; máy chủ chỉ trả cho tài khoản cùng cửa hàng.
    /// </summary>
    public string LocalKey { get; set; } = "";
    /// <summary>Bản mới người dùng đã bấm «Để sau» — không hỏi lại cho bản này.</summary>
    public int SkippedUpdateVersionCode { get; set; }

    /// <summary>Thư mục cấu hình. SBOX_AGENT_DATA_DIR (chỉ để thử) đổi chỗ khác, khỏi ghi đè Agent thật trên máy.</summary>
    static string Path =>
        System.IO.Path.Combine(
            Environment.GetEnvironmentVariable("SBOX_AGENT_DATA_DIR") is { Length: > 0 } dir
                ? dir
                : System.IO.Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    BuildServer.DataFolderName),
            "settings.json");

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
        DetachedPrinterIds.RemoveAll(x => string.Equals(x, key, StringComparison.OrdinalIgnoreCase));
        if (!LocalPrinterIds.Contains(key, StringComparer.OrdinalIgnoreCase))
            LocalPrinterIds.Add(key);
        if (!AssignedPrinterIds.Contains(key, StringComparer.OrdinalIgnoreCase))
            AssignedPrinterIds.Add(key);
        Save();
    }

    public void ForgetLocalPrinter(Guid id)
    {
        var key = id.ToString("D");
        LocalPrinterIds.RemoveAll(x => string.Equals(x, key, StringComparison.OrdinalIgnoreCase));
        AssignedPrinterIds.RemoveAll(x => string.Equals(x, key, StringComparison.OrdinalIgnoreCase));
        if (!DetachedPrinterIds.Contains(key, StringComparer.OrdinalIgnoreCase))
            DetachedPrinterIds.Add(key);
        Save();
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
                    legacy.MigratePlainPassword();
                    legacy.Save();
                    return legacy;
                }
            }
            if (!File.Exists(p)) return new AppSettings();
            var json = File.ReadAllText(p);
            var s = JsonSerializer.Deserialize<AppSettings>(json) ?? new AppSettings();
            if (s.MigratePlainPassword())
            {
                try { s.Save(); } catch { /* lần lưu sau sẽ ghi */ }
            }
            // Migrate URL cũ → máy chủ mặc định của bản build
            if (string.IsNullOrWhiteSpace(s.ApiBaseUrl) ||
                s.ApiBaseUrl.Contains("api.sbox.vn", StringComparison.OrdinalIgnoreCase) ||
                s.ApiBaseUrl.Equals("https://api.sboxhrm.com", StringComparison.OrdinalIgnoreCase))
            {
                s.ApiBaseUrl = DefaultApiBaseUrl;
            }
            return s;
        }
        catch
        {
            return new AppSettings();
        }
    }

    /// <summary>Mật khẩu chữ thường của bản cũ → bản mã DPAPI. true nếu có chuyển.</summary>
    bool MigratePlainPassword()
    {
        if (string.IsNullOrEmpty(LegacyPlainPassword)) return false;
        if (string.IsNullOrEmpty(PasswordProtected))
            Password = LegacyPlainPassword;
        LegacyPlainPassword = null;
        return true;
    }

    /// <summary>
    /// Ghi cấu hình. Nhiều luồng in cùng lưu (job đã in / chưa báo) → khóa + ghi tệp tạm rồi thay,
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
