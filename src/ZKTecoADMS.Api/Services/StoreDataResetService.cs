using System.Data.Common;
using System.Text;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;
using Npgsql;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Xóa sạch dữ liệu một cửa hàng nhưng GIỮ cửa hàng: bản ghi Stores (gói, hạn, license), tài khoản quản trị
/// (chủ + vai Admin), license key, thiết bị đã cấp phép, lịch sử mua lượt thông báo / dùng AI, nhật ký kiểm tra.
///
/// Không liệt kê bảng bằng tay: đọc mọi bảng có cột <c>StoreId</c> + toàn bộ khóa ngoại trong Postgres rồi
/// lan theo khóa ngoại (bảng con không có StoreId, ví dụ dòng phiếu) — bảng mới thêm sau này tự được tính.
/// Chạy trong MỘT giao dịch: lỗi ở bất kỳ bước nào là hoàn tác toàn bộ (không bỏ qua im lặng như DeleteStore).
/// Xem trước (<c>dryRun</c>) chạy y hệt rồi hoàn tác, trả số dòng từng bảng.
/// </summary>
public sealed class StoreDataResetService(ZKTecoDbContext db, ILogger<StoreDataResetService> logger)
{
    /// <summary>Không bao giờ xóa theo StoreId (dữ liệu cấp phép / tính tiền / kiểm tra).</summary>
    public static readonly IReadOnlySet<string> AlwaysKeepTables = new HashSet<string>(StringComparer.Ordinal)
    {
        "Stores",
        "LicenseKeys",
        "AuditLogs",
        "GeminiUsageLogs",
        "PosNotificationCreditPurchases",
        "PosNotificationCreditLedgers",
        "PosStoreNotificationCredits",
        "PosPlatformNotificationCreditLedgers",
        "StoreAccessDevices",
        "AuthorizedMobileDevices",
        "DeviceChangeRequests",
        "PosDeviceInstalls",
        "PosDevicePairings",
        "PosOfflineSerialBlocks",
    };

    /// <summary>Giữ thêm khi chọn «Giữ thiết lập»: cấu trúc, cấu hình, kết nối — không phải dữ liệu phát sinh.</summary>
    public static readonly IReadOnlySet<string> SettingsTables = new HashSet<string>(StringComparer.Ordinal)
    {
        // Tổ chức / phân quyền
        "Branches", "BranchPermissions", "Departments", "DepartmentPermissions", "RolePermissions",
        "ApprovalFlows", "OrgPositions",
        // Cấu hình chung
        "AppSettings", "SystemConfigurations", "StoreNotificationTemplates", "NotificationCategories",
        "ContentCategories", "CommChannels", "TaskWorkspaceSettings", "AiStoreProfiles", "AiStoreMemories", "AiMorningBriefSettings",
        "ZaloBotSettings",
        // Nhân sự / chấm công / lương (thiết lập)
        "ShiftTemplates", "ShiftSalaryLevels", "ShiftStaffingQuotas", "Holidays", "PenaltySettings", "Allowances",
        "InsuranceSettings", "TaxSettings", "HrFinanceSettings", "AnnualLeavePolicies", "MobileAttendanceSettings",
        "MobileWorkLocations", "Geofences", "FieldLocations", "KpiConfigs", "KpiBonusRules", "Devices",
        "BusinessTripExpenseCategories", "AssetCategories",
        // Thu chi
        "TransactionCategories", "BankAccounts",
        // POS: bán hàng, thanh toán, in, sơ đồ bàn
        "PosStoreSellSettings", "PosPaymentGatewaySettings", "PosEInvoiceSettings", "PosShippingCarrierSettings",
        "PosStoreCommercialProfiles", "PosPrintTemplates", "PosStorePrinters", "PosPrinterDocumentRoutes",
        "PosPrintAgents", "PosCustomerDocTemplates", "PosServiceAreas", "PosServiceResources",
        "PosStorageLocations",
    };

    /// <summary>Bảng không được mất dòng nào; khóa ngoại NOT NULL từ bảng này tới dòng bị xóa → dừng.</summary>
    private static readonly IReadOnlySet<string> MustNotLoseRows = new HashSet<string>(StringComparer.Ordinal)
    {
        "Stores", "LicenseKeys",
    };

