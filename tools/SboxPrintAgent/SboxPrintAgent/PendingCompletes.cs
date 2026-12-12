using System.Text.Json;

namespace SboxPrintAgent;

/// <summary>
/// Hàng chờ bền các lệnh ĐÃ RA GIẤY nhưng chưa báo được «in xong» lên máy chủ (mất mạng / hết giờ).
/// Lưu ở pending-complete.json cạnh settings.json để tắt mở Agent vẫn gửi lại. Không bao giờ đổi thành
/// «báo lỗi» — máy chủ nhận «in xong» muộn (kể cả sau khi tự hủy STUCK / PRINT_TIMEOUT).
/// </summary>
public sealed class PendingCompletes
{
    /// <summary>Quá tuổi này thì bỏ — máy chủ đã dọn lệnh từ lâu, gửi tiếp vô ích.</summary>
    public static readonly TimeSpan MaxAge = TimeSpan.FromHours(24);

    public sealed class Entry
    {
        public Guid JobId { get; set; }
        public Guid AgentId { get; set; }
        public Guid? StoreId { get; set; }
        public Guid PrinterId { get; set; }
        public string? DispatchKey { get; set; }
        public DateTime PrintedUtc { get; set; }
        public DateTime NextTryUtc { get; set; }
        public int Attempts { get; set; }
        public string? LastError { get; set; }
    }

    readonly object _lock = new();
    readonly Dictionary<Guid, Entry> _items = new();
    readonly string _path;
    readonly Action<string>? _log;

    public PendingCompletes(Action<string>? log = null, string? path = null)
    {
        _log = log;
        _path = path ?? Path.Combine(AppSettings.DataDirectory, "pending-complete.json");
        Load();
    }

    public int Count { get { lock (_lock) return _items.Count; } }

    public bool Contains(Guid jobId) { lock (_lock) return _items.ContainsKey(jobId); }

    /// <summary>Bản sao mục hiện tại của lệnh (null nếu không còn trong hàng chờ).</summary>
    public Entry? Get(Guid jobId)
    {
        lock (_lock) return _items.TryGetValue(jobId, out var e) ? Clone(e) : null;
    }

    public void Add(Entry e)
    {
        lock (_lock)
        {
            if (_items.TryGetValue(e.JobId, out var old))
                e.PrintedUtc = old.PrintedUtc; // giữ mốc tuổi cũ, không «trẻ lại» khi thêm lại
            _items[e.JobId] = e;
            SaveLocked();
        }
    }

    public bool Remove(Guid jobId)
    {
        lock (_lock)
        {
            if (!_items.Remove(jobId)) return false;
            SaveLocked();
            return true;
        }
    }

    /// <summary>Bỏ mục quá tuổi; trả về danh sách đã bỏ để ghi log.</summary>
    public List<Entry> PruneExpired(DateTime nowUtc)
    {
        lock (_lock)
        {
            var old = _items.Values.Where(x => nowUtc - x.PrintedUtc > MaxAge).ToList();
            if (old.Count == 0) return old;
            foreach (var x in old) _items.Remove(x.JobId);
            SaveLocked();
            return old;
        }
    }

    public List<Entry> Due(DateTime nowUtc)
    {
        lock (_lock)
            return _items.Values.Where(x => x.NextTryUtc <= nowUtc)
                .OrderBy(x => x.PrintedUtc)
                .Select(Clone)
                .ToList();
    }

    public bool AnyDue(DateTime nowUtc)
    {
        lock (_lock) return _items.Values.Any(x => x.NextTryUtc <= nowUtc);
    }

    /// <summary>Gửi lại lỗi tạm: lùi lịch 15s, 30s, 60s… tối đa 5 phút.</summary>
    public void Reschedule(Guid jobId, DateTime nowUtc, string error)
    {
        lock (_lock)
        {
            if (!_items.TryGetValue(jobId, out var e)) return;
            e.Attempts++;
            var delay = TimeSpan.FromSeconds(Math.Min(300, 15 * Math.Pow(2, Math.Min(e.Attempts - 1, 5))));
            e.NextTryUtc = nowUtc + delay;
            e.LastError = error.Length > 300 ? error[..300] : error;
            SaveLocked();
        }
    }

    static Entry Clone(Entry e) => new()
    {
        JobId = e.JobId,
        AgentId = e.AgentId,
        StoreId = e.StoreId,
        PrinterId = e.PrinterId,
        DispatchKey = e.DispatchKey,
        PrintedUtc = e.PrintedUtc,
        NextTryUtc = e.NextTryUtc,
        Attempts = e.Attempts,
        LastError = e.LastError,
    };

    void Load()
    {
        try
        {
            if (!File.Exists(_path)) return;
            var list = JsonSerializer.Deserialize<List<Entry?>>(File.ReadAllText(_path));
            if (list == null) return;
            foreach (var e in list)
            {
                if (e == null || e.JobId == Guid.Empty) continue;
                // Khởi động lại: gửi ngay, không chờ lịch cũ.
                e.NextTryUtc = DateTime.MinValue;
                _items[e.JobId] = e;
            }
        }
        catch (Exception ex)
        {
            // Tệp hỏng: cất sang .bad (không để lần ghi sau đè mất) rồi chạy tiếp với hàng chờ trống —
            // không để Agent không mở được vì hàng chờ.
            _items.Clear();
            var bad = _path + "." + DateTime.Now.ToString("yyyyMMdd-HHmmss") + ".bad";
            try { File.Move(_path, bad, overwrite: true); } catch { /* ignore */ }
            _log?.Invoke($"Tệp hàng chờ «in xong» hỏng ({ex.Message}) — đã cất sang {Path.GetFileName(bad)}");
        }
    }

    void SaveLocked()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_path)!);
            var tmp = _path + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(_items.Values.ToList(),
                new JsonSerializerOptions { WriteIndented = true }));
            File.Move(tmp, _path, overwrite: true);
        }
        catch
        {
            // Ghi đĩa lỗi: vẫn giữ trong bộ nhớ và gửi lại trong phiên này.
        }
    }
}
