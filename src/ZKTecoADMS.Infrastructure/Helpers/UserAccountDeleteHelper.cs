using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;

namespace ZKTecoADMS.Infrastructure.Helpers;

/// <summary>
/// Gỡ / chuyển FK trỏ tới AspNetUsers trước khi hard-delete tài khoản đăng nhập.
/// Không xóa dữ liệu nghiệp vụ: tài khoản còn đơn từ / ca / suất ăn / hồ sơ… thì <see cref="FindBlockingDataAsync"/>
/// liệt kê để API từ chối xóa (dùng «Khóa tài khoản»). Chỉ NULL / chuyển người tạo / xóa bản ghi cá nhân (thiết lập,
/// quyền riêng, đã đọc…).
/// </summary>
public static class UserAccountDeleteHelper
{
    private sealed record UserFkRef(string TableName, string ColumnName, string IsNullable);

    /// <summary>Bản ghi cá nhân của tài khoản — xóa theo tài khoản không mất dữ liệu nghiệp vụ.</summary>
    private static readonly HashSet<string> PersonalTables = new(StringComparer.OrdinalIgnoreCase)
    {
        "AnnouncementDeliveries", "BranchPermissions", "DepartmentPermissions", "NotificationPreferences",
        "UserNotificationSettings", "UserDeviceTokens", "PosServiceAreaAssignments", "CommunicationReads",
        "CommunicationBookmarks", "CommunicationCommentLikes", "CommunicationReactions", "CommunicationPollVotes",
        "CommunicationUserBlocks",
    };

    /// <summary>Tên dữ liệu nghiệp vụ hiện cho người dùng khi chặn xóa.</summary>
    private static readonly Dictionary<string, string> BusinessLabels = new(StringComparer.OrdinalIgnoreCase)
    {
        ["Leaves"] = "đơn nghỉ phép",
        ["Shifts"] = "ca làm việc",
        ["Overtimes"] = "đơn tăng ca",
        ["MealDebts"] = "công nợ suất ăn",
        ["MealRecords"] = "lịch sử suất ăn",
        ["MealRegistrations"] = "đăng ký suất ăn",
        ["EmployeeWorkingInfos"] = "thông tin công tác",
        ["HrDocuments"] = "hồ sơ nhân sự",
        ["AttendanceCorrectionRequests"] = "đơn sửa công",
        ["ShiftSwapRequests"] = "yêu cầu đổi ca",
        ["TaskComments"] = "bình luận công việc",
        ["TaskHistories"] = "lịch sử công việc",
        ["TaskTimeLogs"] = "giờ làm công việc",
        ["WorkSchedules"] = "lịch làm việc",
        ["ScheduleRegistrations"] = "đăng ký lịch làm",
        ["CommunicationComments"] = "bình luận bảng tin",
        ["CommunicationReports"] = "báo cáo bảng tin",
        ["EmployeeLocationPoints"] = "lịch sử vị trí",
        ["AiActionLogs"] = "nhật ký trợ lý AI",
        ["AdvanceRequests"] = "đơn tạm ứng",
        ["Payslips"] = "phiếu lương",
        ["PaymentTransactions"] = "giao dịch chi trả",
        ["BusinessTripCases"] = "hồ sơ công tác",
    };