    private const string UsersTable = "AspNetUsers";

    /// <summary>Dữ liệu phát sinh của máy chấm công (không có cột StoreId) — xóa cả khi giữ máy.</summary>
    private static readonly string[] DeviceDataTables = ["AttendanceLogs", "DeviceCommands", "SyncLogs", "DeviceUsers"];

    public sealed record TableCount(string Table, long Deleted, long Detached);

    public sealed record ResetResult(
        bool DryRun,
        bool KeepSettings,
        IReadOnlyList<TableCount> Tables,
        long TotalDeleted,
        int KeptAccounts,
        IReadOnlyList<string> KeptTables);

    public sealed class ResetBlockedException(string message) : Exception(message);

    private sealed record Fk(string Child, string ChildCol, string Parent, string ParentCol, bool NotNull, bool MultiColumn);

    public async Task<ResetResult> RunAsync(Guid storeId, bool keepSettings, bool dryRun, CancellationToken ct)
    {
        var ownerId = await db.Stores.IgnoreQueryFilters().AsNoTracking()
            .Where(s => s.Id == storeId)
            .Select(s => s.OwnerId)
            .FirstOrDefaultAsync(ct);

        await using IDbContextTransaction tx = await db.Database.BeginTransactionAsync(ct);
        var conn = (NpgsqlConnection)db.Database.GetDbConnection();
        var dbTx = (NpgsqlTransaction)tx.GetDbTransaction();

        NpgsqlCommand Cmd(string sql)
        {
            var c = new NpgsqlCommand(sql, conn, dbTx) { CommandTimeout = 600 };
            c.Parameters.AddWithValue("sid", storeId);
            return c;
        }

        async Task<long> Exec(string sql) => await Cmd(sql).ExecuteNonQueryAsync(ct);

        async Task<long> Scalar(string sql) => Convert.ToInt64(await Cmd(sql).ExecuteScalarAsync(ct) ?? 0L);

        // ---- 1. Siêu dữ liệu ----
        var storeTables = new HashSet<string>(StringComparer.Ordinal);
        await using (var r = await Cmd(
                         """
                         SELECT c.table_name FROM information_schema.columns c
                         JOIN information_schema.tables t ON t.table_schema = c.table_schema AND t.table_name = c.table_name
                         WHERE c.table_schema = 'public' AND t.table_type = 'BASE TABLE'
                           AND c.column_name = 'StoreId' AND c.data_type = 'uuid'
                         """).ExecuteReaderAsync(ct))
        {
            while (await r.ReadAsync(ct)) storeTables.Add(r.GetString(0));
        }

        var fks = new List<Fk>();
        await using (var r = await Cmd(
                         """
                         SELECT cl.relname, a.attname, pl.relname, pa.attname, a.attnotnull, array_length(c.conkey, 1) > 1
                         FROM pg_constraint c
                         JOIN pg_class cl ON cl.oid = c.conrelid
                         JOIN pg_class pl ON pl.oid = c.confrelid
                         JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
                         JOIN pg_attribute pa ON pa.attrelid = c.confrelid AND pa.attnum = c.confkey[1]
                         WHERE c.contype = 'f' AND c.connamespace = 'public'::regnamespace
                         """).ExecuteReaderAsync(ct))
        {
            while (await r.ReadAsync(ct))
                fks.Add(new Fk(r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3), r.GetBoolean(4), r.GetBoolean(5)));
        }

        // Tài khoản giữ lại: chủ cửa hàng + mọi tài khoản vai Admin của cửa hàng.
        var keptUsers = new List<Guid>();
        await using (var r = await Cmd(
                         """
                         SELECT u."Id" FROM "AspNetUsers" u
                         WHERE u."StoreId" = @sid AND (u."Role" = 'Admin' OR EXISTS (
                             SELECT 1 FROM "AspNetUserRoles" ur JOIN "AspNetRoles" ro ON ro."Id" = ur."RoleId"
                             WHERE ur."UserId" = u."Id" AND ro."Name" = 'Admin'))
                         """).ExecuteReaderAsync(ct))
        {
            while (await r.ReadAsync(ct)) keptUsers.Add(r.GetGuid(0));
        }
        if (ownerId is { } oid && !keptUsers.Contains(oid)) keptUsers.Add(oid);
        var keptUsersSql = keptUsers.Count == 0
            ? "TRUE"
            : "t.\"Id\" NOT IN (" + string.Join(",", keptUsers.Select(g => $"'{g}'::uuid")) + ")";

