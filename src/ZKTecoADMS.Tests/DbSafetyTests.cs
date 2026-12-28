using Microsoft.AspNetCore.Hosting;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging.Abstractions;
using Npgsql;
using Xunit;
using ZKTecoADMS.Api.Middlewares;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Infrastructure;
using HostStatus = ZKTecoADMS.Api.Services.DbBackupService.HostStatus;

namespace ZKTecoADMS.Tests;

public class DbSafetyTests
{
    [Fact]
    public void Missing_pool_size_gets_the_safe_default_even_without_trailing_semicolon()
    {
        // Trước đây nối thẳng chữ vào đuôi: chuỗi không có «;» cuối thì mật khẩu dính luôn «Maximum Pool Size».
        var cs = new NpgsqlConnectionStringBuilder(DbConnectionDefaults.Apply("Host=db;Database=x;Username=u;Password=p"));
        Assert.Equal("p", cs.Password);
        Assert.Equal(DbConnectionDefaults.MaxPoolSize, cs.MaxPoolSize);
        Assert.Equal(DbConnectionDefaults.MinPoolSize, cs.MinPoolSize);
        Assert.Contains("lock_timeout=30s", cs.Options);
        Assert.Contains("idle_in_transaction_session_timeout=300s", cs.Options);
    }

    [Fact]
    public void Explicit_settings_are_kept()
    {
        var cs = new NpgsqlConnectionStringBuilder(DbConnectionDefaults.Apply(
            "Host=db;Database=x;Maximum Pool Size=77;Minimum Pool Size=3;Options=-c lock_timeout=5s"));
        Assert.Equal(77, cs.MaxPoolSize);
        Assert.Equal(3, cs.MinPoolSize);
        Assert.Contains("lock_timeout=5s", cs.Options);
        Assert.DoesNotContain("lock_timeout=30s", cs.Options);
        Assert.Null(DbConnectionDefaults.Apply(null));
    }

    [Fact]
    public async Task Lock_timeout_is_503_so_offline_sales_are_resent_instead_of_marked_failed()
    {
        var ex = new InvalidOperationException("x", new PostgresException("lock", "ERROR", "ERROR", "55P03"));
        var http = new Microsoft.AspNetCore.Http.DefaultHttpContext();
        using var body = new MemoryStream();
        http.Response.Body = body;
        await new GlobalExceptionMiddleware(NullLogger<GlobalExceptionMiddleware>.Instance).TryHandleAsync(http, ex, default);
        Assert.Equal(503, http.Response.StatusCode);
        Assert.Contains("detail", System.Text.Encoding.UTF8.GetString(body.ToArray()));
        Assert.False(GlobalExceptionMiddleware.IsConcurrencyConflict(ex));
        Assert.False(GlobalExceptionMiddleware.IsLockTimeout(new PostgresException("dup", "ERROR", "ERROR", "23505")));
        Assert.False(GlobalExceptionMiddleware.IsLockTimeout(new PostgresException("serial", "ERROR", "ERROR", "40001")));
    }

    static readonly DateTime Now = new(2026, 12, 26, 12, 0, 0, DateTimeKind.Utc);

    [Fact]
    public void Backup_warning_covers_missing_failed_overdue_and_google_drive()
    {
        HostStatus S(bool ok, DateTime? lastOk, DateTime? due, string? error = null, string? offsite = "off", DateTime? sent = null) =>
            new(ok, "a.backup", 10, Now, lastOk, due, error, offsite, sent, "hết chỗ", 2);
        Assert.Contains("chưa có sao lưu tự động", DbBackupService.Warning(null, Now));
        Assert.Null(DbBackupService.Warning(S(true, Now.AddHours(-8), Now.AddHours(1)), Now)); // qua đêm: mốc kế tiếp chưa tới
        Assert.Null(DbBackupService.Warning(S(true, Now.AddHours(-3), Now.AddMinutes(-30)), Now));
        Assert.Contains("quá giờ sao lưu", DbBackupService.Warning(S(true, Now.AddHours(-5), Now.AddHours(-2)), Now));
        var failed = DbBackupService.Warning(S(false, Now.AddHours(-30), Now.AddHours(1), "hết chỗ trống"), Now)!;
        Assert.Contains("hết chỗ trống", failed);
        Assert.Contains("13:00 25/12/2026", failed); // giờ Việt Nam
        Assert.Null(DbBackupService.Warning(S(true, Now, Now.AddHours(3), null, "error", Now.AddHours(-3)), Now)); // còn đang tự thử lại
        Assert.Contains("Google Drive: hết chỗ", DbBackupService.Warning(S(true, Now, Now.AddHours(3), null, "error", Now.AddHours(-5)), Now));
        Assert.Contains("Google Drive", DbBackupService.Warning(S(true, Now, Now.AddHours(3), null, "error"), Now));
        Assert.Contains("mất dữ liệu", DbBackupService.Warning(S(true, Now, Now.AddHours(3)) with { Shrunk = true }, Now));
    }

