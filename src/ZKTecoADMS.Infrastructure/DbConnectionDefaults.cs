using Npgsql;

namespace ZKTecoADMS.Infrastructure;

/// <summary>
/// Giới hạn an toàn cho kết nối PostgreSQL của API. Chuỗi kết nối đã ghi rõ mục nào thì giữ nguyên mục đó.
/// </summary>
public static class DbConnectionDefaults
{
    /// <summary>
    /// Mỗi kết nối tốn khoảng 10 MB cộng work_mem của PostgreSQL. Trước đây 1.000: lúc nghẽn, PostgreSQL hết bộ nhớ và bị tắt
    /// thay vì để yêu cầu xếp hàng chờ.
    /// </summary>
    public const int MaxPoolSize = 200;
    public const int MinPoolSize = 20;

    /// <summary>Chờ khóa lâu hơn thì trả lỗi 55P03 để người dùng bấm lại (nginx cắt yêu cầu ở giây thứ 60).</summary>
    public const int LockTimeoutSeconds = 30;

    /// <summary>Giao dịch mở mà bỏ không: PostgreSQL tự ngắt để nhả khóa cho máy khác.</summary>
    public const int IdleInTransactionSeconds = 300;

    public static string? Apply(string? connectionString)
    {
        if (string.IsNullOrWhiteSpace(connectionString)) return connectionString;
        var given = new System.Data.Common.DbConnectionStringBuilder { ConnectionString = connectionString };
        var cs = new NpgsqlConnectionStringBuilder(connectionString);
        if (!Has(given, "Maximum Pool Size", "MaxPoolSize"))
        {
            cs.MaxPoolSize = MaxPoolSize;
            if (!Has(given, "Minimum Pool Size", "MinPoolSize")) cs.MinPoolSize = MinPoolSize;
            if (!Has(given, "Connection Idle Lifetime", "ConnectionIdleLifetime")) cs.ConnectionIdleLifetime = 600;
        }
        var options = cs.Options ?? "";
        if (!options.Contains("lock_timeout", StringComparison.OrdinalIgnoreCase))
            options += $" -c lock_timeout={LockTimeoutSeconds}s";
        if (!options.Contains("idle_in_transaction_session_timeout", StringComparison.OrdinalIgnoreCase))
            options += $" -c idle_in_transaction_session_timeout={IdleInTransactionSeconds}s";
        cs.Options = options.Trim();
        return cs.ConnectionString;
    }

    static bool Has(System.Data.Common.DbConnectionStringBuilder given, params string[] keys) => keys.Any(given.ContainsKey);
}
