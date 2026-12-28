using System.Diagnostics;
using System.Text.Json;
using Npgsql;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Sao lưu toàn bộ cơ sở dữ liệu.
/// Máy chủ thật: script trên máy chủ (scripts/sbox-db-backup.sh, cron) tự sao lưu nhiều lần mỗi ngày vào /opt/zkteco/backups (đẩy lên Google Drive), gắn vào API
/// ở chế độ chỉ đọc; nút trong Super Admin chỉ gửi yêu cầu chạy ngay. API không tự gọi pg_dump ở đây: ảnh Docker của API không
/// có công cụ này nên trước đây bấm nút luôn báo lỗi.
/// Máy phát triển: không có script → gọi pg_dump theo cấu hình DatabaseTools:PgDumpPath như trước.
/// </summary>
public sealed class DbBackupService(IWebHostEnvironment env, IConfiguration configuration, ILogger<DbBackupService> logger)
{
    /// <summary>Trễ quá chừng này so với mốc sao lưu kế tiếp (script ghi trong status.json) thì cảnh báo.</summary>
    public static readonly TimeSpan DueGrace = TimeSpan.FromHours(1);

    /// <summary>Đẩy Google Drive lỗi thì script tự thử lại mỗi 15 phút; quá chừng này mới cảnh báo.</summary>
    public static readonly TimeSpan OffsiteGrace = TimeSpan.FromHours(4);

    public const string NotInstalled =
        "Máy chủ chưa cài bộ sao lưu tự động. Chạy scripts/install-sbox-db-safety.sh trên máy chủ rồi thử lại.";

    public sealed record BackupFile(string FileName, double SizeMB, DateTime CreatedAt, string Type);

    /// <summary>Script trên máy chủ ghi tệp này sau mỗi lần chạy.</summary>
    /// <param name="Shrunk">Bản mới nhỏ hơn một nửa bản cũ: script ngừng xóa bản cũ, chờ người kiểm tra.</param>
    /// <param name="Offsite">off = chưa kết nối Google Drive · ok · error.</param>
    public sealed record HostStatus(bool Ok, string? File, long Bytes, DateTime? FinishedAt, DateTime? LastOkAt, DateTime? NextDueAt,
        string? Error, string? Offsite, DateTime? OffsiteAt, string? OffsiteError, int KeepDays, bool Shrunk = false);

    public string Dir => Path.Combine(env.ContentRootPath, "backups");
    string RequestPath => Path.Combine(env.ContentRootPath, "gc", "db-backup.request");

    /// <summary>null = máy chủ không dùng script sao lưu (hoặc chưa cài).</summary>
    public HostStatus? ReadHostStatus()
    {
        var path = Path.Combine(Dir, "status.json");
        if (!File.Exists(path)) return null;
        try
        {
            return JsonSerializer.Deserialize<HostStatus>(File.ReadAllText(path), new JsonSerializerOptions(JsonSerializerDefaults.Web));
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException)
        {
            logger.LogWarning(ex, "Không đọc được trạng thái sao lưu {Path}", path);
            return new HostStatus(false, null, 0, null, null, null, "Không đọc được trạng thái sao lưu", null, null, null, 0);
        }
    }

    public IReadOnlyList<BackupFile> List() => !Directory.Exists(Dir)
        ? []
        : new DirectoryInfo(Dir).GetFiles()
            .Where(f => IsBackupName(f.Name))
            .OrderByDescending(f => f.LastWriteTimeUtc)
            .Select(f => new BackupFile(f.Name, Mb(f.Length), f.LastWriteTimeUtc, f.Extension == ".backup" ? "full" : "store"))
            .ToList();

    /// <summary>Chỉ nhận đúng tên tệp sao lưu trong thư mục, không đường dẫn, không tệp trạng thái.</summary>
    public string? Resolve(string? fileName)
    {
        var name = Path.GetFileName(fileName ?? "");
        if (name.Length == 0 || !IsBackupName(name)) return null;
        var path = Path.Combine(Dir, name);
        return File.Exists(path) ? path : null;
    }

    static bool IsBackupName(string name) =>
        name.EndsWith(".backup", StringComparison.Ordinal) ||
        (name.StartsWith("store_", StringComparison.Ordinal) && name.EndsWith(".json", StringComparison.Ordinal));