        var keep = new HashSet<string>(AlwaysKeepTables, StringComparer.Ordinal);
        if (keepSettings) keep.UnionWith(SettingsTables);

        // ---- 2. Lập kế hoạch: tiêu chí xóa từng bảng (OR) ----
        // own[T] = tiêu chí theo cửa hàng; crit[T] = mọi tiêu chí (own + lan từ bảng cha).
        var own = new Dictionary<string, string>(StringComparer.Ordinal);
        var crit = new Dictionary<string, List<string>>(StringComparer.Ordinal);
        foreach (var t in storeTables)
        {
            if (keep.Contains(t)) continue;
            var c = t == UsersTable
                ? $"(t.\"StoreId\" = @sid AND {keptUsersSql})"
                : "t.\"StoreId\" = @sid";
            own[t] = c;
            crit[t] = [c];
        }

        // Giữ máy chấm công (thiết lập) nhưng xóa dữ liệu phát sinh trên máy: công, lệnh, người dùng trên máy.
        if (keep.Contains("Devices"))
        {
            foreach (var child in DeviceDataTables)
            {
                if (!fks.Any(f => f.Child == child && f.ChildCol == "DeviceId" && f.Parent == "Devices")) continue;
                if (!crit.TryGetValue(child, out var l)) crit[child] = l = [];
                l.Add("t.\"DeviceId\" IN (SELECT d.\"Id\" FROM \"Devices\" d WHERE d.\"StoreId\" = @sid)");
            }
        }

        // Khóa được tham chiếu (bảng cha, cột) → bảng tạm chứa khóa các dòng sẽ xóa.
        var keyTemp = new Dictionary<(string Table, string Col), string>();
        string KeyTemp(string table, string col)
        {
            if (!keyTemp.TryGetValue((table, col), out var name))
            {
                name = $"_rst_k{keyTemp.Count}";
                keyTemp[(table, col)] = name;
            }
            return name;
        }

        var nullOuts = new List<(Fk Fk, string Where)>();          // UPDATE C SET col = NULL WHERE ...
        var abortChecks = new List<(Fk Fk, string Where, string Why)>(); // có dòng nào → dừng
        var processed = new HashSet<(string, string, string, string)>();
        bool changed;
        do
        {
            changed = false;
            foreach (var fk in fks)
            {
                if (!crit.ContainsKey(fk.Parent)) continue;
                if (!processed.Add((fk.Child, fk.ChildCol, fk.Parent, fk.ParentCol))) continue;
                if (fk.MultiColumn)
                    throw new ResetBlockedException($"Khóa ngoại nhiều cột {fk.Child} → {fk.Parent} chưa hỗ trợ.");

                var refSql = $"t.\"{fk.ChildCol}\" IN (SELECT k FROM {KeyTemp(fk.Parent, fk.ParentCol)})";
                own.TryGetValue(fk.Child, out var childOwn);
                var notOwn = childOwn == null ? refSql : $"{refSql} AND NOT ({childOwn})";

                if (!fk.NotNull)
                {
                    nullOuts.Add((fk, notOwn));
                    continue;
                }

                if (MustNotLoseRows.Contains(fk.Child) || fk.Child == UsersTable)
                {
                    abortChecks.Add((fk, notOwn, $"{fk.Child}.{fk.ChildCol} (bắt buộc) trỏ tới {fk.Parent} sẽ bị xóa"));
                    continue;
                }

                if (storeTables.Contains(fk.Child))
                {
                    abortChecks.Add((fk,
                        $"{refSql} AND t.\"StoreId\" IS NOT NULL AND t.\"StoreId\" <> @sid",
                        $"dòng {fk.Child} của cửa hàng KHÁC trỏ tới {fk.Parent} của cửa hàng này"));
                }

                if (!crit.TryGetValue(fk.Child, out var list))
                {
                    list = [];
                    crit[fk.Child] = list;
                    changed = true;
                }
                list.Add(refSql);
            }
        } while (changed);