    sealed class ProductionEnv : IWebHostEnvironment
    {
        public string ContentRootPath { get; set; } = "";
        public string EnvironmentName { get; set; } = "Production";
        public string ApplicationName { get; set; } = "";
        public string WebRootPath { get; set; } = "";
        public Microsoft.Extensions.FileProviders.IFileProvider WebRootFileProvider { get; set; } = new Microsoft.Extensions.FileProviders.NullFileProvider();
        public Microsoft.Extensions.FileProviders.IFileProvider ContentRootFileProvider { get; set; } = new Microsoft.Extensions.FileProviders.NullFileProvider();
    }

    [Fact]
    public void Backup_files_hide_status_and_block_paths()
    {
        var root = Directory.CreateTempSubdirectory("dbsafety").FullName;
        try
        {
            var svc = new DbBackupService(new ProductionEnv { ContentRootPath = root }, new ConfigurationBuilder().Build(), NullLogger<DbBackupService>.Instance);
            Assert.Empty(svc.List());
            Assert.Null(svc.ReadHostStatus());
            Assert.Contains("chưa có sao lưu", svc.CurrentWarning());
            Assert.False(svc.RequestHostBackup()); // chưa gắn thư mục gc

            Directory.CreateDirectory(svc.Dir);
            Directory.CreateDirectory(Path.Combine(root, "gc"));
            File.WriteAllText(Path.Combine(svc.Dir, "sbox_20261226_023000.backup"), "PGDMP");
            File.WriteAllText(Path.Combine(svc.Dir, "sbox_20261226_023001.backup.partial"), "x");
            File.WriteAllText(Path.Combine(root, "secret.backup"), "x");
            File.WriteAllText(Path.Combine(svc.Dir, "status.json"),
                $$"""{"ok":true,"file":"sbox_20261226_023000.backup","bytes":5,"finishedAt":"{{DateTime.UtcNow:yyyy-MM-ddTHH:mm:ssZ}}","lastOkAt":"{{DateTime.UtcNow:yyyy-MM-ddTHH:mm:ssZ}}","nextDueAt":"{{DateTime.UtcNow.AddHours(3):yyyy-MM-ddTHH:mm:ssZ}}","error":"","offsite":"ok","offsiteFile":"x","offsiteAt":null,"offsiteError":"","keepDays":2}""");
            Assert.Equal("sbox_20261226_023000.backup", Assert.Single(svc.List()).FileName);
            Assert.NotNull(svc.Resolve("sbox_20261226_023000.backup"));
            Assert.Null(svc.Resolve("../secret.backup"));
            Assert.Null(svc.Resolve("status.json"));
            Assert.True(svc.ReadHostStatus()!.Ok);
            Assert.Equal(2, svc.ReadHostStatus()!.KeepDays);
            Assert.Null(svc.CurrentWarning());
            Assert.True(svc.RequestHostBackup());
            Assert.True(File.Exists(Path.Combine(root, "gc", "db-backup.request")));

            File.WriteAllText(Path.Combine(svc.Dir, "status.json"), "{hỏng");
            Assert.Contains("lỗi", svc.CurrentWarning());
        }
        finally { Directory.Delete(root, true); }
    }
}