    /// <summary>Gửi yêu cầu để script trên máy chủ sao lưu ngay (cron chạy mỗi phút).</summary>
    public bool RequestHostBackup()
    {
        try
        {
            File.WriteAllText(RequestPath, DateTime.UtcNow.ToString("o"));
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            logger.LogError(ex, "Không ghi được yêu cầu sao lưu {Path}", RequestPath);
            return false;
        }
    }

    /// <summary>Gọi pg_dump tại chỗ (máy phát triển). Error = câu báo cho người dùng.</summary>
    public async Task<(BackupFile? File, string? Error)> DumpLocalAsync(CancellationToken ct = default)
    {
        var cs = new NpgsqlConnectionStringBuilder(configuration.GetConnectionString("DefaultConnection"));
        var name = $"backup_{cs.Database}_{DateTime.UtcNow:yyyyMMdd_HHmmss}.backup";
        var psi = new ProcessStartInfo(configuration["DatabaseTools:PgDumpPath"] ?? "pg_dump")
        {
            RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true
        };
        var target = Path.Combine(Dir, name);
        foreach (var a in new[] { "-h", cs.Host ?? "localhost", "-p", cs.Port.ToString(), "-U", cs.Username ?? "", "-d", cs.Database ?? "", "-F", "c", "-f", target })
            psi.ArgumentList.Add(a);
        psi.Environment["PGPASSWORD"] = cs.Password;
        try
        {
            Directory.CreateDirectory(Dir);
            using var process = Process.Start(psi)!;
            var stderr = await process.StandardError.ReadToEndAsync(ct);
            await process.WaitForExitAsync(ct);
            if (process.ExitCode != 0)
            {
                logger.LogError("pg_dump failed: {Error}", stderr);
                File.Delete(target);
                return (null, "Backup thất bại: " + stderr);
            }
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or UnauthorizedAccessException or IOException)
        {
            logger.LogError(ex, "Không chạy được pg_dump");
            return (null, NotInstalled);
        }
        return (new BackupFile(name, Mb(new FileInfo(target).Length), DateTime.UtcNow, "full"), null);
    }

    /// <summary>Cảnh báo lúc này; máy phát triển không cài sao lưu thì không báo.</summary>
    public string? CurrentWarning()
    {
        var status = ReadHostStatus();
        return status == null && !env.IsProduction() ? null : Warning(status, DateTime.UtcNow);
    }

    /// <summary>Câu cảnh báo cho Super Admin; null = sao lưu đang ổn.</summary>
    public static string? Warning(HostStatus? status, DateTime utcNow)
    {
        if (status == null) return "Máy chủ chưa có sao lưu tự động — mất ổ đĩa hoặc xóa nhầm là mất dữ liệu.";
        var last = status.LastOkAt is { } at ? VnTime(at) : null;
        if (!status.Ok)
            return $"Sao lưu dữ liệu bị lỗi: {status.Error ?? "không rõ"}." + (last == null ? " Chưa có bản nào dùng được." : $" Bản tốt gần nhất: {last}.");
        if (status.NextDueAt is not { } due || utcNow - due.ToUniversalTime() > DueGrace)
            return $"Đã quá giờ sao lưu mà chưa có bản mới (bản gần nhất: {last ?? "chưa có"}).";
        if (status.Shrunk)
            return "Bản sao lưu mới nhỏ hơn một nửa bản trước, có thể vừa mất dữ liệu. Máy chủ đang giữ lại mọi bản cũ, cần kiểm tra ngay.";
        if (status.Offsite == "error" && (status.OffsiteAt is not { } sent || utcNow - sent.ToUniversalTime() > OffsiteGrace))
            return $"Sao lưu tại máy chủ vẫn ổn nhưng không đẩy được lên Google Drive: {status.OffsiteError ?? "không rõ"}.";
        return null;
    }

    static string VnTime(DateTime at) => at.ToUniversalTime().AddHours(7).ToString("HH:mm dd/MM/yyyy");
    static double Mb(long bytes) => Math.Round(bytes / 1024.0 / 1024.0, 2);
}