        string Where(string table) => string.Join(" OR ", crit[table].Select(c => $"({c})"));

        // ---- 3. Gom khóa các dòng sẽ xóa (lặp tới điểm dừng vì tiêu chí con phụ thuộc bảng tạm cha) ----
        foreach (var ((table, col), name) in keyTemp)
        {
            await Exec($"CREATE TEMP TABLE {name} ON COMMIT DROP AS SELECT \"{col}\" AS k FROM \"{table}\" WHERE FALSE");
            await Exec($"CREATE INDEX ON {name} (k)");
        }
        for (var pass = 0; ; pass++)
        {
            if (pass > 50) throw new ResetBlockedException("Không hội tụ khi gom dòng cần xóa.");
            long added = 0;
            foreach (var ((table, col), name) in keyTemp)
            {
                added += await Exec(
                    $"INSERT INTO {name} (k) SELECT DISTINCT t.\"{col}\" FROM \"{table}\" t " +
                    $"WHERE ({Where(table)}) AND t.\"{col}\" IS NOT NULL " +
                    $"AND NOT EXISTS (SELECT 1 FROM {name} x WHERE x.k = t.\"{col}\")");
            }
            if (added == 0) break;
        }

        // ---- 4. Chặn nếu đụng dữ liệu không được mất / cửa hàng khác ----
        foreach (var (fk, where, why) in abortChecks)
        {
            var n = await Scalar($"SELECT COUNT(*) FROM \"{fk.Child}\" t WHERE {where}");
            if (n > 0) throw new ResetBlockedException($"Dừng, không xóa gì: {n} {why}.");
        }

        var detached = new Dictionary<string, long>(StringComparer.Ordinal);
        var deleted = new Dictionary<string, long>(StringComparer.Ordinal);

        // ---- 5. Gỡ liên kết (cột cho phép NULL) ở dòng được giữ ----
        foreach (var (fk, where) in nullOuts)
        {
            // chỉ dòng được GIỮ; dòng sắp bị xóa thì khỏi gỡ
            var keptOnly = crit.ContainsKey(fk.Child) ? $"{where} AND NOT ({Where(fk.Child)})" : where;
            var n = await Exec($"UPDATE \"{fk.Child}\" t SET \"{fk.ChildCol}\" = NULL WHERE {keptOnly}");
            if (n > 0) detached[fk.Child] = detached.GetValueOrDefault(fk.Child) + n;
        }

        // ---- 6. Thứ tự xóa: bảng con trước bảng cha ----
        var targets = crit.Keys.ToHashSet(StringComparer.Ordinal);
        var edges = fks.Where(f => targets.Contains(f.Child) && targets.Contains(f.Parent)).ToList();
        var order = new List<string>();
        var remaining = new HashSet<string>(targets, StringComparer.Ordinal);
        var activeEdges = new List<Fk>(edges);
        while (remaining.Count > 0)
        {
            // bảng không còn bảng con nào chưa xóa trỏ vào (bỏ qua tự tham chiếu NOT NULL — một lệnh DELETE lo được)
            var ready = remaining
                .Where(t => !activeEdges.Any(e => e.Parent == t && e.Child != t && remaining.Contains(e.Child)))
                .OrderBy(t => t, StringComparer.Ordinal)
                .ToList();
            if (ready.Count == 0)
            {
                // vòng: cắt một cạnh cho phép NULL bằng cách gỡ liên kết trên các dòng sắp xóa
                var cut = activeEdges.FirstOrDefault(e => !e.NotNull && remaining.Contains(e.Child) && remaining.Contains(e.Parent));
                if (cut == null)
                {
                    order.AddRange(remaining.OrderBy(t => t, StringComparer.Ordinal));
                    break;
                }
                await Exec($"UPDATE \"{cut.Child}\" t SET \"{cut.ChildCol}\" = NULL WHERE ({Where(cut.Child)}) AND t.\"{cut.ChildCol}\" IS NOT NULL");
                activeEdges.Remove(cut);
                continue;
            }
            foreach (var t in ready)
            {
                order.Add(t);
                remaining.Remove(t);
            }
        }