    private static async Task<List<UserFkRef>?> LoadUserFkRefsAsync(DbContext db, CancellationToken cancellationToken)
    {
        try
        {
            return await InSavepointAsync(db, "acct_fk_list", () => db.Database
                .SqlQueryRaw<UserFkRef>(
                    @"SELECT tc.table_name AS ""TableName"",
                             kcu.column_name AS ""ColumnName"",
                             col.is_nullable AS ""IsNullable""
                      FROM information_schema.table_constraints tc
                      JOIN information_schema.key_column_usage kcu
                        ON tc.constraint_name = kcu.constraint_name
                       AND tc.table_schema = kcu.table_schema
                      JOIN information_schema.constraint_column_usage ccu
                        ON ccu.constraint_name = tc.constraint_name
                       AND ccu.table_schema = tc.table_schema
                      JOIN information_schema.columns col
                        ON col.table_schema = kcu.table_schema
                       AND col.table_name = kcu.table_name
                       AND col.column_name = kcu.column_name
                      WHERE tc.constraint_type = 'FOREIGN KEY'
                        AND tc.table_schema = 'public'
                        AND ccu.table_name = 'AspNetUsers'
                        AND ccu.column_name = 'Id'")
                .ToListAsync(cancellationToken), cancellationToken);
        }
        catch
        {
            return null;
        }
    }

    /// <summary>
    /// Bỏ qua bảng Identity / phiên / cửa hàng (xử lý riêng) và dòng có tên bảng / cột rỗng.
    /// </summary>
    private static bool IsSkipped(UserFkRef fk) =>
        string.IsNullOrWhiteSpace(fk.TableName) || string.IsNullOrWhiteSpace(fk.ColumnName)
        || fk.TableName.StartsWith("AspNet", StringComparison.OrdinalIgnoreCase)
        || fk.TableName is "UserRefreshTokens" or "Stores";

    /// <summary>
    /// Cột mà <see cref="DetachReferencesAsync"/> sẽ XÓA dòng (bắt buộc, không phải cột người tạo / duyệt) hoặc làm mất
    /// chủ dữ liệu (EmployeeUserId cho phép NULL, vd phiếu tạm ứng) — có dữ liệu ở đây thì không xóa tài khoản.
    /// </summary>
    private static bool IsBusinessOwnerColumn(UserFkRef fk)
    {
        if (PersonalTables.Contains(fk.TableName)) return false;
        if (IsManagerialOrAuditColumn(fk.ColumnName)) return false;
        var nullable = string.Equals(fk.IsNullable, "YES", StringComparison.OrdinalIgnoreCase);
        return !nullable || fk.ColumnName.Contains("EmployeeUser", StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>
    /// Loại dữ liệu nghiệp vụ còn gắn với tài khoản (đơn nghỉ phép, ca làm việc, suất ăn…). Rỗng = xóa được.
    /// </summary>
    public static async Task<List<string>> FindBlockingDataAsync(
        DbContext db,
        Guid userId,
        CancellationToken cancellationToken = default)
    {
        var found = new List<string>();
        var fkRefs = await LoadUserFkRefsAsync(db, cancellationToken);
        if (fkRefs == null) return found;

        foreach (var fk in fkRefs.Where(f => !IsSkipped(f) && IsBusinessOwnerColumn(f)))
        {
            var table = fk.TableName.Replace("\"", "");
            var column = fk.ColumnName.Replace("\"", "");
            var label = BusinessLabels.TryGetValue(table, out var l) ? l : table;
            if (found.Contains(label)) continue;
            bool exists;
            try
            {
                exists = await InSavepointAsync(db, "acct_fk_probe", async () => (await db.Database
                    .SqlQueryRaw<bool>(
                        $@"SELECT EXISTS (SELECT 1 FROM ""{table}"" WHERE ""{column}"" = {{0}}) AS ""Value""",
                        userId)
                    .ToListAsync(cancellationToken)).FirstOrDefault(), cancellationToken);
            }
            catch
            {
                continue;
            }
            if (exists) found.Add(label);
        }
        return found;
    }

    public static async Task DetachReferencesAsync(
        DbContext db,
        Guid userId,
        Guid reassignToUserId,
        CancellationToken cancellationToken = default)
    {
        // Identity adjunct (also CASCADE, but clear early)
        await db.Database.ExecuteSqlRawAsync(
            @"DELETE FROM ""UserRefreshTokens"" WHERE ""ApplicationUserId"" = {0}",
            [userId],
            cancellationToken);

        // Soft-deleted + active employees: drop login link
        await db.Database.ExecuteSqlRawAsync(
            @"UPDATE ""Employees"" SET ""ApplicationUserId"" = NULL
              WHERE ""ApplicationUserId"" = {0}",
            [userId],
            cancellationToken);

        var fkRefs = await LoadUserFkRefsAsync(db, cancellationToken);
        if (fkRefs == null) return;

        foreach (var fk in fkRefs)
        {
            if (IsSkipped(fk))
                continue;

            // Identifiers from information_schema only — safe to interpolate as quoted identifiers.
            var table = fk.TableName.Replace("\"", "");
            var column = fk.ColumnName.Replace("\"", "");

            try
            {
                await InSavepointAsync(db, "acct_fk_detach", async () =>
                {
                    if (string.Equals(fk.IsNullable, "YES", StringComparison.OrdinalIgnoreCase))
                    {
                        return await db.Database.ExecuteSqlRawAsync(
                            $@"UPDATE ""{table}"" SET ""{column}"" = NULL WHERE ""{column}"" = {{0}}",
                            [userId],
                            cancellationToken);
                    }

                    if (IsManagerialOrAuditColumn(column))
                    {
                        return await db.Database.ExecuteSqlRawAsync(
                            $@"UPDATE ""{table}"" SET ""{column}"" = {{0}} WHERE ""{column}"" = {{1}}",
                            [reassignToUserId, userId],
                            cancellationToken);
                    }

                    // Chỉ còn bản ghi cá nhân (thiết lập, quyền riêng, đã đọc…) — dữ liệu nghiệp vụ đã bị
                    // FindBlockingDataAsync chặn trước khi tới đây.
                    return await db.Database.ExecuteSqlRawAsync(
                        $@"DELETE FROM ""{table}"" WHERE ""{column}"" = {{0}}",
                        [userId],
                        cancellationToken);
                }, cancellationToken);
            }
            catch
            {
                // Best-effort per FK; remaining blockers surface on DeleteAsync.
            }
        }
    }

    /// <summary>
    /// Trong transaction PostgreSQL một câu lỗi làm hỏng cả transaction — bọc từng câu trong savepoint để lỗi của một
    /// bảng không kéo theo các câu sau. Ngoài transaction chạy thẳng.
    /// </summary>
    private static async Task<T> InSavepointAsync<T>(DbContext db, string name, Func<Task<T>> action,
        CancellationToken cancellationToken)
    {
        var tx = db.Database.CurrentTransaction;
        if (tx == null || !tx.SupportsSavepoints) return await action();
        await tx.CreateSavepointAsync(name, cancellationToken);
        try
        {
            var result = await action();
            await tx.ReleaseSavepointAsync(name, cancellationToken);
            return result;
        }
        catch
        {
            await tx.RollbackToSavepointAsync(name, cancellationToken);
            throw;
        }
    }

    private static bool IsManagerialOrAuditColumn(string columnName)
    {
        var c = columnName;
        return c.Contains("Manager", StringComparison.OrdinalIgnoreCase)
            || c.Contains("Owner", StringComparison.OrdinalIgnoreCase)
            || c.Contains("Approved", StringComparison.OrdinalIgnoreCase)
            || c.Contains("CreatedBy", StringComparison.OrdinalIgnoreCase)
            || c.Contains("GeneratedBy", StringComparison.OrdinalIgnoreCase)
            || c.Contains("UploadedBy", StringComparison.OrdinalIgnoreCase)
            || c.Contains("PerformedBy", StringComparison.OrdinalIgnoreCase)
            || c.Contains("AssignedBy", StringComparison.OrdinalIgnoreCase)
            || c.Contains("ProcessedBy", StringComparison.OrdinalIgnoreCase)
            || c.Contains("CheckedBy", StringComparison.OrdinalIgnoreCase)
            || c.Contains("Responsible", StringComparison.OrdinalIgnoreCase)
            || c.Contains("Evaluator", StringComparison.OrdinalIgnoreCase)
            || c.Contains("SentBy", StringComparison.OrdinalIgnoreCase)
            || c.Contains("Author", StringComparison.OrdinalIgnoreCase)
            || c.Contains("FromUser", StringComparison.OrdinalIgnoreCase);
    }
}