        // Tự tham chiếu cho phép NULL (danh mục cha/con, quản lý...) gỡ trước để một lệnh xóa không vướng.
        foreach (var e in edges.Where(e => e.Child == e.Parent && !e.NotNull))
            await Exec($"UPDATE \"{e.Child}\" t SET \"{e.ChildCol}\" = NULL WHERE ({Where(e.Child)}) AND t.\"{e.ChildCol}\" IS NOT NULL");

        foreach (var t in order)
        {
            var n = await Exec($"DELETE FROM \"{t}\" t WHERE {Where(t)}");
            if (n > 0) deleted[t] = n;
        }

        // ---- 7. Dọn tham chiếu không có khóa ngoại ở dòng được giữ ----
        await Exec("""UPDATE "Departments" SET "DirectEmployeeCount" = 0, "TotalEmployeeCount" = 0 WHERE "StoreId" = @sid""");
        await ExecIfColumn(conn, dbTx, storeId, "PosServiceResources", "DefaultServiceProductId",
            """UPDATE "PosServiceResources" t SET "DefaultServiceProductId" = NULL WHERE t."StoreId" = @sid AND t."DefaultServiceProductId" IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "PosProducts" p WHERE p."Id" = t."DefaultServiceProductId")""", ct);

        // Trợ lý: giữ điều cửa hàng đã dạy, bỏ tên gọi riêng của món đã bị xóa.
        await ExecIfColumn(conn, dbTx, storeId, "AiStoreMemories", "TargetId",
            """DELETE FROM "AiStoreMemories" t WHERE t."StoreId" = @sid AND t."Kind" = 'alias' AND NOT EXISTS (SELECT 1 FROM "PosProducts" p WHERE p."Id" = t."TargetId")""", ct);

        // Đăng xuất mọi phiên của cửa hàng để máy POS / app tải lại danh mục trống, không đẩy đơn offline cũ lên.
        await Exec("""DELETE FROM "UserRefreshTokens" WHERE "ApplicationUserId" IN (SELECT "Id" FROM "AspNetUsers" WHERE "StoreId" = @sid)""");
        await Exec("""UPDATE "AspNetUsers" SET "SecurityStamp" = md5(random()::text || "Id"::text) WHERE "StoreId" = @sid""");
        await Exec("""UPDATE "Stores" SET "SessionsRevokedAt" = now() AT TIME ZONE 'utc', "UpdatedAt" = now() AT TIME ZONE 'utc' WHERE "Id" = @sid""");

        var tables = order
            .Concat(detached.Keys)
            .Distinct(StringComparer.Ordinal)
            .Select(t => new TableCount(t, deleted.GetValueOrDefault(t), detached.GetValueOrDefault(t)))
            .Where(x => x.Deleted > 0 || x.Detached > 0)
            .OrderByDescending(x => x.Deleted)
            .ThenBy(x => x.Table, StringComparer.Ordinal)
            .ToList();

        var result = new ResetResult(
            dryRun,
            keepSettings,
            tables,
            tables.Sum(x => x.Deleted),
            keptUsers.Count,
            keep.Where(storeTables.Contains).OrderBy(x => x, StringComparer.Ordinal).ToList());

        if (dryRun)
        {
            await tx.RollbackAsync(ct);
        }
        else
        {
            await tx.CommitAsync(ct);
            logger.LogWarning(
                "Store data reset {StoreId}: keepSettings={KeepSettings}, deleted={Total} rows in {Tables} tables, kept {Users} accounts",
                storeId, keepSettings, result.TotalDeleted, tables.Count(x => x.Deleted > 0), keptUsers.Count);
        }

        return result;
    }

    private static async Task ExecIfColumn(NpgsqlConnection conn, NpgsqlTransaction tx, Guid storeId,
        string table, string column, string sql, CancellationToken ct)
    {
        await using var check = new NpgsqlCommand(
            "SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = @t AND column_name = @c",
            conn, tx);
        check.Parameters.AddWithValue("t", table);
        check.Parameters.AddWithValue("c", column);
        if (await check.ExecuteScalarAsync(ct) == null) return;
        await using var cmd = new NpgsqlCommand(sql, conn, tx);
        cmd.Parameters.AddWithValue("sid", storeId);
        await cmd.ExecuteNonQueryAsync(ct);
    }
}
