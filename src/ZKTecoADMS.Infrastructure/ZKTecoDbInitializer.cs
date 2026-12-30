using System.Reflection;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Helpers;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Infrastructure;

public class ZKTecoDbInitializer(
    ZKTecoDbContext context,
    ILogger<ZKTecoDbInitializer> logger,
    UserManager<ApplicationUser> userManager,
    RoleManager<IdentityRole<Guid>> roleManager
)
{
    // Known GUIDs from init_data.sql for consistency
    private Guid ManagerUserId = Guid.Parse("698ba485-023f-4cf8-8439-99e7d04c459a");
    public async Task InitialiseAsync()
    {
        try
        {
            if (context.Database.IsNpgsql())
            {
                // Kết nối của API tự bỏ cuộc sau 30 giây chờ khóa (DbConnectionDefaults). Lệnh sửa bảng ở đây thì phải chờ tới
                // cùng như trước: hỏng giữa chừng chỉ ghi nhật ký rồi chạy tiếp, bảng sẽ thiếu cột. Giữ kết nối mở tới khi
                // khởi tạo xong (hết scope) để thiết lập này có tác dụng cho mọi lệnh bên dưới.
                await context.Database.OpenConnectionAsync();
                await context.Database.ExecuteSqlRawAsync("SET lock_timeout = 0");

                // DB trống (cài mới / dựng lại server): 45 migration EF chỉ có schema đời đầu, phần lớn bảng POS
                // từng được thêm tay trên server → Migrate trên DB rỗng ra schema thiếu. Dựng thẳng theo model
                // rồi ghi lịch sử migration để các lần sau không chạy lại.
                if (await IsEmptyDatabaseAsync())
                {
                    logger.LogInformation("Empty database: creating schema from the EF model.");
                    await context.Database.EnsureCreatedAsync();
                    await MarkAllMigrationsAppliedAsync();
                }

                // Check if there are any pending migrations
                var pendingMigrations = await context.Database.GetPendingMigrationsAsync();

                if (pendingMigrations.Any())
                {
                    logger.LogInformation("Applying {Count} pending migrations...", pendingMigrations.Count());
                    try
                    {
                        await context.Database.MigrateAsync();
                        logger.LogInformation("Migrations applied successfully.");
                    }
                    catch (Exception migrationEx)
                    {
                        logger.LogWarning(migrationEx, "Skipping automatic migration because an existing migration failed. Continuing with targeted schema bootstrap.");
                    }
                }
                else
                {
                    logger.LogInformation("Database is up to date. No pending migrations.");
                }

                try
                {
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"ServicePackages\" ADD COLUMN IF NOT EXISTS \"DataRetentionJson\" text NOT NULL DEFAULT '{{}}';");
                }
                catch (Exception retentionEx)
                {
                    logger.LogError(retentionEx, "Could not add ServicePackages.DataRetentionJson");
                }

                try
                {
                    // Mã làm mới liền trước (mạng rớt lúc đang đổi mã) — đăng nhập và làm mới phiên đều đọc cột này.
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"UserRefreshTokens\" ADD COLUMN IF NOT EXISTS \"PreviousRefreshToken\" text NULL;");
                }
                catch (Exception prevTokenEx)
                {
                    logger.LogError(prevTokenEx, "Could not add UserRefreshTokens.PreviousRefreshToken");
                }

                try
                {
                    // Refresh token: 1 tài khoản nhiều phiên (mỗi máy một dòng) — bỏ chỉ mục duy nhất của quan hệ 1-1 cũ.
                    await context.Database.ExecuteSqlRawAsync(
                        "DROP INDEX IF EXISTS \"IX_UserRefreshTokens_ApplicationUserId\";");
                    await context.Database.ExecuteSqlRawAsync(
                        "CREATE INDEX IF NOT EXISTS \"IX_UserRefreshTokens_ApplicationUserId\" ON \"UserRefreshTokens\" (\"ApplicationUserId\");");
                    await context.Database.ExecuteSqlRawAsync(
                        "CREATE INDEX IF NOT EXISTS \"IX_UserRefreshTokens_RefreshToken\" ON \"UserRefreshTokens\" (\"RefreshToken\");");
                }
                catch (Exception tokenIdxEx)
                {
                    logger.LogError(tokenIdxEx, "Could not convert UserRefreshTokens to multi-session");
                }

                try
                {
                    // Ai khóa / ngừng cửa hàng, chức danh riêng của tài khoản. Thiếu cột là đăng nhập và mọi truy vấn bảng
                    // Stores đổ lỗi (scripts/add_store_lock_owner.sql).
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"Stores\" ADD COLUMN IF NOT EXISTS \"LockedByRole\" text NULL; " +
                        "ALTER TABLE \"Stores\" ADD COLUMN IF NOT EXISTS \"DeactivatedByRole\" text NULL; " +
                        "ALTER TABLE \"AspNetUsers\" ADD COLUMN IF NOT EXISTS \"PermissionRole\" text NULL;");
                }
                catch (Exception lockOwnerEx)
                {
                    logger.LogError(lockOwnerEx, "Could not add Stores.LockedByRole / DeactivatedByRole / AspNetUsers.PermissionRole");
                }

                try
                {
                    // Tên đăng nhập duy nhất theo từng cửa hàng. Cơ sở dữ liệu nào chưa chạy tay tệp SQL thì tạo Super Admin / đại lý
                    // bằng email của một chủ cửa hàng, hay cửa hàng thứ hai tạo «thungan», đều vấp chỉ mục cũ và lỗi 500.
                    await context.Database.ExecuteSqlRawAsync(Migrations.UserNamePerStore.UpSql);
                }
                catch (Exception userNameIdxEx)
                {
                    logger.LogError(userNameIdxEx, "Could not convert AspNetUsers.UserNameIndex to per-store");
                }

                try
                {
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"Stores\" ADD COLUMN IF NOT EXISTS \"SessionsRevokedAt\" timestamp without time zone NULL;");
                }
                catch (Exception sessionEx)
                {
                    logger.LogError(sessionEx, "Could not add Stores.SessionsRevokedAt");
                }

                try
                {
                    // Giờ mở cửa theo thứ của chi nhánh (trợ lý AI chia ca theo giờ hoạt động).
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"Branches\" ADD COLUMN IF NOT EXISTS \"WeeklyHoursJson\" character varying(1000) NULL;");
                }
                catch (Exception weeklyEx)
                {
                    logger.LogError(weeklyEx, "Could not add Branches.WeeklyHoursJson");
                }

                try
                {
                    // Múi giờ nơi đặt máy chấm công (phút lệch UTC; NULL = Việt Nam). Thiếu cột này là
                    // MỌI truy vấn bảng Devices đổ lỗi, mà MigrateAsync ở trên có thể đã bị bỏ qua.
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"Devices\" ADD COLUMN IF NOT EXISTS \"TimeZoneMinutes\" integer NULL;");
                }
                catch (Exception deviceTzEx)
                {
                    logger.LogError(deviceTzEx, "Could not add Devices.TimeZoneMinutes");
                }

                try
                {
                    // Lô mã quét đã cộng vào phiếu kiểm kho (chống cộng đôi khi máy gửi lại). Thiếu cột là mọi
                    // truy vấn PosStockCounts đổ lỗi (scripts/add_stock_count_scan_batch_ids.sql).
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosStockCounts\" ADD COLUMN IF NOT EXISTS \"ScanBatchIds\" text NULL;");
                }
                catch (Exception scanBatchEx)
                {
                    logger.LogError(scanBatchEx, "Could not add PosStockCounts.ScanBatchIds");
                }

                try
                {
                    // Phiếu kiểm mù (nhân viên không thấy tồn sổ / chênh lệch). Thiếu cột là mọi truy vấn
                    // PosStockCounts đổ lỗi (scripts/add_stock_count_is_blind.sql).
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosStockCounts\" ADD COLUMN IF NOT EXISTS \"IsBlind\" boolean NOT NULL DEFAULT false;");
                }
                catch (Exception blindEx)
                {
                    logger.LogError(blindEx, "Could not add PosStockCounts.IsBlind");
                }

                try
                {
                    // Mã cửa hàng cũ sau khi Super Admin đổi mã. Thiếu cột là MỌI truy vấn bảng Stores đổ lỗi
                    // (scripts/add_store_previous_codes.sql).
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"Stores\" ADD COLUMN IF NOT EXISTS \"PreviousCodes\" text NULL;");
                }
                catch (Exception prevCodesEx)
                {
                    logger.LogError(prevCodesEx, "Could not add Stores.PreviousCodes");
                }

                try
                {
                    // Mã chống trùng (trả hàng / thu nợ / trừ buổi), lựa chọn thuế của đơn, hình thức trả NCC của phiếu
                    // nhập tạm. Thiếu cột là mọi truy vấn các bảng này đổ lỗi
                    // (scripts/add_pos_request_ids_and_doc_choices.sql).
                    foreach (var sql in new[]
                    {
                        "ALTER TABLE \"PosSaleReturnLines\" ADD COLUMN IF NOT EXISTS \"ClientRequestId\" character varying(80) NULL;",
                        "ALTER TABLE \"PosCustomerPayments\" ADD COLUMN IF NOT EXISTS \"ClientRequestId\" character varying(80) NULL;",
                        "ALTER TABLE \"PosCustomerSessionTransactions\" ADD COLUMN IF NOT EXISTS \"ClientRequestId\" character varying(80) NULL;",
                        "CREATE INDEX IF NOT EXISTS \"IX_PosSaleReturnLines_SaleOrderId_ClientRequestId\" ON \"PosSaleReturnLines\" (\"SaleOrderId\", \"ClientRequestId\") WHERE \"ClientRequestId\" IS NOT NULL;",
                        "CREATE UNIQUE INDEX IF NOT EXISTS \"IX_PosCustomerPayments_StoreId_ClientRequestId\" ON \"PosCustomerPayments\" (\"StoreId\", \"ClientRequestId\") WHERE \"ClientRequestId\" IS NOT NULL;",
                        "CREATE UNIQUE INDEX IF NOT EXISTS \"IX_PosCustomerSessionTransactions_StoreId_ClientRequestId\" ON \"PosCustomerSessionTransactions\" (\"StoreId\", \"ClientRequestId\") WHERE \"ClientRequestId\" IS NOT NULL;",
                        "ALTER TABLE \"PosSaleOrders\" ADD COLUMN IF NOT EXISTS \"OrderVatExempt\" boolean NOT NULL DEFAULT false;",
                        "ALTER TABLE \"PosSaleOrders\" ADD COLUMN IF NOT EXISTS \"OrderVatRate\" numeric(5,2) NULL;",
                        "ALTER TABLE \"PosStockReceipts\" ADD COLUMN IF NOT EXISTS \"PaymentMethod\" character varying(50) NULL;",
                    })
                        await context.Database.ExecuteSqlRawAsync(sql);
                }
                catch (Exception reqIdEx)
                {
                    logger.LogError(reqIdEx, "Could not add POS ClientRequestId / order VAT choice / receipt payment method columns");
                }

                try
                {
                    // Phụ thu, giảm giá theo % của từng đơn và từng dòng món. Thiếu cột là mọi truy vấn đơn hàng đổ lỗi
                    // (scripts/add_pos_sale_surcharge_percent.sql, add_pos_sale_discount_percent.sql).
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosSaleOrders\" ADD COLUMN IF NOT EXISTS \"SurchargePercent\" numeric(9,4) NULL, ADD COLUMN IF NOT EXISTS \"DiscountPercent\" numeric(9,4) NULL;");
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosSaleOrderLines\" ADD COLUMN IF NOT EXISTS \"DiscountPercent\" numeric(9,4) NULL;");
                }
                catch (Exception percentEx)
                {
                    logger.LogError(percentEx, "Could not add PosSaleOrders.SurchargePercent / DiscountPercent, PosSaleOrderLines.DiscountPercent");
                }

                try
                {
                    // Máy in theo chi nhánh + mã máy in kiểu KiotViet (scripts/add_pos_printer_branch_slots.sql).
                    foreach (var sql in new[]
                    {
                        "ALTER TABLE \"PosStorePrinters\" ADD COLUMN IF NOT EXISTS \"BranchId\" uuid NULL;",
                        "ALTER TABLE \"PosStorePrinters\" ADD COLUMN IF NOT EXISTS \"SlotCode\" character varying(32) NULL;",
                        "ALTER TABLE \"PosProducts\" ADD COLUMN IF NOT EXISTS \"PrinterSlotCodes\" character varying(100) NULL;",
                        "ALTER TABLE \"PosPrintJobs\" ADD COLUMN IF NOT EXISTS \"BranchId\" uuid NULL;",
                        "CREATE INDEX IF NOT EXISTS \"IX_PosPrintJobs_StoreId_BranchId\" ON \"PosPrintJobs\" (\"StoreId\", \"BranchId\") WHERE \"BranchId\" IS NOT NULL;",
                    })
                        await context.Database.ExecuteSqlRawAsync(sql);
                }
                catch (Exception slotEx)
                {
                    logger.LogError(slotEx, "Could not add printer branch / slot code columns");
                }

                try
                {
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosProducts\" ADD COLUMN IF NOT EXISTS \"AllowAreaQty\" boolean NOT NULL DEFAULT false;");
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosProducts\" ADD COLUMN IF NOT EXISTS \"AllowAreaLength\" boolean NOT NULL DEFAULT true;");
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosProducts\" ADD COLUMN IF NOT EXISTS \"AllowAreaWidth\" boolean NOT NULL DEFAULT true;");
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosProducts\" ADD COLUMN IF NOT EXISTS \"AllowAreaHeight\" boolean NOT NULL DEFAULT true;");
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosProducts\" ADD COLUMN IF NOT EXISTS \"AreaQuickSizes\" character varying(300) NULL;");
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosStoreCommercialProfiles\" ADD COLUMN IF NOT EXISTS \"StampPngBase64\" text NULL;");
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosStoreCommercialProfiles\" ADD COLUMN IF NOT EXISTS \"LogoPngBase64\" text NULL;");
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosStoreCommercialProfiles\" ADD COLUMN IF NOT EXISTS \"DefaultTerms\" text NULL;");
                    await context.Database.ExecuteSqlRawAsync(
                        "ALTER TABLE \"PosStoreCommercialProfiles\" ADD COLUMN IF NOT EXISTS \"WarrantyPolicy\" text NULL;");
                }
                catch (Exception areaQtyEx)
                {
                    logger.LogError(areaQtyEx, "Could not add PosProducts.AllowAreaQty");
                }

                await context.Database.ExecuteSqlRawAsync(
                    "ALTER TABLE \"Employees\" ADD COLUMN IF NOT EXISTS \"DirectManagerEmployeeId\" uuid NULL;");

                await context.Database.ExecuteSqlRawAsync(
                    "ALTER TABLE \"Leaves\" ADD COLUMN IF NOT EXISTS \"EmployeeId\" uuid NULL;");

                await context.Database.ExecuteSqlRawAsync(
                    "ALTER TABLE \"Employees\" ADD COLUMN IF NOT EXISTS \"ContractEndDate\" timestamp without time zone NULL;");

                await context.Database.ExecuteSqlRawAsync(
                    "ALTER TABLE \"Departments\" ADD COLUMN IF NOT EXISTS \"Positions\" VARCHAR(2000);");

                // Fingerprint/face push commands exceed varchar(1000).
                await context.Database.ExecuteSqlRawAsync(
                    "ALTER TABLE \"DeviceCommands\" ALTER COLUMN \"Command\" TYPE text;");

                // Máy Hikvision đẩy sự kiện vào /hik/event/{token} chứ không qua /iclock:
                // Brand phân biệt hãng (0 = ZKTeco cho toàn bộ máy cũ), EventToken là khóa trong URL.
                try
                {
                    await context.Database.ExecuteSqlRawAsync(@"
                        ALTER TABLE ""Devices"" ADD COLUMN IF NOT EXISTS ""Brand"" integer NOT NULL DEFAULT 0;
                        ALTER TABLE ""Devices"" ADD COLUMN IF NOT EXISTS ""EventToken"" character varying(64) NULL;
                        CREATE UNIQUE INDEX IF NOT EXISTS ""IX_Devices_EventToken""
                            ON ""Devices"" (""EventToken"") WHERE ""EventToken"" IS NOT NULL;
                    ");
                }
                catch (Exception hikEx)
                {
                    logger.LogError(hikEx, "Could not add Devices.Brand / Devices.EventToken");
                }

                // Isolated from the giant POS bootstrap batch below: one missing table
                // (e.g. PosServiceResources) used to roll back this entire script, which
                // left SuperAdmin "gói dịch vụ" / store login 500 on a fresh server.
                await context.Database.ExecuteSqlRawAsync(@"
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""MaxAccessDevices"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""AllowWeb"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""AllowMobile"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""MaxBranches"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""AllowFcm"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""AllowedFcmCategories"" text NOT NULL DEFAULT '[]';
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""IsPublic"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""DataRetentionJson"" text NOT NULL DEFAULT '{{}}';
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""Province"" character varying(120) NULL;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""MaxAccessDevices"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""AllowWeb"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""AllowMobile"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""MaxBranches"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""AllowFcm"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""AllowedFcmCategories"" text NOT NULL DEFAULT '[]';
                    ALTER TABLE ""Agents"" ADD COLUMN IF NOT EXISTS ""RenewalDayBalance"" integer NOT NULL DEFAULT 0;
                ");

                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""StoreAccessDevices"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""UserId"" uuid NULL,
                        ""DeviceKey"" character varying(80) NOT NULL,
                        ""Platform"" character varying(20) NOT NULL DEFAULT 'web',
                        ""DeviceName"" character varying(200) NULL,
                        ""LastSeenAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_StoreAccessDevices"" PRIMARY KEY (""Id"")
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_StoreAccessDevices_Store_DeviceKey""
                        ON ""StoreAccessDevices"" (""StoreId"", ""DeviceKey"");

                    CREATE TABLE IF NOT EXISTS ""ServerMetricSamples"" (
                        ""Id"" uuid NOT NULL,
                        ""SampledAt"" timestamp without time zone NOT NULL,
                        ""CpuPercent"" double precision NOT NULL,
                        ""RamPercent"" double precision NOT NULL,
                        ""RamUsedMb"" bigint NOT NULL DEFAULT 0,
                        ""RamTotalMb"" bigint NOT NULL DEFAULT 0,
                        ""ProcessWorkingSetMb"" bigint NOT NULL DEFAULT 0,
                        ""Source"" character varying(20) NOT NULL DEFAULT 'unknown',
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        CONSTRAINT ""PK_ServerMetricSamples"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_ServerMetricSamples_SampledAt""
                        ON ""ServerMetricSamples"" (""SampledAt"");
                ");

                await ApplyCompleteSchemaPatchAsync();
                await ApplyComboPackStockDefaultOffOnceAsync();

                await context.Database.ExecuteSqlRawAsync(@"
                    ALTER TABLE ""Holidays"" ADD COLUMN IF NOT EXISTS ""EmployeeIds"" TEXT;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""SaleQuickNotesJson"" character varying(4000);
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""VatRate"" numeric(5,2) NOT NULL DEFAULT 8;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""VatExempt"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""SupplierId"" uuid NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""DefaultPrinterId"" uuid NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""DefaultLabelPrinterId"" uuid NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""WarrantyMonths"" integer NULL;
                    ALTER TABLE ""PosQuoteLines"" ADD COLUMN IF NOT EXISTS ""WarrantyMonths"" integer NULL;
                    ALTER TABLE ""PosQuoteLines"" ADD COLUMN IF NOT EXISTS ""Length"" numeric(18,4) NULL;
                    ALTER TABLE ""PosQuoteLines"" ADD COLUMN IF NOT EXISTS ""Width"" numeric(18,4) NULL;
                    ALTER TABLE ""PosQuoteLines"" ADD COLUMN IF NOT EXISTS ""Height"" numeric(18,4) NULL;
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""PaymentMethod"" character varying(100) NULL;
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""DepositAmount"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""DepositPercent"" numeric(5,2) NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""RequiresSerial"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""TrackExpiry"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""ExpiryWarningDays"" integer NOT NULL DEFAULT 30;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""ServiceBillingMode"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""MinBillMinutes"" integer NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""BillRoundMinutes"" integer NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""DefaultDurationMinutes"" integer NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""GraceMinutes"" integer NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""RoundAfterMinutes"" integer NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""OpeningFee"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""OpeningMinutes"" integer NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""SessionPackCount"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""SessionPackValidDays"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""IsTopping"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowToppings"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AutoOpenToppingPopup"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""ShowComboComponentsOnSell"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowDecimalQty"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowAreaQty"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowAreaLength"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowAreaWidth"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowAreaHeight"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AreaQuickSizes"" character varying(300) NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""SortOrder"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""LengthCm"" numeric(18,2) NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""WidthCm"" numeric(18,2) NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""HeightCm"" numeric(18,2) NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""DailySoldOutOn"" timestamp without time zone NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""CommissionMode"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""CommissionPercent"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""CommissionFixed"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""ComboTrackStock"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""ToppingTrackStock"" boolean NOT NULL DEFAULT true;
                    DO $$
                    BEGIN
                        IF EXISTS (
                            SELECT 1 FROM information_schema.tables
                            WHERE table_schema = 'public' AND table_name = 'PosProductComboLines'
                        ) AND NOT EXISTS (
                            SELECT 1 FROM information_schema.columns
                            WHERE table_schema = 'public' AND table_name = 'PosProductComboLines'
                              AND column_name = 'TrackStock'
                        ) THEN
                            ALTER TABLE ""PosProductComboLines"" ADD COLUMN ""TrackStock"" boolean NOT NULL DEFAULT true;
                            UPDATE ""PosProductComboLines"" l
                            SET ""TrackStock"" = false
                            FROM ""PosProducts"" p
                            WHERE l.""ComponentProductId"" = p.""Id"" AND p.""ProductType"" = 1;
                        END IF;
                    END $$;
                    CREATE TABLE IF NOT EXISTS ""PosQuotes"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteNo"" character varying(30) NOT NULL DEFAULT '',
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""CustomerId"" uuid NULL,
                        ""CustomerName"" character varying(200) NULL,
                        ""CustomerPhone"" character varying(50) NULL,
                        ""CustomerAddress"" character varying(500) NULL,
                        ""ValidUntil"" timestamp without time zone NULL,
                        ""IssuedAt"" timestamp without time zone NULL,
                        ""IssuedBy"" character varying(200) NULL,
                        ""SubTotal"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Discount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""VatAmount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Total"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Note"" character varying(1000) NULL,
                        ""Terms"" character varying(2000) NULL,
                        ""PrintTemplateId"" uuid NULL,
                        ""Revision"" integer NOT NULL DEFAULT 1,
                        ""QuotedBy"" character varying(200) NULL,
                        ""QuotedByEmployeeId"" uuid NULL,
                        CONSTRAINT ""PK_PosQuotes"" PRIMARY KEY (""Id"")
                    );
                    CREATE TABLE IF NOT EXISTS ""PosQuoteLines"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteId"" uuid NOT NULL,
                        ""ProductId"" uuid NULL,
                        ""ProductCode"" character varying(50) NULL,
                        ""ProductName"" character varying(500) NOT NULL DEFAULT '',
                        ""UnitName"" character varying(100) NULL,
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 1,
                        ""UnitPrice"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""DiscountAmount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""VatRate"" numeric(5,2) NOT NULL DEFAULT 0,
                        ""LineTotal"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""LineNote"" character varying(500) NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        CONSTRAINT ""PK_PosQuoteLines"" PRIMARY KEY (""Id"")
                    );
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""CommercialStage"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""VatMode"" character varying(20) NOT NULL DEFAULT 'per_item';
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""VatPercent"" numeric(5,2) NULL;
                    ALTER TABLE ""PosStockIssues"" ADD COLUMN IF NOT EXISTS ""QuoteId"" uuid NULL;
                    CREATE TABLE IF NOT EXISTS ""PosQuoteDocuments"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteId"" uuid NOT NULL,
                        ""Kind"" integer NOT NULL DEFAULT 0,
                        ""DocNo"" character varying(30) NOT NULL DEFAULT '',
                        ""Title"" character varying(200) NOT NULL DEFAULT '',
                        ""HtmlContent"" text NOT NULL DEFAULT '',
                        ""Note"" character varying(1000) NULL,
                        ""IssuedAt"" timestamp without time zone NULL,
                        ""IssuedBy"" character varying(200) NULL,
                        ""PrintTemplateId"" uuid NULL,
                        ""StockIssueId"" uuid NULL,
                        CONSTRAINT ""PK_PosQuoteDocuments"" PRIMARY KEY (""Id"")
                    );
                    CREATE TABLE IF NOT EXISTS ""PosQuoteActivities"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteId"" uuid NOT NULL,
                        ""Kind"" character varying(30) NOT NULL DEFAULT 'Note',
                        ""Content"" character varying(2000) NOT NULL DEFAULT '',
                        ""NextFollowUpAt"" timestamp without time zone NULL,
                        ""EmployeeId"" uuid NULL,
                        CONSTRAINT ""PK_PosQuoteActivities"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosQuoteActivities_QuoteId"" ON ""PosQuoteActivities"" (""QuoteId"");
                    ALTER TABLE ""PosQuoteActivities"" ADD COLUMN IF NOT EXISTS ""PotentialScore"" integer NULL;
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""PotentialScore"" integer NULL;
                    CREATE INDEX IF NOT EXISTS ""IX_PosQuotes_Store_QuotedByEmp"" ON ""PosQuotes"" (""StoreId"", ""QuotedByEmployeeId"");
                    CREATE TABLE IF NOT EXISTS ""PosStoreCommercialProfiles"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""CompanyName"" character varying(300) NULL,
                        ""TaxCode"" character varying(30) NULL,
                        ""Address"" character varying(500) NULL,
                        ""Phone"" character varying(50) NULL,
                        ""Email"" character varying(200) NULL,
                        ""BankAccountNumber"" character varying(50) NULL,
                        ""BankName"" character varying(200) NULL,
                        ""BankAccountHolder"" character varying(200) NULL,
                        ""LegalRepresentative"" character varying(200) NULL,
                        ""LegalTitle"" character varying(100) NULL,
                        CONSTRAINT ""PK_PosStoreCommercialProfiles"" PRIMARY KEY (""Id"")
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosStoreCommercialProfiles_StoreId""
                        ON ""PosStoreCommercialProfiles"" (""StoreId"");
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""EnableStaffCommission"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""RequireStaffOnService"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""AssignedEmployeeId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""StaffAssignmentsJson"" text NULL;
                    ALTER TABLE ""PosCustomerSessionTransactions"" ADD COLUMN IF NOT EXISTS ""EmployeeId"" uuid NULL;
                    ALTER TABLE ""PosCustomerSessionTransactions"" ADD COLUMN IF NOT EXISTS ""EmployeeName"" character varying(200) NULL;
                    ALTER TABLE ""PosCustomerSessionTransactions"" ADD COLUMN IF NOT EXISTS ""UsedAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""SaleDate"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""SoldBy"" character varying(200) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""SoldByEmployeeId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""SalesChannel"" character varying(100) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""PriceListName"" character varying(100) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""PrintCount"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""LastPrintedAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""CustomerId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""IsDelivery"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryAddress"" character varying(500) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryPhone"" character varying(50) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryPartner"" character varying(100) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryDate"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryStatus"" character varying(50) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""VoucherId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""VoucherCode"" character varying(50) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""VoucherDiscount"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""PointsRedeemed"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""PointsDiscount"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""PointsEarned"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""ServiceResourceId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""ResourceSessionId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""ServiceStartedAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""ServiceEndedAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""LockVersion"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""LockedByUserId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""LockedByEmployeeId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""LockedByDisplayName"" character varying(200) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""LockedByDeviceId"" character varying(80) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""LockedByDeviceName"" character varying(120) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""LockedAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""LockExpiresAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""InvoiceSlot"" integer NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""VatAmount"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""SurchargeAmount"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryFee"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""PriceListId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""SplitFromOrderId"" uuid NULL;
                    ALTER TABLE ""PosProductCategories"" ADD COLUMN IF NOT EXISTS ""DefaultPrinterId"" uuid NULL;
                    ALTER TABLE ""PosProductCategories"" ADD COLUMN IF NOT EXISTS ""DefaultLabelPrinterId"" uuid NULL;
                    ALTER TABLE ""PosSuppliers"" ADD COLUMN IF NOT EXISTS ""SupplierCode"" character varying(30) NOT NULL DEFAULT '';
                    ALTER TABLE ""PosSuppliers"" ADD COLUMN IF NOT EXISTS ""Province"" character varying(100) NULL;
                    ALTER TABLE ""PosSuppliers"" ADD COLUMN IF NOT EXISTS ""Ward"" character varying(100) NULL;
                    ALTER TABLE ""PosSuppliers"" ADD COLUMN IF NOT EXISTS ""GroupId"" uuid NULL;
                    ALTER TABLE ""PosSuppliers"" ADD COLUMN IF NOT EXISTS ""CompanyName"" character varying(200) NULL;
                    ALTER TABLE ""PosSuppliers"" ADD COLUMN IF NOT EXISTS ""TaxCode"" character varying(50) NULL;
                    ALTER TABLE ""PosSuppliers"" ADD COLUMN IF NOT EXISTS ""IdentityNo"" character varying(50) NULL;
                    ALTER TABLE ""PosSuppliers"" ADD COLUMN IF NOT EXISTS ""Note"" character varying(1000) NULL;
                    ALTER TABLE ""PosSuppliers"" ADD COLUMN IF NOT EXISTS ""TotalPurchase"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSuppliers"" ADD COLUMN IF NOT EXISTS ""CurrentDebt"" numeric(18,2) NOT NULL DEFAULT 0;
                ");

                await context.Database.ExecuteSqlRawAsync(@"
                    DO $$ BEGIN
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'PosStorePrinters') THEN
                            ALTER TABLE ""PosStorePrinters"" ADD COLUMN IF NOT EXISTS ""OpenCashDrawer"" boolean NOT NULL DEFAULT false;
                            ALTER TABLE ""PosStorePrinters"" ADD COLUMN IF NOT EXISTS ""OpenDrawerCashOnly"" boolean NOT NULL DEFAULT true;
                            ALTER TABLE ""PosStorePrinters"" ADD COLUMN IF NOT EXISTS ""BeepOnPrint"" boolean NOT NULL DEFAULT false;
                            ALTER TABLE ""PosStorePrinters"" ADD COLUMN IF NOT EXISTS ""IsDeviceLocal"" boolean NOT NULL DEFAULT false;
                            ALTER TABLE ""PosStorePrinters"" ADD COLUMN IF NOT EXISTS ""OwnerDeviceId"" character varying(64) NULL;
                            ALTER TABLE ""PosStorePrinters"" ADD COLUMN IF NOT EXISTS ""CutPerItem"" boolean NOT NULL DEFAULT false;
                            ALTER TABLE ""PosStorePrinters"" ADD COLUMN IF NOT EXISTS ""SharedFromPrinterId"" uuid NULL;
                        END IF;
                    END $$;
                ");

                // =============== Mobile Attendance Tables ===============
                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""MobileAttendanceSettings"" (
                        ""Id"" uuid NOT NULL DEFAULT gen_random_uuid(),
                        ""StoreId"" uuid NOT NULL,
                        ""EnableFaceId"" boolean NOT NULL DEFAULT true,
                        ""EnableGps"" boolean NOT NULL DEFAULT true,
                        ""EnableWifi"" boolean NOT NULL DEFAULT false,
                        ""EnableLivenessDetection"" boolean NOT NULL DEFAULT true,
                        ""VerificationMode"" VARCHAR(10) NOT NULL DEFAULT 'all',
                        ""GpsRadiusMeters"" integer NOT NULL DEFAULT 100,
                        ""MinFaceMatchScore"" double precision NOT NULL DEFAULT 80.0,
                        ""AutoApproveInRange"" boolean NOT NULL DEFAULT true,
                        ""AllowManualApproval"" boolean NOT NULL DEFAULT true,
                        ""MaxPhotosPerRegistration"" integer NOT NULL DEFAULT 5,
                        ""MaxPunchesPerDay"" integer NOT NULL DEFAULT 4,
                        ""RequirePhotoProof"" boolean NOT NULL DEFAULT false,
                        ""MinPunchIntervalMinutes"" integer NOT NULL DEFAULT 5,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""CreatedBy"" text,
                        ""UpdatedBy"" text,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""PK_MobileAttendanceSettings"" PRIMARY KEY (""Id""),
                        CONSTRAINT ""FK_MobileAttendanceSettings_Stores_StoreId"" FOREIGN KEY (""StoreId"") REFERENCES ""Stores"" (""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_MobileAttendanceSettings_StoreId"" ON ""MobileAttendanceSettings"" (""StoreId"");

                    CREATE TABLE IF NOT EXISTS ""MobileWorkLocations"" (
                        ""Id"" uuid NOT NULL DEFAULT gen_random_uuid(),
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(200) NOT NULL,
                        ""Address"" character varying(500) NOT NULL DEFAULT '',
                        ""Latitude"" double precision NOT NULL DEFAULT 0,
                        ""Longitude"" double precision NOT NULL DEFAULT 0,
                        ""Radius"" integer NOT NULL DEFAULT 100,
                        ""AutoApproveInRange"" boolean NOT NULL DEFAULT true,
                        ""WifiSsid"" character varying(200),
                        ""WifiBssid"" character varying(200),
                        ""AllowedIpRange"" character varying(500),
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""CreatedBy"" text,
                        ""UpdatedBy"" text,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""PK_MobileWorkLocations"" PRIMARY KEY (""Id""),
                        CONSTRAINT ""FK_MobileWorkLocations_Stores_StoreId"" FOREIGN KEY (""StoreId"") REFERENCES ""Stores"" (""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_MobileWorkLocations_StoreId"" ON ""MobileWorkLocations"" (""StoreId"");

                    CREATE TABLE IF NOT EXISTS ""MobileFaceRegistrations"" (
                        ""Id"" uuid NOT NULL DEFAULT gen_random_uuid(),
                        ""StoreId"" uuid NOT NULL,
                        ""OdooEmployeeId"" character varying(100) NOT NULL,
                        ""EmployeeName"" character varying(200) NOT NULL,
                        ""EmployeeCode"" character varying(50),
                        ""Department"" character varying(200),
                        ""FaceImagesJson"" text NOT NULL DEFAULT '[]',
                        ""IsVerified"" boolean NOT NULL DEFAULT false,
                        ""RegisteredAt"" timestamp without time zone,
                        ""LastVerifiedAt"" timestamp without time zone,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""CreatedBy"" text,
                        ""UpdatedBy"" text,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""PK_MobileFaceRegistrations"" PRIMARY KEY (""Id""),
                        CONSTRAINT ""FK_MobileFaceRegistrations_Stores_StoreId"" FOREIGN KEY (""StoreId"") REFERENCES ""Stores"" (""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_MobileFaceRegistrations_StoreId"" ON ""MobileFaceRegistrations"" (""StoreId"");
                    CREATE INDEX IF NOT EXISTS ""IX_MobileFaceRegistrations_OdooEmployeeId"" ON ""MobileFaceRegistrations"" (""OdooEmployeeId"");

                    CREATE TABLE IF NOT EXISTS ""AuthorizedMobileDevices"" (
                        ""Id"" uuid NOT NULL DEFAULT gen_random_uuid(),
                        ""StoreId"" uuid NOT NULL,
                        ""DeviceId"" character varying(200) NOT NULL,
                        ""DeviceName"" character varying(200) NOT NULL,
                        ""DeviceModel"" character varying(200) NOT NULL,
                        ""OsVersion"" character varying(50),
                        ""EmployeeId"" character varying(100),
                        ""EmployeeName"" character varying(200),
                        ""IsAuthorized"" boolean NOT NULL DEFAULT true,
                        ""CanUseFaceId"" boolean NOT NULL DEFAULT true,
                        ""CanUseGps"" boolean NOT NULL DEFAULT true,
                        ""AllowOutsideCheckIn"" boolean NOT NULL DEFAULT false,
                        ""RequirePhotoProof"" boolean NOT NULL DEFAULT false,
                        ""WifiBssid"" character varying(50),
                        ""AuthorizedAt"" timestamp without time zone,
                        ""LastUsedAt"" timestamp without time zone,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""CreatedBy"" text,
                        ""UpdatedBy"" text,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""PK_AuthorizedMobileDevices"" PRIMARY KEY (""Id""),
                        CONSTRAINT ""FK_AuthorizedMobileDevices_Stores_StoreId"" FOREIGN KEY (""StoreId"") REFERENCES ""Stores"" (""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_AuthorizedMobileDevices_StoreId"" ON ""AuthorizedMobileDevices"" (""StoreId"");
                    CREATE INDEX IF NOT EXISTS ""IX_AuthorizedMobileDevices_DeviceId"" ON ""AuthorizedMobileDevices"" (""DeviceId"");

                    CREATE TABLE IF NOT EXISTS ""MobileAttendanceRecords"" (
                        ""Id"" uuid NOT NULL DEFAULT gen_random_uuid(),
                        ""StoreId"" uuid NOT NULL,
                        ""OdooEmployeeId"" character varying(100) NOT NULL,
                        ""EmployeeName"" character varying(200) NOT NULL,
                        ""PunchTime"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""PunchType"" integer NOT NULL DEFAULT 0,
                        ""Latitude"" double precision,
                        ""Longitude"" double precision,
                        ""LocationName"" character varying(200),
                        ""DistanceFromLocation"" double precision,
                        ""FaceImageUrl"" character varying(500),
                        ""FaceMatchScore"" double precision,
                        ""VerifyMethod"" character varying(20) NOT NULL DEFAULT 'face_gps',
                        ""Status"" character varying(20) NOT NULL DEFAULT 'pending',
                        ""ApprovedBy"" character varying(200),
                        ""ApprovedAt"" timestamp without time zone,
                        ""RejectReason"" character varying(500),
                        ""DeviceId"" character varying(200),
                        ""DeviceName"" character varying(200),
                        ""Note"" character varying(500),
                        ""WifiSsid"" character varying(200),
                        ""WifiBssid"" character varying(50),
                        ""WifiIpAddress"" character varying(100),
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""CreatedBy"" text,
                        ""UpdatedBy"" text,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""PK_MobileAttendanceRecords"" PRIMARY KEY (""Id""),
                        CONSTRAINT ""FK_MobileAttendanceRecords_Stores_StoreId"" FOREIGN KEY (""StoreId"") REFERENCES ""Stores"" (""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_MobileAttendanceRecords_StoreId"" ON ""MobileAttendanceRecords"" (""StoreId"");
                    CREATE INDEX IF NOT EXISTS ""IX_MobileAttendanceRecords_OdooEmployeeId"" ON ""MobileAttendanceRecords"" (""OdooEmployeeId"");
                    CREATE INDEX IF NOT EXISTS ""IX_MobileAttendanceRecords_PunchTime"" ON ""MobileAttendanceRecords"" (""PunchTime"");
                    CREATE INDEX IF NOT EXISTS ""IX_MobileAttendanceRecords_Status"" ON ""MobileAttendanceRecords"" (""Status"");
                ");

                await context.Database.ExecuteSqlRawAsync(@"
                    DO $$ BEGIN
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'MobileAttendanceRecords') THEN
                            ALTER TABLE ""MobileAttendanceRecords"" ADD COLUMN IF NOT EXISTS ""WifiBssid"" VARCHAR(50);
                            ALTER TABLE ""MobileAttendanceRecords"" ADD COLUMN IF NOT EXISTS ""SitePhotoUrl"" VARCHAR(500);
                        END IF;
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'MobileAttendanceSettings') THEN
                            ALTER TABLE ""MobileAttendanceSettings"" ADD COLUMN IF NOT EXISTS ""MinPunchIntervalMinutes"" INTEGER NOT NULL DEFAULT 5;
                            ALTER TABLE ""MobileAttendanceSettings"" ADD COLUMN IF NOT EXISTS ""EnableWifi"" BOOLEAN NOT NULL DEFAULT false;
                            ALTER TABLE ""MobileAttendanceSettings"" ADD COLUMN IF NOT EXISTS ""VerificationMode"" VARCHAR(10) NOT NULL DEFAULT 'all';
                            ALTER TABLE ""MobileAttendanceSettings"" ADD COLUMN IF NOT EXISTS ""AutoApproveNewDevices"" BOOLEAN NOT NULL DEFAULT false;
                        END IF;
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'AuthorizedMobileDevices') THEN
                            ALTER TABLE ""AuthorizedMobileDevices"" ADD COLUMN IF NOT EXISTS ""RequirePhotoProof"" BOOLEAN NOT NULL DEFAULT false;
                            ALTER TABLE ""AuthorizedMobileDevices"" ADD COLUMN IF NOT EXISTS ""AllowTravelCheckIn"" BOOLEAN NOT NULL DEFAULT false;
                        END IF;
                    END $$;");

                // Add missing columns that are in entities but not in any migration
                await context.Database.ExecuteSqlRawAsync(@"
                    DO $$ BEGIN
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'Holidays') THEN
                            ALTER TABLE ""Holidays"" ADD COLUMN IF NOT EXISTS ""EmployeeIds"" TEXT;
                            ALTER TABLE ""Holidays"" ADD COLUMN IF NOT EXISTS ""SalaryRate"" DOUBLE PRECISION NOT NULL DEFAULT 3.0;
                        END IF;
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'ShiftStaffingQuotas') THEN
                            ALTER TABLE ""ShiftStaffingQuotas"" ADD COLUMN IF NOT EXISTS ""DailyQuotasJson"" TEXT;
                            ALTER TABLE ""ShiftStaffingQuotas"" ADD COLUMN IF NOT EXISTS ""IsActive"" BOOLEAN NOT NULL DEFAULT TRUE;
                            ALTER TABLE ""ShiftStaffingQuotas"" ADD COLUMN IF NOT EXISTS ""LastModified"" TIMESTAMP WITHOUT TIME ZONE;
                            ALTER TABLE ""ShiftStaffingQuotas"" ADD COLUMN IF NOT EXISTS ""LastModifiedBy"" TEXT;
                            ALTER TABLE ""ShiftStaffingQuotas"" ADD COLUMN IF NOT EXISTS ""Deleted"" TIMESTAMP WITHOUT TIME ZONE;
                            ALTER TABLE ""ShiftStaffingQuotas"" ADD COLUMN IF NOT EXISTS ""DeletedBy"" TEXT;
                        END IF;
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'ShiftTemplates') THEN
                            ALTER TABLE ""ShiftTemplates"" ADD COLUMN IF NOT EXISTS ""Description"" TEXT;
                            ALTER TABLE ""ShiftTemplates"" ADD COLUMN IF NOT EXISTS ""Code"" TEXT;
                            ALTER TABLE ""ShiftTemplates"" ADD COLUMN IF NOT EXISTS ""EarlyCheckInMinutes"" INTEGER NOT NULL DEFAULT 30;
                            ALTER TABLE ""ShiftTemplates"" ADD COLUMN IF NOT EXISTS ""LateGraceMinutes"" INTEGER NOT NULL DEFAULT 5;
                            ALTER TABLE ""ShiftTemplates"" ADD COLUMN IF NOT EXISTS ""EarlyLeaveGraceMinutes"" INTEGER NOT NULL DEFAULT 5;
                            ALTER TABLE ""ShiftTemplates"" ADD COLUMN IF NOT EXISTS ""OvertimeMinutesThreshold"" INTEGER NOT NULL DEFAULT 30;
                            ALTER TABLE ""ShiftTemplates"" ADD COLUMN IF NOT EXISTS ""EarlyOvertimeMinutesThreshold"" INTEGER NOT NULL DEFAULT 30;
                            ALTER TABLE ""ShiftTemplates"" ADD COLUMN IF NOT EXISTS ""ShiftType"" TEXT;
                            ALTER TABLE ""ShiftTemplates"" ADD COLUMN IF NOT EXISTS ""LunchBreakStartTime"" interval NULL;
                            ALTER TABLE ""ShiftTemplates"" ADD COLUMN IF NOT EXISTS ""LunchBreakEndTime"" interval NULL;
                        END IF;
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'AttendanceCorrectionRequests') THEN
                            ALTER TABLE ""AttendanceCorrectionRequests"" ADD COLUMN IF NOT EXISTS ""EmployeeCode"" VARCHAR(100);
                        END IF;
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'SalaryProfiles') THEN
                            ALTER TABLE ""SalaryProfiles"" ADD COLUMN IF NOT EXISTS ""SocialInsuranceType"" INTEGER;
                        END IF;
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'AttendanceLogs') THEN
                            ALTER TABLE ""AttendanceLogs"" ADD COLUMN IF NOT EXISTS ""MobileAttendanceRecordId"" UUID;
                        END IF;
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'Devices') THEN
                            ALTER TABLE ""Devices"" ADD COLUMN IF NOT EXISTS ""DeviceType"" INTEGER NOT NULL DEFAULT 0;
                        END IF;
                    END $$;
                ");

                // ===== Bootstrap for migrations from AddBranchPermissions onwards =====
                await context.Database.ExecuteSqlRawAsync(@"
                    DO $$ BEGIN
                        -- PlainTextPassword: lưu để Super Admin tra cứu mật khẩu
                        ALTER TABLE ""AspNetUsers"" ADD COLUMN IF NOT EXISTS ""PlainTextPassword"" text;

                        -- TaskComments new columns
                        ALTER TABLE ""TaskComments"" ADD COLUMN IF NOT EXISTS ""CommentType"" integer NOT NULL DEFAULT 0;
                        ALTER TABLE ""TaskComments"" ADD COLUMN IF NOT EXISTS ""ImageUrls"" character varying(4000);
                        ALTER TABLE ""TaskComments"" ADD COLUMN IF NOT EXISTS ""LinkUrls"" character varying(4000);
                        ALTER TABLE ""TaskComments"" ADD COLUMN IF NOT EXISTS ""ProgressSnapshot"" integer;

                        -- Payslips insurance/tax columns
                        ALTER TABLE ""Payslips"" ADD COLUMN IF NOT EXISTS ""Allowances"" numeric;
                        ALTER TABLE ""Payslips"" ADD COLUMN IF NOT EXISTS ""HealthInsurance"" numeric;
                        ALTER TABLE ""Payslips"" ADD COLUMN IF NOT EXISTS ""SocialInsurance"" numeric;
                        ALTER TABLE ""Payslips"" ADD COLUMN IF NOT EXISTS ""Tax"" numeric;
                        ALTER TABLE ""Payslips"" ADD COLUMN IF NOT EXISTS ""UnemploymentInsurance"" numeric;
                        -- TravelHours/TravelSalary thêm vào entity nhưng thiếu cột thật —
                        -- mọi query chạm bảng Payslips (kể cả gián tiếp qua CashTransactions
                        -- DeleteTransaction) đều lỗi 500 (column p.TravelHours does not exist).
                        ALTER TABLE ""Payslips"" ADD COLUMN IF NOT EXISTS ""TravelHours"" numeric;
                        ALTER TABLE ""Payslips"" ADD COLUMN IF NOT EXISTS ""TravelSalary"" numeric;

                        -- Gán khu vực bàn/phòng theo tài khoản POS (Order chỉ thấy khu được chia).
                        CREATE TABLE IF NOT EXISTS ""PosServiceAreaAssignments"" (
                            ""Id"" uuid NOT NULL PRIMARY KEY,
                            ""StoreId"" uuid NOT NULL,
                            ""UserId"" uuid NOT NULL,
                            ""AreaId"" uuid NOT NULL,
                            ""CanView"" boolean NOT NULL DEFAULT TRUE,
                            ""CanOperate"" boolean NOT NULL DEFAULT TRUE,
                            ""IsActive"" boolean NOT NULL DEFAULT TRUE,
                            ""GrantedBy"" character varying(100),
                            ""Note"" character varying(500),
                            ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                            ""UpdatedAt"" timestamp without time zone,
                            ""CreatedBy"" text,
                            ""UpdatedBy"" text
                        );
                        CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosServiceAreaAssignments_Store_User_Area""
                            ON ""PosServiceAreaAssignments"" (""StoreId"", ""UserId"", ""AreaId"");
                        CREATE INDEX IF NOT EXISTS ""IX_PosServiceAreaAssignments_Store_User""
                            ON ""PosServiceAreaAssignments"" (""StoreId"", ""UserId"");

                        -- TransactionCode được sinh đếm theo StoreId (mỗi store tự đếm phiếu thu/chi
                        -- trong ngày của mình), nhưng unique index cũ lại là GLOBAL trên toàn bộ bảng
                        -- -- 2 store khác nhau tạo phiếu cùng ngày dễ ra cùng mã (VD TH-20260721-0001)
                        -- -- lỗi 500 duplicate key khi tạo hóa đơn bán/phiếu thu chi. Đổi sang unique
                        -- composite (StoreId, TransactionCode) đúng với cách sinh mã hiện tại.
                        -- Partial (Deleted IS NULL): phiếu thu/chi bị soft-delete vẫn chiếm số cũ
                        -- trong bảng nhưng GenerateCodeAsync đếm qua EF (có global filter ẩn bản ghi
                        -- đã xóa) nên cứ đoán lại đúng số đã xóa đó — số đó bị chặn vĩnh viễn,
                        -- sinh đơn bán/thu chi mới luôn trùng mã 23505 dù đã retry nhiều lần.
                        -- Chỉ xóa–tạo lại khi chỉ mục CHƯA đúng dạng (duy nhất, chỉ tính dòng chưa xóa). Trước đây lần khởi
                        -- động nào cũng xóa rồi dựng lại: khóa cả bảng, thời gian ngừng khi deploy tăng theo số dòng.
                        DROP INDEX IF EXISTS ""IX_CashTransactions_TransactionCode"";
                        IF NOT EXISTS (SELECT 1 FROM pg_indexes
                                       WHERE indexname = 'IX_CashTransactions_StoreId_TransactionCode'
                                         AND indexdef LIKE '%UNIQUE%' AND indexdef LIKE '%""Deleted"" IS NULL%') THEN
                            DROP INDEX IF EXISTS ""IX_CashTransactions_StoreId_TransactionCode"";
                            CREATE UNIQUE INDEX IF NOT EXISTS ""IX_CashTransactions_StoreId_TransactionCode""
                                ON ""CashTransactions"" (""StoreId"", ""TransactionCode"")
                                WHERE ""Deleted"" IS NULL;
                        END IF;

                        -- Slot hóa đơn tạm TMP-nn được tái sử dụng sau khi đơn cũ bị soft-delete
                        -- (EnsureInvoiceSlotsAsync tạo lại slot rỗng mỗi lần poll), nhưng unique
                        -- index cũ trên (StoreId, OrderNo) tính luôn cả bản ghi đã xóa — 1 đơn TMP
                        -- bị xóa trước đó chặn vĩnh viễn việc tái tạo slot đó (lỗi duplicate key
                        -- lặp lại liên tục mỗi lần poll invoice-slots). Đổi sang partial unique
                        -- index chỉ áp cho các đơn còn sống.
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'PosSaleOrders')
                           AND NOT EXISTS (SELECT 1 FROM pg_indexes
                                           WHERE indexname = 'IX_PosSaleOrders_StoreId_OrderNo'
                                             AND indexdef LIKE '%UNIQUE%' AND indexdef LIKE '%""Deleted"" IS NULL%') THEN
                            DROP INDEX IF EXISTS ""IX_PosSaleOrders_StoreId_OrderNo"";
                            CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosSaleOrders_StoreId_OrderNo""
                                ON ""PosSaleOrders"" (""StoreId"", ""OrderNo"")
                                WHERE ""Deleted"" IS NULL;
                        END IF;

                        -- Cùng lỗi TransactionCode: TransferCode phiếu chuyển quỹ sinh đếm theo
                        -- StoreId nhưng unique index cũ là GLOBAL trên toàn bảng. Partial để nhất
                        -- quán với CashTransactions/PosSaleOrders.
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'FundTransfers') THEN
                            DROP INDEX IF EXISTS ""IX_FundTransfers_TransferCode"";
                            IF NOT EXISTS (SELECT 1 FROM pg_indexes
                                           WHERE indexname = 'IX_FundTransfers_StoreId_TransferCode'
                                             AND indexdef LIKE '%UNIQUE%' AND indexdef LIKE '%""Deleted"" IS NULL%') THEN
                                DROP INDEX IF EXISTS ""IX_FundTransfers_StoreId_TransferCode"";
                                CREATE UNIQUE INDEX IF NOT EXISTS ""IX_FundTransfers_StoreId_TransferCode""
                                    ON ""FundTransfers"" (""StoreId"", ""TransferCode"")
                                    WHERE ""Deleted"" IS NULL;
                            END IF;
                        END IF;

                        CREATE TABLE IF NOT EXISTS ""PayslipAttendanceSnapshots"" (
                            ""Id"" uuid NOT NULL PRIMARY KEY,
                            ""PayslipId"" uuid NOT NULL,
                            ""StoreId"" uuid NULL,
                            ""PeriodStart"" timestamp without time zone NOT NULL,
                            ""PeriodEnd"" timestamp without time zone NOT NULL,
                            ""SnapshotJson"" text NOT NULL,
                            ""CapturedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                            ""CapturedByUserId"" uuid NULL
                        );
                        CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PayslipAttendanceSnapshots_PayslipId""
                            ON ""PayslipAttendanceSnapshots"" (""PayslipId"");

                        -- Leaves approval columns
                        ALTER TABLE ""Leaves"" ADD COLUMN IF NOT EXISTS ""CurrentApprovalStep"" integer NOT NULL DEFAULT 0;
                        ALTER TABLE ""Leaves"" ADD COLUMN IF NOT EXISTS ""TotalApprovalLevels"" integer NOT NULL DEFAULT 0;
                        ALTER TABLE ""Leaves"" ADD COLUMN IF NOT EXISTS ""CountAsWork"" boolean NOT NULL DEFAULT FALSE;
                        ALTER TABLE ""Leaves"" ADD COLUMN IF NOT EXISTS ""PaymentSource"" integer NOT NULL DEFAULT 0;
                        ALTER TABLE ""Leaves"" ADD COLUMN IF NOT EXISTS ""SickLeaveMode"" integer NOT NULL DEFAULT 0;
                        ALTER TABLE ""Leaves"" ADD COLUMN IF NOT EXISTS ""BhxhDocumentNote"" text NULL;
                        ALTER TABLE ""Leaves"" ADD COLUMN IF NOT EXISTS ""AnnualLeaveDaysDeducted"" numeric NOT NULL DEFAULT 0;
                        ALTER TABLE ""Leaves"" ADD COLUMN IF NOT EXISTS ""AnnualBalanceApplied"" boolean NOT NULL DEFAULT FALSE;

                        -- AttendanceCorrectionRequests approval columns
                        ALTER TABLE ""AttendanceCorrectionRequests"" ADD COLUMN IF NOT EXISTS ""CurrentApprovalStep"" integer NOT NULL DEFAULT 0;
                        ALTER TABLE ""AttendanceCorrectionRequests"" ADD COLUMN IF NOT EXISTS ""TotalApprovalLevels"" integer NOT NULL DEFAULT 0;

                        -- Assets new columns
                        ALTER TABLE ""Assets"" ADD COLUMN IF NOT EXISTS ""Color"" text;
                        ALTER TABLE ""Assets"" ADD COLUMN IF NOT EXISTS ""QrCode"" text;
                        ALTER TABLE ""Assets"" ADD COLUMN IF NOT EXISTS ""Size"" text;

                        -- AssetInventoryItems
                        ALTER TABLE ""AssetInventoryItems"" ADD COLUMN IF NOT EXISTS ""StoredExpectedQuantity"" integer NOT NULL DEFAULT 0;

                        -- AdvanceRequests approval columns
                        ALTER TABLE ""AdvanceRequests"" ADD COLUMN IF NOT EXISTS ""CurrentApprovalStep"" integer NOT NULL DEFAULT 0;
                        ALTER TABLE ""AdvanceRequests"" ADD COLUMN IF NOT EXISTS ""TotalApprovalLevels"" integer NOT NULL DEFAULT 0;

                        -- Employees.BranchId
                        ALTER TABLE ""Employees"" ADD COLUMN IF NOT EXISTS ""BranchId"" uuid;

                        -- InternalCommunications public share
                        ALTER TABLE ""InternalCommunications"" ADD COLUMN IF NOT EXISTS ""IsPublicShareEnabled"" boolean NOT NULL DEFAULT false;
                        ALTER TABLE ""InternalCommunications"" ADD COLUMN IF NOT EXISTS ""PublicShareToken"" character varying(64);

                        -- ScheduleRegistrations approval columns
                        ALTER TABLE ""ScheduleRegistrations"" ADD COLUMN IF NOT EXISTS ""CurrentApprovalStep"" integer NOT NULL DEFAULT 0;
                        ALTER TABLE ""ScheduleRegistrations"" ADD COLUMN IF NOT EXISTS ""TotalApprovalLevels"" integer NOT NULL DEFAULT 1;

                        -- WorkTasks assignment enhancement
                        ALTER TABLE ""WorkTasks"" ADD COLUMN IF NOT EXISTS ""BranchId"" uuid;
                        ALTER TABLE ""WorkTasks"" ADD COLUMN IF NOT EXISTS ""DepartmentId"" uuid;
                        ALTER TABLE ""WorkTasks"" ADD COLUMN IF NOT EXISTS ""TemplateId"" uuid;
                        ALTER TABLE ""WorkTasks"" ADD COLUMN IF NOT EXISTS ""SlaReminderHours"" integer;
                        ALTER TABLE ""WorkTasks"" ADD COLUMN IF NOT EXISTS ""AcceptedAt"" timestamp without time zone;
                        ALTER TABLE ""WorkTasks"" ADD COLUMN IF NOT EXISTS ""RejectionReason"" character varying(500);
                        ALTER TABLE ""WorkTasks"" ADD COLUMN IF NOT EXISTS ""AssignmentNote"" character varying(1000);

                        -- AttendanceCorrectionRequests.NewPunchType
                        ALTER TABLE ""AttendanceCorrectionRequests"" ADD COLUMN IF NOT EXISTS ""NewPunchType"" character varying(20);
                    END $$;
                ");

                // Create tables from migrations if not existing
                try
                {
                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""AdvanceApprovalRecords"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""AdvanceRequestId"" uuid NOT NULL,
                        ""StepOrder"" integer NOT NULL,
                        ""StepName"" character varying(200),
                        ""AssignedUserId"" uuid,
                        ""AssignedUserName"" character varying(200),
                        ""ActualUserId"" uuid,
                        ""ActualUserName"" character varying(200),
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""Note"" character varying(1000),
                        ""ActionDate"" timestamp without time zone,
                        ""StoreId"" uuid,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        CONSTRAINT ""FK_AdvanceApprovalRecords_AdvanceRequests""
                            FOREIGN KEY (""AdvanceRequestId"") REFERENCES ""AdvanceRequests""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_AdvanceApprovalRecords_AdvanceRequestId"" ON ""AdvanceApprovalRecords""(""AdvanceRequestId"");
                    CREATE INDEX IF NOT EXISTS ""IX_AdvanceApprovalRecords_AssignedUserId"" ON ""AdvanceApprovalRecords""(""AssignedUserId"");

                    CREATE TABLE IF NOT EXISTS ""AppBugReports"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""UserId"" character varying(100),
                        ""UserName"" character varying(200),
                        ""UserEmail"" character varying(100),
                        ""StoreName"" character varying(200),
                        ""Type"" character varying(30) NOT NULL DEFAULT 'Bug',
                        ""Title"" character varying(300) NOT NULL DEFAULT '',
                        ""Content"" character varying(5000) NOT NULL DEFAULT '',
                        ""AppVersion"" character varying(50),
                        ""DeviceInfo"" character varying(200),
                        ""Status"" character varying(30) NOT NULL DEFAULT 'Open',
                        ""AdminNote"" character varying(2000),
                        ""ResolvedAt"" timestamp without time zone,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text
                    );

                    CREATE TABLE IF NOT EXISTS ""AppPages"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""Type"" character varying(30) NOT NULL DEFAULT '',
                        ""Title"" character varying(200) NOT NULL DEFAULT '',
                        ""Content"" character varying(100000),
                        ""IsPublished"" boolean NOT NULL DEFAULT false,
                        ""UpdatedByName"" character varying(200),
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_AppPages_Type"" ON ""AppPages""(""Type"");

                    CREATE TABLE IF NOT EXISTS ""ApprovalRecords"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""CorrectionRequestId"" uuid NOT NULL,
                        ""StepOrder"" integer NOT NULL,
                        ""StepName"" character varying(200),
                        ""AssignedUserId"" uuid,
                        ""AssignedUserName"" character varying(200),
                        ""ActualUserId"" uuid,
                        ""ActualUserName"" character varying(200),
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""Note"" character varying(1000),
                        ""ActionDate"" timestamp without time zone,
                        ""StoreId"" uuid,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        CONSTRAINT ""FK_ApprovalRecords_AttendanceCorrectionRequests""
                            FOREIGN KEY (""CorrectionRequestId"") REFERENCES ""AttendanceCorrectionRequests""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_ApprovalRecords_CorrectionRequestId"" ON ""ApprovalRecords""(""CorrectionRequestId"");

                    CREATE TABLE IF NOT EXISTS ""BranchPermissions"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""UserId"" uuid NOT NULL,
                        ""BranchId"" uuid,
                        ""IncludeChildren"" boolean NOT NULL DEFAULT false,
                        ""StoreId"" uuid,
                        ""CanView"" boolean NOT NULL DEFAULT false,
                        ""CanCreate"" boolean NOT NULL DEFAULT false,
                        ""CanEdit"" boolean NOT NULL DEFAULT false,
                        ""CanDelete"" boolean NOT NULL DEFAULT false,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""GrantedBy"" character varying(100),
                        ""Note"" character varying(500),
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        CONSTRAINT ""FK_BranchPermissions_AspNetUsers_UserId""
                            FOREIGN KEY (""UserId"") REFERENCES ""AspNetUsers""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_BranchPermissions_UserId"" ON ""BranchPermissions""(""UserId"");
                    CREATE INDEX IF NOT EXISTS ""IX_BranchPermissions_StoreId"" ON ""BranchPermissions""(""StoreId"");

                    CREATE TABLE IF NOT EXISTS ""DeviceChangeRequests"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""EmployeeId"" character varying(100) NOT NULL DEFAULT '',
                        ""EmployeeName"" character varying(200) NOT NULL DEFAULT '',
                        ""OldDeviceRecordId"" uuid NOT NULL DEFAULT gen_random_uuid(),
                        ""OldDeviceName"" character varying(200) NOT NULL DEFAULT '',
                        ""OldDeviceModel"" character varying(200) NOT NULL DEFAULT '',
                        ""NewDeviceId"" character varying(200) NOT NULL DEFAULT '',
                        ""NewDeviceName"" character varying(200) NOT NULL DEFAULT '',
                        ""NewDeviceModel"" character varying(200) NOT NULL DEFAULT '',
                        ""NewOsVersion"" character varying(50),
                        ""NewWifiBssid"" character varying(50),
                        ""NewFaceImagesJson"" text NOT NULL DEFAULT '[]',
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""Reason"" character varying(500),
                        ""RequestedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""ApprovedBy"" uuid,
                        ""ApprovedAt"" timestamp without time zone,
                        ""RejectReason"" character varying(500),
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_DeviceChangeRequests_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE
                    );

                    CREATE TABLE IF NOT EXISTS ""EmployeeLiveLocations"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""EmployeeId"" character varying(100) NOT NULL DEFAULT '',
                        ""Latitude"" double precision NOT NULL DEFAULT 0,
                        ""Longitude"" double precision NOT NULL DEFAULT 0,
                        ""Accuracy"" double precision,
                        ""UpdatedAt"" timestamp without time zone NOT NULL DEFAULT NOW()
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_EmployeeLiveLocations_StoreId_EmployeeId"" ON ""EmployeeLiveLocations""(""StoreId"", ""EmployeeId"");

                    CREATE TABLE IF NOT EXISTS ""FieldLocations"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(300) NOT NULL DEFAULT '',
                        ""Address"" character varying(500),
                        ""ContactName"" character varying(200),
                        ""ContactPhone"" character varying(50),
                        ""ContactEmail"" character varying(200),
                        ""Note"" character varying(1000),
                        ""Latitude"" double precision NOT NULL DEFAULT 0,
                        ""Longitude"" double precision NOT NULL DEFAULT 0,
                        ""Radius"" integer NOT NULL DEFAULT 100,
                        ""PhotoUrlsJson"" text,
                        ""RegisteredByEmployeeId"" character varying(100),
                        ""RegisteredByEmployeeName"" character varying(200),
                        ""Category"" character varying(50),
                        ""IsApproved"" boolean NOT NULL DEFAULT false,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_FieldLocations_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_FieldLocations_StoreId"" ON ""FieldLocations""(""StoreId"");

                    CREATE TABLE IF NOT EXISTS ""ScheduleApprovalRecords"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""ScheduleRegistrationId"" uuid NOT NULL,
                        ""StepOrder"" integer NOT NULL,
                        ""StepName"" character varying(200),
                        ""AssignedUserId"" uuid,
                        ""AssignedUserName"" character varying(200),
                        ""ActualUserId"" uuid,
                        ""ActualUserName"" character varying(200),
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""Note"" character varying(1000),
                        ""ActionDate"" timestamp without time zone,
                        ""StoreId"" uuid,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        CONSTRAINT ""FK_ScheduleApprovalRecords_ScheduleRegistrations""
                            FOREIGN KEY (""ScheduleRegistrationId"") REFERENCES ""ScheduleRegistrations""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_ScheduleApprovalRecords_ScheduleRegistrationId"" ON ""ScheduleApprovalRecords""(""ScheduleRegistrationId"");

                    CREATE TABLE IF NOT EXISTS ""TaskTemplates"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(120) NOT NULL DEFAULT '',
                        ""Title"" character varying(200) NOT NULL DEFAULT '',
                        ""Description"" character varying(2000),
                        ""TaskType"" integer NOT NULL DEFAULT 0,
                        ""Priority"" integer NOT NULL DEFAULT 0,
                        ""EstimatedHours"" numeric,
                        ""DefaultSlaReminderHours"" integer,
                        ""Tags"" character varying(500),
                        ""Checklist"" character varying(4000),
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""CreatedBy"" text,
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_TaskTemplates_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_TaskTemplates_StoreId"" ON ""TaskTemplates""(""StoreId"");

                    CREATE TABLE IF NOT EXISTS ""TaskDependencies"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""TaskId"" uuid NOT NULL,
                        ""DependsOnTaskId"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        CONSTRAINT ""FK_TaskDependencies_WorkTasks_TaskId""
                            FOREIGN KEY (""TaskId"") REFERENCES ""WorkTasks""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_TaskDependencies_WorkTasks_DependsOnTaskId""
                            FOREIGN KEY (""DependsOnTaskId"") REFERENCES ""WorkTasks""(""Id"") ON DELETE RESTRICT
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_TaskDependencies_TaskId_DependsOnTaskId"" ON ""TaskDependencies""(""TaskId"", ""DependsOnTaskId"");

                    CREATE TABLE IF NOT EXISTS ""PosProductCategories"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ParentId"" uuid,
                        ""Name"" character varying(200) NOT NULL DEFAULT '',
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosProductCategories_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosProductCategories_Parent""
                            FOREIGN KEY (""ParentId"") REFERENCES ""PosProductCategories""(""Id"") ON DELETE RESTRICT
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductCategories_StoreId_Name"" ON ""PosProductCategories""(""StoreId"", ""Name"");

                    CREATE TABLE IF NOT EXISTS ""PosProductBrands"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(200) NOT NULL DEFAULT '',
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosProductBrands_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductBrands_StoreId_Name"" ON ""PosProductBrands""(""StoreId"", ""Name"");

                    CREATE TABLE IF NOT EXISTS ""PosStorageLocations"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(200) NOT NULL DEFAULT '',
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosStorageLocations_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosStorageLocations_StoreId_Name"" ON ""PosStorageLocations""(""StoreId"", ""Name"");

                    CREATE TABLE IF NOT EXISTS ""PosProducts"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ProductCode"" character varying(50) NOT NULL DEFAULT '',
                        ""Barcode"" character varying(50),
                        ""Name"" character varying(500) NOT NULL DEFAULT '',
                        ""CategoryId"" uuid,
                        ""BrandId"" uuid,
                        ""StorageLocationId"" uuid,
                        ""ProductType"" integer NOT NULL DEFAULT 0,
                        ""Description"" character varying(2000),
                        ""ImageUrl"" character varying(500),
                        ""CostPrice"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""BasePrice"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""OnHandQty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""ReservedQty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""MinStockQty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""MaxStockQty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""Weight"" numeric(18,4),
                        ""WeightUnit"" character varying(20) NOT NULL DEFAULT 'g',
                        ""BaseUnitName"" character varying(100) NOT NULL DEFAULT 'Cái',
                        ""IsDirectSale"" boolean NOT NULL DEFAULT true,
                        ""IsFavorite"" boolean NOT NULL DEFAULT false,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosProducts_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosProducts_Category""
                            FOREIGN KEY (""CategoryId"") REFERENCES ""PosProductCategories""(""Id"") ON DELETE SET NULL,
                        CONSTRAINT ""FK_PosProducts_Brand""
                            FOREIGN KEY (""BrandId"") REFERENCES ""PosProductBrands""(""Id"") ON DELETE SET NULL,
                        CONSTRAINT ""FK_PosProducts_StorageLocation""
                            FOREIGN KEY (""StorageLocationId"") REFERENCES ""PosStorageLocations""(""Id"") ON DELETE SET NULL
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosProducts_StoreId_ProductCode"" ON ""PosProducts""(""StoreId"", ""ProductCode"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosProducts_StoreId_Name"" ON ""PosProducts""(""StoreId"", ""Name"");

                    CREATE TABLE IF NOT EXISTS ""PosProductUnits"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""UnitName"" character varying(100) NOT NULL DEFAULT '',
                        ""ConversionRate"" numeric(18,4) NOT NULL DEFAULT 1,
                        ""BasePrice"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""IsDirectSale"" boolean NOT NULL DEFAULT true,
                        ""IsBaseUnit"" boolean NOT NULL DEFAULT false,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosProductUnits_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosProductUnits_Product""
                            FOREIGN KEY (""ProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductUnits_ProductId_UnitName"" ON ""PosProductUnits""(""ProductId"", ""UnitName"");

                    CREATE TABLE IF NOT EXISTS ""PosSuppliers"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(200) NOT NULL DEFAULT '',
                        ""Phone"" character varying(50),
                        ""Email"" character varying(200),
                        ""Address"" character varying(500),
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosSuppliers_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosSuppliers_StoreId_Name"" ON ""PosSuppliers""(""StoreId"", ""Name"");

                    CREATE TABLE IF NOT EXISTS ""PosProductAttributes"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(100) NOT NULL DEFAULT '',
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosProductAttributes_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductAttributes_StoreId_Name"" ON ""PosProductAttributes""(""StoreId"", ""Name"");

                    CREATE TABLE IF NOT EXISTS ""PosProductAttributeValues"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""AttributeId"" uuid NOT NULL,
                        ""Value"" character varying(500) NOT NULL DEFAULT '',
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosProductAttributeValues_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosProductAttributeValues_Product""
                            FOREIGN KEY (""ProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosProductAttributeValues_Attribute""
                            FOREIGN KEY (""AttributeId"") REFERENCES ""PosProductAttributes""(""Id"") ON DELETE CASCADE
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosProductAttributeValues_ProductId_AttributeId"" ON ""PosProductAttributeValues""(""ProductId"", ""AttributeId"");

                    CREATE TABLE IF NOT EXISTS ""PosStockTransactions"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""TransactionType"" integer NOT NULL DEFAULT 0,
                        ""QtyChange"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""QtyAfter"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""ReferenceNo"" character varying(50),
                        ""Note"" character varying(500),
                        ""SaleOrderId"" uuid,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosStockTransactions_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosStockTransactions_Product""
                            FOREIGN KEY (""ProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosStockTransactions_StoreId_ProductId_CreatedAt"" ON ""PosStockTransactions""(""StoreId"", ""ProductId"", ""CreatedAt"");

                    CREATE TABLE IF NOT EXISTS ""PosSaleOrders"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""OrderNo"" character varying(30) NOT NULL DEFAULT '',
                        ""Status"" integer NOT NULL DEFAULT 1,
                        ""SubTotal"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Discount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Total"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""PaidAmount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""PaymentMethod"" character varying(50) NOT NULL DEFAULT 'Tiền mặt',
                        ""CustomerName"" character varying(200),
                        ""Note"" character varying(500),
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosSaleOrders_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosSaleOrders_StoreId_OrderNo"" ON ""PosSaleOrders""(""StoreId"", ""OrderNo"");

                    CREATE TABLE IF NOT EXISTS ""PosSaleOrderLines"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""SaleOrderId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""ProductName"" character varying(500) NOT NULL DEFAULT '',
                        ""UnitName"" character varying(100),
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""UnitPrice"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""LineTotal"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosSaleOrderLines_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosSaleOrderLines_SaleOrder""
                            FOREIGN KEY (""SaleOrderId"") REFERENCES ""PosSaleOrders""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosSaleOrderLines_Product""
                            FOREIGN KEY (""ProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE RESTRICT
                    );

                    CREATE TABLE IF NOT EXISTS ""PosSaleCommissionLines"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""SaleOrderId"" uuid NOT NULL,
                        ""SaleOrderLineId"" uuid NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""ProductName"" character varying(500) NOT NULL DEFAULT '',
                        ""ParentComboProductId"" uuid NULL,
                        ""EmployeeId"" uuid NOT NULL,
                        ""EmployeeName"" character varying(200) NOT NULL DEFAULT '',
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""RevenueAmount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""CommissionMode"" integer NOT NULL DEFAULT 0,
                        ""CommissionPercent"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""CommissionFixed"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""CommissionAmount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosSaleCommissionLines_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosSaleCommissionLines_SaleOrder""
                            FOREIGN KEY (""SaleOrderId"") REFERENCES ""PosSaleOrders""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosSaleCommissionLines_Store_Employee""
                        ON ""PosSaleCommissionLines"" (""StoreId"", ""EmployeeId"", ""CreatedAt"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosSaleCommissionLines_SaleOrder""
                        ON ""PosSaleCommissionLines"" (""SaleOrderId"");

                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""SaleQuickNotesJson"" character varying(4000);
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""VatRate"" numeric(5,2) NOT NULL DEFAULT 8;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""VatExempt"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""SupplierId"" uuid;
                    DO $$ BEGIN
                        IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'FK_PosProducts_Supplier') THEN
                            ALTER TABLE ""PosProducts""
                                ADD CONSTRAINT ""FK_PosProducts_Supplier""
                                FOREIGN KEY (""SupplierId"") REFERENCES ""PosSuppliers""(""Id"") ON DELETE SET NULL;
                        END IF;
                    END $$;

                    CREATE TABLE IF NOT EXISTS ""PosProductComboLines"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ComboProductId"" uuid NOT NULL,
                        ""ComponentProductId"" uuid NOT NULL,
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 1,
                        ""TrackStock"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosProductComboLines_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosProductComboLines_Combo""
                            FOREIGN KEY (""ComboProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosProductComboLines_Component""
                            FOREIGN KEY (""ComponentProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE RESTRICT
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosProductComboLines_Combo_Component"" ON ""PosProductComboLines""(""ComboProductId"", ""ComponentProductId"");

                    CREATE TABLE IF NOT EXISTS ""PosStockReceipts"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ReceiptNo"" character varying(30) NOT NULL DEFAULT '',
                        ""SupplierId"" uuid,
                        ""Note"" character varying(500),
                        ""TotalQty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""TotalCost"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosStockReceipts_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosStockReceipts_Supplier""
                            FOREIGN KEY (""SupplierId"") REFERENCES ""PosSuppliers""(""Id"") ON DELETE SET NULL
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosStockReceipts_StoreId_ReceiptNo"" ON ""PosStockReceipts""(""StoreId"", ""ReceiptNo"");

                    CREATE TABLE IF NOT EXISTS ""PosStockReceiptLines"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ReceiptId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""ProductName"" character varying(500) NOT NULL DEFAULT '',
                        ""ProductCode"" character varying(50),
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""CostPrice"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""LineTotal"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosStockReceiptLines_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosStockReceiptLines_Receipt""
                            FOREIGN KEY (""ReceiptId"") REFERENCES ""PosStockReceipts""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosStockReceiptLines_Product""
                            FOREIGN KEY (""ProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE RESTRICT
                    );

                    ALTER TABLE ""PosStockTransactions"" ADD COLUMN IF NOT EXISTS ""StockReceiptId"" uuid;
                    ALTER TABLE ""PosStockTransactions"" ADD COLUMN IF NOT EXISTS ""VariantId"" uuid;
                    ALTER TABLE ""PosStockReceiptLines"" ADD COLUMN IF NOT EXISTS ""VariantId"" uuid;

                    CREATE TABLE IF NOT EXISTS ""PosProductVariants"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""SkuCode"" character varying(50) NOT NULL DEFAULT '',
                        ""Barcode"" character varying(50),
                        ""Name"" character varying(500) NOT NULL DEFAULT '',
                        ""AttributeJson"" character varying(2000),
                        ""CostPrice"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""BasePrice"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""OnHandQty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosProductVariants_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosProductVariants_Product""
                            FOREIGN KEY (""ProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE CASCADE
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosProductVariants_ProductId_SkuCode"" ON ""PosProductVariants""(""ProductId"", ""SkuCode"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductVariants_StoreId_Barcode"" ON ""PosProductVariants""(""StoreId"", ""Barcode"");

                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""VariantId"" uuid NULL;
                    DO $$ BEGIN
                        IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'FK_PosSaleOrderLines_Variant') THEN
                            ALTER TABLE ""PosSaleOrderLines""
                                ADD CONSTRAINT ""FK_PosSaleOrderLines_Variant""
                                FOREIGN KEY (""VariantId"") REFERENCES ""PosProductVariants""(""Id"") ON DELETE SET NULL;
                        END IF;
                    END $$;

                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""SoldByEmployeeId"" uuid NULL;

                    CREATE TABLE IF NOT EXISTS ""PosPriceLists"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(100) NOT NULL,
                        ""IsDefault"" boolean NOT NULL DEFAULT false,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosPriceLists_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosPriceLists_StoreId_Name""
                        ON ""PosPriceLists""(""StoreId"", ""Name"");

                    CREATE TABLE IF NOT EXISTS ""PosPriceListItems"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""PriceListId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""VariantId"" uuid NULL,
                        ""UnitId"" uuid NULL,
                        ""Price"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosPriceListItems_PriceList""
                            FOREIGN KEY (""PriceListId"") REFERENCES ""PosPriceLists""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosPriceListItems_Product""
                            FOREIGN KEY (""ProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosPriceListItems_PriceList_Product""
                        ON ""PosPriceListItems""(""PriceListId"", ""ProductId"", ""VariantId"", ""UnitId"");

                    ALTER TABLE ""PosPriceLists"" ADD COLUMN IF NOT EXISTS ""ValidFrom"" timestamp without time zone NULL;
                    ALTER TABLE ""PosPriceLists"" ADD COLUMN IF NOT EXISTS ""ValidTo"" timestamp without time zone NULL;

                    -- Item cũ tạo lúc IsActive mặc định false → không hiện khi đọc lại.
                    UPDATE ""PosPriceListItems"" SET ""IsActive"" = true
                    WHERE ""Deleted"" IS NULL AND ""IsActive"" = false;

                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""PriceListId"" uuid NULL;

                    -- Floor map ops (CREATE first — ALTER on a missing table used to abort this whole batch)
                    CREATE TABLE IF NOT EXISTS ""PosServiceAreas"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(100) NOT NULL,
                        ""Code"" character varying(50) NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""AreaType"" character varying(50) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosServiceAreas_StoreId_Name""
                        ON ""PosServiceAreas"" (""StoreId"", ""Name"");

                    CREATE TABLE IF NOT EXISTS ""PosServiceResources"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""AreaId"" uuid NOT NULL,
                        ""Code"" character varying(50) NOT NULL,
                        ""Name"" character varying(100) NOT NULL,
                        ""ResourceKind"" integer NOT NULL DEFAULT 1,
                        ""Capacity"" integer NOT NULL DEFAULT 1,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""DefaultHourlyRate"" numeric(18,2) NULL,
                        ""DefaultServiceProductId"" uuid NULL,
                        ""LayoutX"" double precision NULL,
                        ""LayoutY"" double precision NULL,
                        ""LayoutW"" double precision NOT NULL DEFAULT 120,
                        ""LayoutH"" double precision NOT NULL DEFAULT 100,
                        ""NeedsCleaning"" boolean NOT NULL DEFAULT false,
                        ""QrOrderToken"" character varying(32) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosServiceResources_StoreId_Code""
                        ON ""PosServiceResources"" (""StoreId"", ""Code"") WHERE ""Deleted"" IS NULL;

                    CREATE TABLE IF NOT EXISTS ""PosResourceSessions"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ResourceId"" uuid NOT NULL,
                        ""SaleOrderId"" uuid NULL,
                        ""CustomerId"" uuid NULL,
                        ""StartedAt"" timestamp without time zone NOT NULL,
                        ""EndedAt"" timestamp without time zone NULL,
                        ""PausedAt"" timestamp without time zone NULL,
                        ""AccumulatedPauseMinutes"" integer NOT NULL DEFAULT 0,
                        ""GuestCount"" integer NOT NULL DEFAULT 1,
                        ""BillRequested"" boolean NOT NULL DEFAULT false,
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""Note"" character varying(500) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosResourceSessions_Store_Resource_Status""
                        ON ""PosResourceSessions"" (""StoreId"", ""ResourceId"", ""Status"");

                    ALTER TABLE ""PosServiceResources"" ADD COLUMN IF NOT EXISTS ""LayoutX"" double precision NULL;
                    ALTER TABLE ""PosServiceResources"" ADD COLUMN IF NOT EXISTS ""LayoutY"" double precision NULL;
                    ALTER TABLE ""PosServiceResources"" ADD COLUMN IF NOT EXISTS ""LayoutW"" double precision NOT NULL DEFAULT 120;
                    ALTER TABLE ""PosServiceResources"" ADD COLUMN IF NOT EXISTS ""LayoutH"" double precision NOT NULL DEFAULT 100;
                    ALTER TABLE ""PosServiceResources"" ADD COLUMN IF NOT EXISTS ""NeedsCleaning"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosResourceSessions"" ADD COLUMN IF NOT EXISTS ""AccumulatedPauseMinutes"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosResourceSessions"" ADD COLUMN IF NOT EXISTS ""GuestCount"" integer NOT NULL DEFAULT 1;
                    ALTER TABLE ""PosResourceSessions"" ADD COLUMN IF NOT EXISTS ""BillRequested"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""UnitId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""KitchenSentQty"" numeric(18,4) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""KitchenSentAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""KitchenDoneQty"" numeric(18,4) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""KitchenPrepStatus"" character varying(20) NOT NULL DEFAULT 'none';
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""KitchenRound"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""KitchenSentContent"" text NULL;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""KitchenContentPending"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""KitchenAddOnNote"" text NULL;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""KitchenDoneAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""KitchenCookedQty"" numeric(18,4) NOT NULL DEFAULT 0;

                    CREATE TABLE IF NOT EXISTS ""PosCustomers"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""CustomerCode"" character varying(30) NOT NULL,
                        ""Name"" character varying(200) NOT NULL,
                        ""Phone"" character varying(50) NULL,
                        ""Email"" character varying(200) NULL,
                        ""Address"" character varying(500) NULL,
                        ""Province"" character varying(100) NULL,
                        ""Ward"" character varying(100) NULL,
                        ""CompanyName"" character varying(200) NULL,
                        ""TaxCode"" character varying(50) NULL,
                        ""Birthday"" timestamp without time zone NULL,
                        ""DeliveryAddress"" character varying(500) NULL,
                        ""Note"" character varying(1000) NULL,
                        ""TotalPurchase"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""CurrentDebt"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""PointBalance"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosCustomers_StoreId_CustomerCode""
                        ON ""PosCustomers"" (""StoreId"", ""CustomerCode"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosCustomers_StoreId_Name""
                        ON ""PosCustomers"" (""StoreId"", ""Name"");

                    ALTER TABLE ""PosCustomers"" ADD COLUMN IF NOT EXISTS ""Birthday"" timestamp without time zone NULL;
                    ALTER TABLE ""PosCustomers"" ADD COLUMN IF NOT EXISTS ""DeliveryAddress"" character varying(500);
                    ALTER TABLE ""PosCustomers"" ADD COLUMN IF NOT EXISTS ""LegalRepresentative"" character varying(200);
                    ALTER TABLE ""PosCustomers"" ADD COLUMN IF NOT EXISTS ""LegalTitle"" character varying(100);

                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""IsTopping"" boolean NOT NULL DEFAULT false;

                    -- Tách NVL / Topping thành ProductType riêng (3 / 4). Topping trước, rồi hàng ẩn POS.
                    UPDATE ""PosProducts"" SET ""ProductType"" = 4
                    WHERE ""Deleted"" IS NULL AND ""ProductType"" = 0 AND ""IsTopping"" = true;
                    UPDATE ""PosProducts"" SET ""ProductType"" = 3, ""IsDirectSale"" = false, ""IsTopping"" = false
                    WHERE ""Deleted"" IS NULL AND ""ProductType"" = 0 AND ""IsDirectSale"" = false AND ""IsTopping"" = false;
                    CREATE INDEX IF NOT EXISTS ""IX_PosProducts_StoreId_ProductType""
                        ON ""PosProducts"" (""StoreId"", ""ProductType"");

                    CREATE TABLE IF NOT EXISTS ""PosProductRecipeLines"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ParentProductId"" uuid NOT NULL,
                        ""ComponentProductId"" uuid NOT NULL,
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 1,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text,
                        CONSTRAINT ""FK_PosProductRecipeLines_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosProductRecipeLines_Parent""
                            FOREIGN KEY (""ParentProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosProductRecipeLines_Component""
                            FOREIGN KEY (""ComponentProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE RESTRICT
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductRecipeLines_Parent""
                        ON ""PosProductRecipeLines""(""ParentProductId"");
                    -- Định lượng theo size: 1 NVL được khai riêng cho từng biến thể / đơn vị bán (null = mọi size).
                    ALTER TABLE ""PosProductRecipeLines"" ADD COLUMN IF NOT EXISTS ""VariantId"" uuid NULL;
                    ALTER TABLE ""PosProductRecipeLines"" ADD COLUMN IF NOT EXISTS ""UnitId"" uuid NULL;
                    DROP INDEX IF EXISTS ""IX_PosProductRecipeLines_Parent_Component_Active"";
                    DROP INDEX IF EXISTS ""IX_PosProductRecipeLines_Parent_Variant_Component_Active"";
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosProductRecipeLines_Parent_Size_Component_Active""
                        ON ""PosProductRecipeLines""(""ParentProductId"",
                            COALESCE(""VariantId"", '00000000-0000-0000-0000-000000000000'::uuid),
                            COALESCE(""UnitId"", '00000000-0000-0000-0000-000000000000'::uuid), ""ComponentProductId"")
                        WHERE ""Deleted"" IS NULL;
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductRecipeLines_VariantId""
                        ON ""PosProductRecipeLines""(""VariantId"");
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""ToppingsJson"" text NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""IsTopping"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowToppings"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AutoOpenToppingPopup"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""ShowComboComponentsOnSell"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowDecimalQty"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowAreaQty"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowAreaLength"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowAreaWidth"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AllowAreaHeight"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""AreaQuickSizes"" character varying(300) NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""DailySoldOutOn"" timestamp without time zone NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""CommissionMode"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""CommissionPercent"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""CommissionFixed"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""ComboTrackStock"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""ToppingTrackStock"" boolean NOT NULL DEFAULT true;
                    DO $$
                    BEGIN
                        IF EXISTS (
                            SELECT 1 FROM information_schema.tables
                            WHERE table_schema = 'public' AND table_name = 'PosProductComboLines'
                        ) AND NOT EXISTS (
                            SELECT 1 FROM information_schema.columns
                            WHERE table_schema = 'public' AND table_name = 'PosProductComboLines'
                              AND column_name = 'TrackStock'
                        ) THEN
                            ALTER TABLE ""PosProductComboLines"" ADD COLUMN ""TrackStock"" boolean NOT NULL DEFAULT true;
                            UPDATE ""PosProductComboLines"" l
                            SET ""TrackStock"" = false
                            FROM ""PosProducts"" p
                            WHERE l.""ComponentProductId"" = p.""Id"" AND p.""ProductType"" = 1;
                        END IF;
                    END $$;
                    CREATE TABLE IF NOT EXISTS ""PosQuotes"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteNo"" character varying(30) NOT NULL DEFAULT '',
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""CustomerId"" uuid NULL,
                        ""CustomerName"" character varying(200) NULL,
                        ""CustomerPhone"" character varying(50) NULL,
                        ""CustomerAddress"" character varying(500) NULL,
                        ""ValidUntil"" timestamp without time zone NULL,
                        ""IssuedAt"" timestamp without time zone NULL,
                        ""IssuedBy"" character varying(200) NULL,
                        ""SubTotal"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Discount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""VatAmount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Total"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Note"" character varying(1000) NULL,
                        ""Terms"" character varying(2000) NULL,
                        ""PrintTemplateId"" uuid NULL,
                        ""Revision"" integer NOT NULL DEFAULT 1,
                        ""QuotedBy"" character varying(200) NULL,
                        ""QuotedByEmployeeId"" uuid NULL,
                        CONSTRAINT ""PK_PosQuotes"" PRIMARY KEY (""Id"")
                    );
                    CREATE TABLE IF NOT EXISTS ""PosQuoteLines"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteId"" uuid NOT NULL,
                        ""ProductId"" uuid NULL,
                        ""ProductCode"" character varying(50) NULL,
                        ""ProductName"" character varying(500) NOT NULL DEFAULT '',
                        ""UnitName"" character varying(100) NULL,
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 1,
                        ""UnitPrice"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""DiscountAmount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""VatRate"" numeric(5,2) NOT NULL DEFAULT 0,
                        ""LineTotal"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""LineNote"" character varying(500) NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        CONSTRAINT ""PK_PosQuoteLines"" PRIMARY KEY (""Id"")
                    );
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""CommercialStage"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosStockIssues"" ADD COLUMN IF NOT EXISTS ""QuoteId"" uuid NULL;
                    CREATE TABLE IF NOT EXISTS ""PosQuoteDocuments"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteId"" uuid NOT NULL,
                        ""Kind"" integer NOT NULL DEFAULT 0,
                        ""DocNo"" character varying(30) NOT NULL DEFAULT '',
                        ""Title"" character varying(200) NOT NULL DEFAULT '',
                        ""HtmlContent"" text NOT NULL DEFAULT '',
                        ""Note"" character varying(1000) NULL,
                        ""IssuedAt"" timestamp without time zone NULL,
                        ""IssuedBy"" character varying(200) NULL,
                        ""PrintTemplateId"" uuid NULL,
                        ""StockIssueId"" uuid NULL,
                        CONSTRAINT ""PK_PosQuoteDocuments"" PRIMARY KEY (""Id"")
                    );
                    CREATE TABLE IF NOT EXISTS ""PosQuoteActivities"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteId"" uuid NOT NULL,
                        ""Kind"" character varying(30) NOT NULL DEFAULT 'Note',
                        ""Content"" character varying(2000) NOT NULL DEFAULT '',
                        ""NextFollowUpAt"" timestamp without time zone NULL,
                        ""EmployeeId"" uuid NULL,
                        CONSTRAINT ""PK_PosQuoteActivities"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosQuoteActivities_QuoteId"" ON ""PosQuoteActivities"" (""QuoteId"");
                    ALTER TABLE ""PosQuoteActivities"" ADD COLUMN IF NOT EXISTS ""PotentialScore"" integer NULL;
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""PotentialScore"" integer NULL;
                    CREATE INDEX IF NOT EXISTS ""IX_PosQuotes_Store_QuotedByEmp"" ON ""PosQuotes"" (""StoreId"", ""QuotedByEmployeeId"");
                    CREATE TABLE IF NOT EXISTS ""PosStoreCommercialProfiles"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""CompanyName"" character varying(300) NULL,
                        ""TaxCode"" character varying(30) NULL,
                        ""Address"" character varying(500) NULL,
                        ""Phone"" character varying(50) NULL,
                        ""Email"" character varying(200) NULL,
                        ""BankAccountNumber"" character varying(50) NULL,
                        ""BankName"" character varying(200) NULL,
                        ""BankAccountHolder"" character varying(200) NULL,
                        ""LegalRepresentative"" character varying(200) NULL,
                        ""LegalTitle"" character varying(100) NULL,
                        CONSTRAINT ""PK_PosStoreCommercialProfiles"" PRIMARY KEY (""Id"")
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosStoreCommercialProfiles_StoreId""
                        ON ""PosStoreCommercialProfiles"" (""StoreId"");
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""EnableStaffCommission"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""RequireStaffOnService"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""AssignedEmployeeId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""StaffAssignmentsJson"" text NULL;
                    ALTER TABLE ""PosCustomerSessionTransactions"" ADD COLUMN IF NOT EXISTS ""EmployeeId"" uuid NULL;
                    ALTER TABLE ""PosCustomerSessionTransactions"" ADD COLUMN IF NOT EXISTS ""EmployeeName"" character varying(200) NULL;
                    ALTER TABLE ""PosCustomerSessionTransactions"" ADD COLUMN IF NOT EXISTS ""UsedAt"" timestamp without time zone NULL;
                    CREATE TABLE IF NOT EXISTS ""PosPrintTemplates"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(120) NOT NULL,
                        ""DocumentType"" integer NOT NULL DEFAULT 1,
                        ""PaperSize"" integer NOT NULL DEFAULT 1,
                        ""HtmlContent"" text NOT NULL DEFAULT '',
                        ""IsDefault"" boolean NOT NULL DEFAULT false,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""SourceCatalogId"" uuid NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    ALTER TABLE ""PosPrintTemplates"" ADD COLUMN IF NOT EXISTS ""SourceCatalogId"" uuid NULL;
                    CREATE TABLE IF NOT EXISTS ""PosPrintTemplateCatalogs"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""Name"" character varying(120) NOT NULL,
                        ""DocumentType"" integer NOT NULL DEFAULT 1,
                        ""PaperSize"" integer NOT NULL DEFAULT 1,
                        ""HtmlContent"" text NOT NULL DEFAULT '',
                        ""IsRecommended"" boolean NOT NULL DEFAULT false,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        ""LastModified"" timestamp without time zone,
                        ""LastModifiedBy"" text,
                        ""Deleted"" timestamp without time zone,
                        ""DeletedBy"" text
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosPrintTemplateCatalogs_DocumentType_Sort""
                        ON ""PosPrintTemplateCatalogs"" (""DocumentType"", ""SortOrder"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosPrintTemplates_SourceCatalogId""
                        ON ""PosPrintTemplates"" (""SourceCatalogId"");

                    CREATE TABLE IF NOT EXISTS ""PosStoreSellSettings"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""SellProfile"" integer NOT NULL DEFAULT 0,
                        ""DefaultSellMode"" character varying(20) NOT NULL DEFAULT 'quick',
                        ""EnableResources"" boolean NOT NULL DEFAULT false,
                        ""EnableHourlyBilling"" boolean NOT NULL DEFAULT false,
                        ""EnableSessionPacks"" boolean NOT NULL DEFAULT false,
                        ""RequireResourceOnSale"" boolean NOT NULL DEFAULT false,
                        ""ShowFloorPlan"" boolean NOT NULL DEFAULT false,
                        ""AllowProvisionalBill"" boolean NOT NULL DEFAULT false,
                        ""EnableMultiDeviceDraftLock"" boolean NOT NULL DEFAULT false,
                        ""PromptGuestCountOnOpen"" boolean NOT NULL DEFAULT false,
                        ""AllowNegativeStock"" boolean NOT NULL DEFAULT false,
                        ""ReportDayStartHour"" integer NOT NULL DEFAULT 0,
                        ""EnableCashierShift"" boolean NOT NULL DEFAULT false,
                        ""EnableQrTableOrder"" boolean NOT NULL DEFAULT false,
                        ""EnableQrOrderAutoPrint"" boolean NOT NULL DEFAULT true,
                        ""DefaultHourlyProductId"" uuid NULL,
                        ""LoyaltyEnabled"" boolean NOT NULL DEFAULT true,
                        ""LoyaltyEarnPerAmount"" numeric(18,2) NOT NULL DEFAULT 10000,
                        ""LoyaltyRedeemValue"" numeric(18,2) NOT NULL DEFAULT 100,
                        ""LoyaltyMaxRedeemPercent"" numeric(18,2) NOT NULL DEFAULT 100,
                        ""ExtraJson"" character varying(4000) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosStoreSellSettings_StoreId""
                        ON ""PosStoreSellSettings"" (""StoreId"");

                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""AllowProvisionalBill"" boolean NOT NULL DEFAULT false;
                    DO $$
                    BEGIN
                        IF NOT EXISTS (
                            SELECT 1 FROM information_schema.columns
                            WHERE table_name = 'PosStoreSellSettings'
                              AND column_name = 'EnableMultiDeviceDraftLock'
                        ) THEN
                            ALTER TABLE ""PosStoreSellSettings""
                                ADD COLUMN ""EnableMultiDeviceDraftLock"" boolean NOT NULL DEFAULT false;
                            -- Backfill 1 lần: cửa hàng sơ đồ/bàn giữ hành vi khóa đa máy cũ.
                            UPDATE ""PosStoreSellSettings""
                            SET ""EnableMultiDeviceDraftLock"" = true
                            WHERE ""Deleted"" IS NULL
                              AND (""ShowFloorPlan"" = true OR ""EnableResources"" = true);
                        END IF;
                    END $$;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""PromptGuestCountOnOpen"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""AllowNegativeStock"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""EnableCashierShift"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""EnableQrTableOrder"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""EnableQrOrderAutoPrint"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosServiceResources"" ADD COLUMN IF NOT EXISTS ""QrOrderToken"" character varying(32) NULL;
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosServiceResources_QrOrderToken""
                        ON ""PosServiceResources"" (""QrOrderToken"")
                        WHERE ""QrOrderToken"" IS NOT NULL AND ""Deleted"" IS NULL;
                    CREATE TABLE IF NOT EXISTS ""PosCashierShifts"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""OpenedAt"" timestamp without time zone NOT NULL,
                        ""OpenedByUserId"" uuid NULL,
                        ""OpenedByName"" character varying(200) NULL,
                        ""OpeningCash"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""ClosedAt"" timestamp without time zone NULL,
                        ""ClosedByUserId"" uuid NULL,
                        ""ClosedByName"" character varying(200) NULL,
                        ""CountedCash"" numeric(18,2) NULL,
                        ""ExpectedCash"" numeric(18,2) NULL,
                        ""Difference"" numeric(18,2) NULL,
                        ""Note"" character varying(500) NULL,
                        ""Status"" character varying(20) NOT NULL DEFAULT 'Open',
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" character varying(200) NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL,
                        ""CreatedBy"" character varying(200) NULL,
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" character varying(200) NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" character varying(200) NULL,
                        CONSTRAINT ""PK_PosCashierShifts"" PRIMARY KEY (""Id"")
                    );
                    ALTER TABLE ""PosCashierShifts"" ADD COLUMN IF NOT EXISTS ""LastModified"" timestamp without time zone NULL;
                    ALTER TABLE ""PosCashierShifts"" ADD COLUMN IF NOT EXISTS ""LastModifiedBy"" character varying(200) NULL;
                    CREATE INDEX IF NOT EXISTS ""IX_PosCashierShifts_Store_Status""
                        ON ""PosCashierShifts"" (""StoreId"", ""Status"");
                    UPDATE ""PosCashierShifts"" AS s
                    SET ""Status"" = 'Closed',
                        ""ClosedAt"" = COALESCE(s.""ClosedAt"", NOW()),
                        ""UpdatedAt"" = NOW()
                    FROM (
                        SELECT ""Id"" FROM (
                            SELECT ""Id"",
                                   ROW_NUMBER() OVER (
                                       PARTITION BY ""StoreId"", COALESCE(""OpenedByUserId"", '00000000-0000-0000-0000-000000000000'::uuid)
                                       ORDER BY ""OpenedAt"" DESC NULLS LAST, ""Id"" DESC) AS rn
                            FROM ""PosCashierShifts""
                            WHERE ""Status"" = 'Open' AND ""Deleted"" IS NULL
                        ) ranked WHERE rn > 1
                    ) extra
                    WHERE s.""Id"" = extra.""Id"";
                    DROP INDEX IF EXISTS ""IX_PosCashierShifts_Store_OneOpen"";
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosCashierShifts_Store_User_OneOpen""
                        ON ""PosCashierShifts"" (""StoreId"", ""OpenedByUserId"")
                        WHERE ""Status"" = 'Open' AND ""Deleted"" IS NULL AND ""OpenedByUserId"" IS NOT NULL;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""DefaultHourlyProductId"" uuid NULL;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""LoyaltyEnabled"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""LoyaltyEarnPerAmount"" numeric(18,2) NOT NULL DEFAULT 10000;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""LoyaltyRedeemValue"" numeric(18,2) NOT NULL DEFAULT 100;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""LoyaltyMaxRedeemPercent"" numeric(18,2) NOT NULL DEFAULT 100;
                    ALTER TABLE ""PosServiceResources"" ADD COLUMN IF NOT EXISTS ""DefaultServiceProductId"" uuid NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""GraceMinutes"" integer NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""RoundAfterMinutes"" integer NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""OpeningFee"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""OpeningMinutes"" integer NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""SessionPackValidDays"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""VatAmount"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""SurchargeAmount"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryFee"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""SplitFromOrderId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceStatus"" character varying(20) NOT NULL DEFAULT 'None';
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceProvider"" character varying(20) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceTransactionUuid"" character varying(36) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceNo"" character varying(30) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceSeries"" character varying(25) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceReservationCode"" character varying(50) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceCode"" character varying(50) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceIssuedAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceError"" character varying(1000) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceBuyerName"" character varying(200) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceBuyerCompanyName"" character varying(200) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceBuyerTaxCode"" character varying(50) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceBuyerAddress"" character varying(500) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceBuyerEmail"" character varying(200) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceBuyerPhone"" character varying(50) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceKind"" character varying(20) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceOriginalNo"" character varying(30) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceCancelledAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceCancelReason"" character varying(400) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceEmailSentAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""EInvoiceEmailTo"" character varying(200) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryTrackingCode"" character varying(80) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryCarrierOrderId"" character varying(120) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryCarrierCode"" character varying(30) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryLabelUrl"" character varying(500) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryProvince"" character varying(100) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryDistrict"" character varying(100) NULL;
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""DeliveryWard"" character varying(100) NULL;

                    CREATE TABLE IF NOT EXISTS ""PosShippingCarrierSettings"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""CarrierCode"" character varying(30) NOT NULL,
                        ""Enabled"" boolean NOT NULL DEFAULT false,
                        ""UseSandbox"" boolean NOT NULL DEFAULT false,
                        ""ApiToken"" character varying(2000) NULL,
                        ""ShopId"" character varying(100) NULL,
                        ""Username"" character varying(100) NULL,
                        ""Password"" character varying(2000) NULL,
                        ""ApiBaseUrl"" character varying(300) NULL,
                        ""PickupName"" character varying(120) NULL,
                        ""PickupPhone"" character varying(30) NULL,
                        ""PickupAddress"" character varying(500) NULL,
                        ""FromProvinceName"" character varying(100) NULL,
                        ""FromDistrictName"" character varying(100) NULL,
                        ""FromWardName"" character varying(100) NULL,
                        ""FromDistrictId"" character varying(40) NULL,
                        ""FromWardCode"" character varying(40) NULL,
                        ""FromProvinceId"" character varying(40) NULL,
                        ""ExtraJson"" character varying(4000) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosShippingCarrierSettings"" PRIMARY KEY (""Id"")
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosShippingCarrierSettings_StoreId_CarrierCode""
                        ON ""PosShippingCarrierSettings"" (""StoreId"", ""CarrierCode"");
                    ALTER TABLE ""PosShippingCarrierSettings"" ALTER COLUMN ""Password"" TYPE character varying(2000);

                    CREATE TABLE IF NOT EXISTS ""PosQrMenuItems"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""ShowOnTable"" boolean NOT NULL DEFAULT true,
                        ""ShowOnOnline"" boolean NOT NULL DEFAULT true,
                        ""QrPrice"" numeric(18,2) NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""CreatedBy"" text NULL,
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosQrMenuItems"" PRIMARY KEY (""Id""),
                        CONSTRAINT ""FK_PosQrMenuItems_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores""(""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_PosQrMenuItems_PosProducts_ProductId""
                            FOREIGN KEY (""ProductId"") REFERENCES ""PosProducts""(""Id"") ON DELETE CASCADE
                    );
                    ALTER TABLE ""PosQrMenuItems"" ADD COLUMN IF NOT EXISTS ""LastModified"" timestamp without time zone NULL;
                    ALTER TABLE ""PosQrMenuItems"" ADD COLUMN IF NOT EXISTS ""LastModifiedBy"" text NULL;
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosQrMenuItems_StoreId_ProductId""
                        ON ""PosQrMenuItems"" (""StoreId"", ""ProductId"");

                    CREATE INDEX IF NOT EXISTS ""IX_PosSaleOrders_Store_EInvoiceStatus""
                        ON ""PosSaleOrders"" (""StoreId"", ""EInvoiceStatus"");

                    CREATE TABLE IF NOT EXISTS ""PosEInvoiceSettings"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""Enabled"" boolean NOT NULL DEFAULT false,
                        ""Provider"" character varying(20) NOT NULL DEFAULT 'Viettel',
                        ""ApiBaseUrl"" character varying(300) NOT NULL DEFAULT 'https://api-vinvoice.viettel.vn',
                        ""Username"" character varying(100) NOT NULL DEFAULT '',
                        ""Password"" character varying(200) NOT NULL DEFAULT '',
                        ""SupplierTaxCode"" character varying(20) NOT NULL DEFAULT '',
                        ""TemplateCode"" character varying(20) NOT NULL DEFAULT '1/001',
                        ""InvoiceSeries"" character varying(25) NOT NULL DEFAULT '',
                        ""InvoiceType"" character varying(10) NOT NULL DEFAULT '1',
                        ""AskAtCheckout"" boolean NOT NULL DEFAULT true,
                        ""DefaultIssueAtCheckout"" boolean NOT NULL DEFAULT false,
                        ""TaxMode"" character varying(20) NOT NULL DEFAULT 'included',
                        ""DefaultTaxPercent"" numeric(18,2) NOT NULL DEFAULT 10,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosEInvoiceSettings"" PRIMARY KEY (""Id"")
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosEInvoiceSettings_StoreId""
                        ON ""PosEInvoiceSettings"" (""StoreId"");
                    ALTER TABLE ""PosEInvoiceSettings"" ADD COLUMN IF NOT EXISTS ""AppId"" character varying(200) NOT NULL DEFAULT '';
                    ALTER TABLE ""PosEInvoiceSettings"" ADD COLUMN IF NOT EXISTS ""ServiceAccount"" character varying(100) NOT NULL DEFAULT '';
                    ALTER TABLE ""PosEInvoiceSettings"" ADD COLUMN IF NOT EXISTS ""ServicePassword"" character varying(200) NOT NULL DEFAULT '';
                    ALTER TABLE ""PosEInvoiceSettings"" ADD COLUMN IF NOT EXISTS ""SignType"" integer NOT NULL DEFAULT 2;
                    ALTER TABLE ""PosEInvoiceSettings"" ADD COLUMN IF NOT EXISTS ""PortalUrl"" character varying(300) NOT NULL DEFAULT '';
                    ALTER TABLE ""PosEInvoiceSettings"" ADD COLUMN IF NOT EXISTS ""PrintQrOnReceipt"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosEInvoiceSettings"" ADD COLUMN IF NOT EXISTS ""SurchargeTaxPercent"" numeric(18,2) NULL;
                    ALTER TABLE ""PosEInvoiceSettings"" ADD COLUMN IF NOT EXISTS ""DeliveryFeeTaxPercent"" numeric(18,2) NULL;

                    CREATE TABLE IF NOT EXISTS ""PosBarcodeCatalog"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""Barcode"" character varying(50) NOT NULL,
                        ""Name"" character varying(500) NOT NULL,
                        ""UnitName"" character varying(100) NULL,
                        ""BrandName"" character varying(200) NULL,
                        ""CategoryName"" character varying(200) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosBarcodeCatalog"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosBarcodeCatalog_Store_Barcode""
                        ON ""PosBarcodeCatalog"" (""StoreId"", ""Barcode"");
                    ALTER TABLE ""PosBarcodeCatalog"" ADD COLUMN IF NOT EXISTS ""ImageUrl"" character varying(1000) NULL;

                    CREATE TABLE IF NOT EXISTS ""PosProductSampleCatalog"" (
                        ""Id"" uuid NOT NULL,
                        ""Barcode"" character varying(50) NULL,
                        ""Name"" character varying(500) NOT NULL,
                        ""UnitName"" character varying(100) NULL,
                        ""BrandName"" character varying(200) NULL,
                        ""CategoryName"" character varying(200) NULL,
                        ""ImageUrl"" character varying(1000) NULL,
                        ""Description"" character varying(2000) NULL,
                        ""Kind"" integer NOT NULL DEFAULT 0,
                        ""ProductType"" integer NOT NULL DEFAULT 0,
                        ""DefaultPrice"" numeric(18,2) NULL,
                        ""DefaultCostPrice"" numeric(18,2) NULL,
                        ""VatRate"" numeric(9,4) NOT NULL DEFAULT 8,
                        ""VatExempt"" boolean NOT NULL DEFAULT false,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosProductSampleCatalog"" PRIMARY KEY (""Id"")
                    );
                    ALTER TABLE ""PosProductSampleCatalog"" ADD COLUMN IF NOT EXISTS ""Description"" character varying(2000) NULL;
                    ALTER TABLE ""PosProductSampleCatalog"" ADD COLUMN IF NOT EXISTS ""DefaultCostPrice"" numeric(18,2) NULL;
                    ALTER TABLE ""PosProductSampleCatalog"" ADD COLUMN IF NOT EXISTS ""VatRate"" numeric(9,4) NOT NULL DEFAULT 8;
                    ALTER TABLE ""PosProductSampleCatalog"" ADD COLUMN IF NOT EXISTS ""VatExempt"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosProductSampleCatalog"" ADD COLUMN IF NOT EXISTS ""SellProfiles"" character varying(200) NULL;
                    ALTER TABLE ""PosProductSampleCatalog"" ADD COLUMN IF NOT EXISTS ""ServiceBillingMode"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProductSampleCatalog"" ADD COLUMN IF NOT EXISTS ""SessionPackCount"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProductSampleCatalog"" ADD COLUMN IF NOT EXISTS ""SessionPackValidDays"" integer NOT NULL DEFAULT 0;
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductSampleCatalog_Barcode""
                        ON ""PosProductSampleCatalog"" (""Barcode"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductSampleCatalog_Kind_Sort""
                        ON ""PosProductSampleCatalog"" (""Kind"", ""SortOrder"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductSampleCatalog_ProductType""
                        ON ""PosProductSampleCatalog"" (""ProductType"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductSampleCatalog_Name""
                        ON ""PosProductSampleCatalog"" (""Name"");

                    CREATE TABLE IF NOT EXISTS ""PosProductSampleCategory"" (
                        ""Id"" uuid NOT NULL,
                        ""Name"" character varying(200) NOT NULL,
                        ""ParentId"" uuid NULL,
                        ""Kind"" integer NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosProductSampleCategory"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductSampleCategory_Name""
                        ON ""PosProductSampleCategory"" (""Name"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductSampleCategory_Kind_Sort""
                        ON ""PosProductSampleCategory"" (""Kind"", ""SortOrder"");
                    ALTER TABLE ""PosProductSampleCatalog"" ADD COLUMN IF NOT EXISTS ""CategoryId"" uuid NULL;
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductSampleCatalog_CategoryId""
                        ON ""PosProductSampleCatalog"" (""CategoryId"");

                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""MaxAccessDevices"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""AllowWeb"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""AllowMobile"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""MaxBranches"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""AllowFcm"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""AllowedFcmCategories"" text NOT NULL DEFAULT '[]';
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""IsPublic"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""ServicePackages"" ADD COLUMN IF NOT EXISTS ""DataRetentionJson"" text NOT NULL DEFAULT '{{}}';
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""MaxAccessDevices"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""AllowWeb"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""AllowMobile"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""MaxBranches"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""AllowFcm"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""AllowedFcmCategories"" text NOT NULL DEFAULT '[]';

                    CREATE TABLE IF NOT EXISTS ""StoreAccessDevices"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""UserId"" uuid NULL,
                        ""DeviceKey"" character varying(80) NOT NULL,
                        ""Platform"" character varying(20) NOT NULL DEFAULT 'web',
                        ""DeviceName"" character varying(200) NULL,
                        ""LastSeenAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_StoreAccessDevices"" PRIMARY KEY (""Id"")
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_StoreAccessDevices_Store_DeviceKey""
                        ON ""StoreAccessDevices"" (""StoreId"", ""DeviceKey"");

                    CREATE TABLE IF NOT EXISTS ""ServerMetricSamples"" (
                        ""Id"" uuid NOT NULL,
                        ""SampledAt"" timestamp without time zone NOT NULL,
                        ""CpuPercent"" double precision NOT NULL,
                        ""RamPercent"" double precision NOT NULL,
                        ""RamUsedMb"" bigint NOT NULL DEFAULT 0,
                        ""RamTotalMb"" bigint NOT NULL DEFAULT 0,
                        ""ProcessWorkingSetMb"" bigint NOT NULL DEFAULT 0,
                        ""Source"" character varying(20) NOT NULL DEFAULT 'unknown',
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        CONSTRAINT ""PK_ServerMetricSamples"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_ServerMetricSamples_SampledAt""
                        ON ""ServerMetricSamples"" (""SampledAt"");

                    CREATE TABLE IF NOT EXISTS ""PosKitchenVoidSlips"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""SaleOrderId"" uuid NULL,
                        ""OrderNo"" character varying(40) NULL,
                        ""ResourceSessionId"" uuid NULL,
                        ""ServiceResourceId"" uuid NULL,
                        ""ResourceName"" character varying(120) NULL,
                        ""ProductId"" uuid NULL,
                        ""ProductName"" character varying(200) NOT NULL,
                        ""UnitName"" character varying(40) NULL,
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""LineNote"" character varying(300) NULL,
                        ""AfterBillRequested"" boolean NOT NULL DEFAULT false,
                        ""Printed"" boolean NOT NULL DEFAULT false,
                        ""VoidedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""VoidedBy"" character varying(200) NULL,
                        ""DeviceName"" character varying(120) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosKitchenVoidSlips"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosKitchenVoidSlips_Store_VoidedAt""
                        ON ""PosKitchenVoidSlips"" (""StoreId"", ""VoidedAt"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosKitchenVoidSlips_Store_AfterBill""
                        ON ""PosKitchenVoidSlips"" (""StoreId"", ""AfterBillRequested"", ""VoidedAt"");
                    ALTER TABLE ""PosKitchenVoidSlips"" ADD COLUMN IF NOT EXISTS ""Reason"" character varying(80) NULL;
                    ALTER TABLE ""PosKitchenVoidSlips"" ADD COLUMN IF NOT EXISTS ""DetailNote"" character varying(500) NULL;
                    ALTER TABLE ""PosKitchenVoidSlips"" ADD COLUMN IF NOT EXISTS ""KdsAckedAt"" timestamp without time zone NULL;

                    CREATE TABLE IF NOT EXISTS ""PosCancelReturnAudits"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""ActionType"" character varying(40) NOT NULL,
                        ""Reason"" character varying(80) NULL,
                        ""DetailNote"" character varying(500) NULL,
                        ""AfterProvisionalBill"" boolean NOT NULL DEFAULT false,
                        ""SaleOrderId"" uuid NULL,
                        ""OrderNo"" character varying(40) NULL,
                        ""ResourceSessionId"" uuid NULL,
                        ""ServiceResourceId"" uuid NULL,
                        ""ResourceName"" character varying(120) NULL,
                        ""ProductId"" uuid NULL,
                        ""ProductName"" character varying(200) NULL,
                        ""UnitName"" character varying(40) NULL,
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""Amount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""OccurredAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""Actor"" character varying(200) NULL,
                        ""DeviceName"" character varying(120) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosCancelReturnAudits"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosCancelReturnAudits_Store_Occurred""
                        ON ""PosCancelReturnAudits"" (""StoreId"", ""OccurredAt"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosCancelReturnAudits_Store_Action""
                        ON ""PosCancelReturnAudits"" (""StoreId"", ""ActionType"", ""OccurredAt"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosCancelReturnAudits_Store_AfterProv""
                        ON ""PosCancelReturnAudits"" (""StoreId"", ""AfterProvisionalBill"", ""OccurredAt"");

                    CREATE TABLE IF NOT EXISTS ""PosPaymentGatewaySettings"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""DefaultTransferProvider"" integer NOT NULL DEFAULT 0,
                        ""TingeeEnabled"" boolean NOT NULL DEFAULT false,
                        ""TingeeClientId"" character varying(100) NULL,
                        ""TingeeSecretKey"" character varying(300) NULL,
                        ""TingeeVaAccountNumber"" character varying(100) NULL,
                        ""TingeeMerchantId"" character varying(50) NULL,
                        ""TingeeShopId"" character varying(50) NULL,
                        ""TingeeWebhookSecret"" character varying(300) NULL,
                        ""ExtraJson"" character varying(4000) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosPaymentGatewaySettings"" PRIMARY KEY (""Id"")
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosPaymentGatewaySettings_StoreId""
                        ON ""PosPaymentGatewaySettings"" (""StoreId"");

                    ALTER TABLE ""PosPaymentGatewaySettings""
                        ADD COLUMN IF NOT EXISTS ""TingeeShopId"" character varying(50) NULL;

                    CREATE TABLE IF NOT EXISTS ""PosStoreNotificationCredits"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""RemainingCount"" integer NOT NULL DEFAULT 0,
                        ""TotalGranted"" integer NOT NULL DEFAULT 0,
                        ""TotalConsumed"" integer NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosStoreNotificationCredits"" PRIMARY KEY (""Id"")
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosStoreNotificationCredits_StoreId""
                        ON ""PosStoreNotificationCredits"" (""StoreId"");

                    CREATE TABLE IF NOT EXISTS ""PosNotificationCreditPackages"" (
                        ""Id"" uuid NOT NULL,
                        ""Name"" character varying(120) NOT NULL,
                        ""CreditCount"" integer NOT NULL DEFAULT 0,
                        ""Price"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""IsPublic"" boolean NOT NULL DEFAULT true,
                        ""Description"" character varying(500) NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosNotificationCreditPackages"" PRIMARY KEY (""Id"")
                    );

                    CREATE TABLE IF NOT EXISTS ""PosNotificationCreditPurchases"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""PackageId"" uuid NULL,
                        ""CreditCount"" integer NOT NULL DEFAULT 0,
                        ""AmountPaid"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""ExternalPaymentRef"" character varying(120) NULL,
                        ""PaidAt"" timestamp without time zone NULL,
                        ""Note"" character varying(500) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosNotificationCreditPurchases"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosNotificationCreditPurchases_Store_Status""
                        ON ""PosNotificationCreditPurchases"" (""StoreId"", ""Status"");

                    CREATE TABLE IF NOT EXISTS ""PosNotificationCreditLedgers"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""Delta"" integer NOT NULL DEFAULT 0,
                        ""BalanceAfter"" integer NOT NULL DEFAULT 0,
                        ""Source"" integer NOT NULL DEFAULT 0,
                        ""ReferenceId"" uuid NULL,
                        ""ProviderTransactionCode"" character varying(120) NULL,
                        ""Provider"" integer NULL,
                        ""Note"" character varying(500) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosNotificationCreditLedgers"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosNotificationCreditLedgers_Store_Created""
                        ON ""PosNotificationCreditLedgers"" (""StoreId"", ""CreatedAt"");
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosNotificationCreditLedgers_ProviderTxn""
                        ON ""PosNotificationCreditLedgers"" (""ProviderTransactionCode"")
                        WHERE ""ProviderTransactionCode"" IS NOT NULL AND ""Deleted"" IS NULL;

                    CREATE TABLE IF NOT EXISTS ""PosTransferPaymentIntents"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""SaleOrderId"" uuid NULL,
                        ""ExternalOrderId"" character varying(100) NOT NULL,
                        ""OrderNo"" character varying(40) NULL,
                        ""AmountExpected"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Provider"" integer NOT NULL DEFAULT 1,
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""ProviderTransactionCode"" character varying(120) NULL,
                        ""TransferContent"" character varying(500) NULL,
                        ""ConfirmedAt"" timestamp without time zone NULL,
                        ""CompletedAt"" timestamp without time zone NULL,
                        ""ExpiresAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""TableName"" character varying(200) NULL,
                        ""RawWebhookJson"" character varying(2000) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosTransferPaymentIntents"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosTransferPaymentIntents_Store_Status""
                        ON ""PosTransferPaymentIntents"" (""StoreId"", ""Status"", ""CreatedAt"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosTransferPaymentIntents_Store_ExternalOrder""
                        ON ""PosTransferPaymentIntents"" (""StoreId"", ""ExternalOrderId"");

                    CREATE TABLE IF NOT EXISTS ""PosPaymentWebhookEvents"" (
                        ""Id"" uuid NOT NULL,
                        ""StoreId"" uuid NULL,
                        ""Provider"" integer NOT NULL DEFAULT 1,
                        ""ProviderTransactionCode"" character varying(120) NULL,
                        ""EventType"" character varying(80) NULL,
                        ""SignatureValid"" boolean NOT NULL DEFAULT false,
                        ""ResultCode"" character varying(10) NULL,
                        ""TransferIntentId"" uuid NULL,
                        ""PayloadJson"" character varying(8000) NULL,
                        ""ReceivedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosPaymentWebhookEvents"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosPaymentWebhookEvents_Provider_Txn""
                        ON ""PosPaymentWebhookEvents"" (""Provider"", ""ProviderTransactionCode"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosPaymentWebhookEvents_ReceivedAt""
                        ON ""PosPaymentWebhookEvents"" (""ReceivedAt"");

                    CREATE TABLE IF NOT EXISTS ""PosPlatformNotificationCredits"" (
                        ""Id"" uuid NOT NULL,
                        ""RemainingCount"" integer NOT NULL DEFAULT 0,
                        ""TotalPurchased"" integer NOT NULL DEFAULT 0,
                        ""TotalAllocated"" integer NOT NULL DEFAULT 0,
                        ""LastCostPerCredit"" numeric(18,2) NOT NULL DEFAULT 200,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosPlatformNotificationCredits"" PRIMARY KEY (""Id"")
                    );

                    CREATE TABLE IF NOT EXISTS ""PosPlatformNotificationCreditLedgers"" (
                        ""Id"" uuid NOT NULL,
                        ""Delta"" integer NOT NULL DEFAULT 0,
                        ""BalanceAfter"" integer NOT NULL DEFAULT 0,
                        ""Source"" integer NOT NULL DEFAULT 0,
                        ""StoreId"" uuid NULL,
                        ""ReferenceId"" uuid NULL,
                        ""Note"" character varying(500) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosPlatformNotificationCreditLedgers"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosPlatformNotificationCreditLedgers_Created""
                        ON ""PosPlatformNotificationCreditLedgers"" (""CreatedAt"");

                    CREATE TABLE IF NOT EXISTS ""PosPlatformTingeeSettings"" (
                        ""Id"" uuid NOT NULL,
                        ""TingeeEnabled"" boolean NOT NULL DEFAULT false,
                        ""TingeeClientId"" character varying(100) NULL,
                        ""TingeeSecretKey"" character varying(300) NULL,
                        ""TingeeWebhookSecret"" character varying(300) NULL,
                        ""ApiEnvironment"" character varying(20) NOT NULL DEFAULT 'Production',
                        ""ApiBaseUrlOverride"" character varying(200) NULL,
                        ""DefaultVaAccountNumber"" character varying(100) NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        CONSTRAINT ""PK_PosPlatformTingeeSettings"" PRIMARY KEY (""Id"")
                    );

                    -- Không còn dùng «cần dọn» — bàn trống ngay sau thanh toán.
                    UPDATE ""PosServiceResources"" SET ""NeedsCleaning"" = false
                    WHERE ""NeedsCleaning"" = true;

                    CREATE TABLE IF NOT EXISTS ""PosProductToppingOptions"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""ToppingProductId"" uuid NOT NULL,
                        ""ExtraPrice"" numeric(18,2) NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosProductToppingOptions_Store_Product""
                        ON ""PosProductToppingOptions"" (""StoreId"", ""ProductId"");

                    CREATE TABLE IF NOT EXISTS ""PosToppingGroups"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(200) NOT NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosToppingGroups_Store""
                        ON ""PosToppingGroups"" (""StoreId"");

                    CREATE TABLE IF NOT EXISTS ""PosToppingGroupItems"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""GroupId"" uuid NOT NULL,
                        ""ToppingProductId"" uuid NOT NULL,
                        ""ExtraPrice"" numeric(18,2) NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosToppingGroupItems_Store_Group""
                        ON ""PosToppingGroupItems"" (""StoreId"", ""GroupId"");

                    CREATE TABLE IF NOT EXISTS ""PosProductToppingGroupLinks"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""GroupId"" uuid NOT NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosProductToppingGroupLinks_Store_Product_Group""
                        ON ""PosProductToppingGroupLinks"" (""StoreId"", ""ProductId"", ""GroupId"");

                    CREATE TABLE IF NOT EXISTS ""PosQuickSellNotes"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(200) NOT NULL,
                        ""Description"" character varying(500) NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosQuickSellNotes_Store""
                        ON ""PosQuickSellNotes"" (""StoreId"");

                    CREATE TABLE IF NOT EXISTS ""PosQuickSellNoteItems"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""NoteId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""Qty"" numeric(18,3) NOT NULL DEFAULT 1,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosQuickSellNoteItems_Store_Note""
                        ON ""PosQuickSellNoteItems"" (""StoreId"", ""NoteId"");
                    ALTER TABLE ""PosQuickSellNoteItems"" ADD COLUMN IF NOT EXISTS ""VariantId"" uuid NULL;
                    ALTER TABLE ""PosQuickSellNoteItems"" ADD COLUMN IF NOT EXISTS ""UnitId"" uuid NULL;

                    CREATE TABLE IF NOT EXISTS ""GeminiUsageLogs"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NULL,
                        ""Feature"" character varying(120) NOT NULL DEFAULT '',
                        ""Model"" character varying(60) NOT NULL DEFAULT '',
                        ""ApiKeyMask"" character varying(80) NULL,
                        ""SharedKey"" boolean NOT NULL DEFAULT false,
                        ""PromptTokens"" integer NOT NULL DEFAULT 0,
                        ""AnswerTokens"" integer NOT NULL DEFAULT 0,
                        ""ThoughtTokens"" integer NOT NULL DEFAULT 0,
                        ""TotalTokens"" integer NOT NULL DEFAULT 0,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL
                    );
                    -- Báo cáo luôn lọc theo cửa hàng rồi tới khoảng ngày.
                    CREATE INDEX IF NOT EXISTS ""IX_GeminiUsageLogs_Store_CreatedAt""
                        ON ""GeminiUsageLogs"" (""StoreId"", ""CreatedAt"");

                    CREATE TABLE IF NOT EXISTS ""PosResourceReservations"" (
                        ""Id"" uuid PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""ResourceId"" uuid NOT NULL,
                        ""CustomerId"" uuid NULL,
                        ""CustomerName"" character varying(200) NOT NULL DEFAULT '',
                        ""Phone"" character varying(30) NULL,
                        ""GuestCount"" integer NOT NULL DEFAULT 1,
                        ""ReservedAt"" timestamp without time zone NOT NULL,
                        ""ReservedUntil"" timestamp without time zone NULL,
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""PreOrderJson"" text NULL,
                        ""Note"" character varying(500) NULL,
                        ""SeatedSessionId"" uuid NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""CreatedBy"" text NULL,
                        ""UpdatedBy"" text NULL,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosResourceReservations_Store_Resource_Status""
                        ON ""PosResourceReservations"" (""StoreId"", ""ResourceId"", ""Status"");
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""DepositAmount"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""DepositPaid"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""DepositStatus"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""DepositPaymentMethod"" character varying(50) NULL;
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""DepositPaidAt"" timestamp without time zone NULL;
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""DepositAppliedOrderId"" uuid NULL;
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""DurationMinutes"" integer NULL;
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""ServiceProductId"" uuid NULL;
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""AssignedEmployeeId"" uuid NULL;
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""Occasion"" character varying(40) NULL;
                    ALTER TABLE ""PosResourceReservations"" ADD COLUMN IF NOT EXISTS ""SpecialRequest"" character varying(500) NULL;
                    CREATE INDEX IF NOT EXISTS ""IX_PosResourceReservations_Store_Status_Until""
                        ON ""PosResourceReservations"" (""StoreId"", ""Status"", ""ReservedUntil"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosResourceReservations_Store_Employee_Slot""
                        ON ""PosResourceReservations"" (""StoreId"", ""AssignedEmployeeId"", ""Status"", ""ReservedAt"");

                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""SortOrder"" integer NOT NULL DEFAULT 0;
                    CREATE INDEX IF NOT EXISTS ""IX_PosProducts_Store_SortOrder""
                        ON ""PosProducts"" (""StoreId"", ""SortOrder"");
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""LengthCm"" numeric(18,2) NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""WidthCm"" numeric(18,2) NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""HeightCm"" numeric(18,2) NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""DailySoldOutOn"" timestamp without time zone NULL;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""CommissionMode"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""CommissionPercent"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""CommissionFixed"" numeric(18,2) NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""ComboTrackStock"" boolean NOT NULL DEFAULT true;
                    ALTER TABLE ""PosProducts"" ADD COLUMN IF NOT EXISTS ""ToppingTrackStock"" boolean NOT NULL DEFAULT true;
                    DO $$
                    BEGIN
                        IF EXISTS (
                            SELECT 1 FROM information_schema.tables
                            WHERE table_schema = 'public' AND table_name = 'PosProductComboLines'
                        ) AND NOT EXISTS (
                            SELECT 1 FROM information_schema.columns
                            WHERE table_schema = 'public' AND table_name = 'PosProductComboLines'
                              AND column_name = 'TrackStock'
                        ) THEN
                            ALTER TABLE ""PosProductComboLines"" ADD COLUMN ""TrackStock"" boolean NOT NULL DEFAULT true;
                            UPDATE ""PosProductComboLines"" l
                            SET ""TrackStock"" = false
                            FROM ""PosProducts"" p
                            WHERE l.""ComponentProductId"" = p.""Id"" AND p.""ProductType"" = 1;
                        END IF;
                    END $$;
                    CREATE TABLE IF NOT EXISTS ""PosQuotes"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteNo"" character varying(30) NOT NULL DEFAULT '',
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""CustomerId"" uuid NULL,
                        ""CustomerName"" character varying(200) NULL,
                        ""CustomerPhone"" character varying(50) NULL,
                        ""CustomerAddress"" character varying(500) NULL,
                        ""ValidUntil"" timestamp without time zone NULL,
                        ""IssuedAt"" timestamp without time zone NULL,
                        ""IssuedBy"" character varying(200) NULL,
                        ""SubTotal"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Discount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""VatAmount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Total"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""Note"" character varying(1000) NULL,
                        ""Terms"" character varying(2000) NULL,
                        ""PrintTemplateId"" uuid NULL,
                        ""Revision"" integer NOT NULL DEFAULT 1,
                        ""QuotedBy"" character varying(200) NULL,
                        ""QuotedByEmployeeId"" uuid NULL,
                        CONSTRAINT ""PK_PosQuotes"" PRIMARY KEY (""Id"")
                    );
                    CREATE TABLE IF NOT EXISTS ""PosQuoteLines"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteId"" uuid NOT NULL,
                        ""ProductId"" uuid NULL,
                        ""ProductCode"" character varying(50) NULL,
                        ""ProductName"" character varying(500) NOT NULL DEFAULT '',
                        ""UnitName"" character varying(100) NULL,
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 1,
                        ""UnitPrice"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""DiscountAmount"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""VatRate"" numeric(5,2) NOT NULL DEFAULT 0,
                        ""LineTotal"" numeric(18,2) NOT NULL DEFAULT 0,
                        ""LineNote"" character varying(500) NULL,
                        ""SortOrder"" integer NOT NULL DEFAULT 0,
                        CONSTRAINT ""PK_PosQuoteLines"" PRIMARY KEY (""Id"")
                    );
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""CommercialStage"" integer NOT NULL DEFAULT 0;
                    ALTER TABLE ""PosStockIssues"" ADD COLUMN IF NOT EXISTS ""QuoteId"" uuid NULL;
                    CREATE TABLE IF NOT EXISTS ""PosQuoteDocuments"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteId"" uuid NOT NULL,
                        ""Kind"" integer NOT NULL DEFAULT 0,
                        ""DocNo"" character varying(30) NOT NULL DEFAULT '',
                        ""Title"" character varying(200) NOT NULL DEFAULT '',
                        ""HtmlContent"" text NOT NULL DEFAULT '',
                        ""Note"" character varying(1000) NULL,
                        ""IssuedAt"" timestamp without time zone NULL,
                        ""IssuedBy"" character varying(200) NULL,
                        ""PrintTemplateId"" uuid NULL,
                        ""StockIssueId"" uuid NULL,
                        CONSTRAINT ""PK_PosQuoteDocuments"" PRIMARY KEY (""Id"")
                    );
                    CREATE TABLE IF NOT EXISTS ""PosQuoteActivities"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""QuoteId"" uuid NOT NULL,
                        ""Kind"" character varying(30) NOT NULL DEFAULT 'Note',
                        ""Content"" character varying(2000) NOT NULL DEFAULT '',
                        ""NextFollowUpAt"" timestamp without time zone NULL,
                        ""EmployeeId"" uuid NULL,
                        CONSTRAINT ""PK_PosQuoteActivities"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosQuoteActivities_QuoteId"" ON ""PosQuoteActivities"" (""QuoteId"");
                    ALTER TABLE ""PosQuoteActivities"" ADD COLUMN IF NOT EXISTS ""PotentialScore"" integer NULL;
                    ALTER TABLE ""PosQuotes"" ADD COLUMN IF NOT EXISTS ""PotentialScore"" integer NULL;
                    CREATE INDEX IF NOT EXISTS ""IX_PosQuotes_Store_QuotedByEmp"" ON ""PosQuotes"" (""StoreId"", ""QuotedByEmployeeId"");
                    CREATE TABLE IF NOT EXISTS ""PosStoreCommercialProfiles"" (
                        ""Id"" uuid NOT NULL,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone NULL,
                        ""UpdatedBy"" text NULL,
                        ""CreatedBy"" text NULL,
                        ""IsActive"" boolean NOT NULL DEFAULT true,
                        ""LastModified"" timestamp without time zone NULL,
                        ""LastModifiedBy"" text NULL,
                        ""Deleted"" timestamp without time zone NULL,
                        ""DeletedBy"" text NULL,
                        ""StoreId"" uuid NOT NULL,
                        ""CompanyName"" character varying(300) NULL,
                        ""TaxCode"" character varying(30) NULL,
                        ""Address"" character varying(500) NULL,
                        ""Phone"" character varying(50) NULL,
                        ""Email"" character varying(200) NULL,
                        ""BankAccountNumber"" character varying(50) NULL,
                        ""BankName"" character varying(200) NULL,
                        ""BankAccountHolder"" character varying(200) NULL,
                        ""LegalRepresentative"" character varying(200) NULL,
                        ""LegalTitle"" character varying(100) NULL,
                        CONSTRAINT ""PK_PosStoreCommercialProfiles"" PRIMARY KEY (""Id"")
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosStoreCommercialProfiles_StoreId""
                        ON ""PosStoreCommercialProfiles"" (""StoreId"");
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""EnableStaffCommission"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosStoreSellSettings"" ADD COLUMN IF NOT EXISTS ""RequireStaffOnService"" boolean NOT NULL DEFAULT false;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""AssignedEmployeeId"" uuid NULL;
                    ALTER TABLE ""PosSaleOrderLines"" ADD COLUMN IF NOT EXISTS ""StaffAssignmentsJson"" text NULL;
                    ALTER TABLE ""PosCustomerSessionTransactions"" ADD COLUMN IF NOT EXISTS ""EmployeeId"" uuid NULL;
                    ALTER TABLE ""PosCustomerSessionTransactions"" ADD COLUMN IF NOT EXISTS ""EmployeeName"" character varying(200) NULL;
                    ALTER TABLE ""PosCustomerSessionTransactions"" ADD COLUMN IF NOT EXISTS ""UsedAt"" timestamp without time zone NULL;
                ");
                }
                catch (Exception posBootstrapEx)
                {
                    logger.LogError(posBootstrapEx,
                        "POS/schema bootstrap batch failed; isolated ServicePackage/Store columns were already applied. Remaining SQL continues.");
                }

                // WorkSchedules: ensure per-shift unique index
                await context.Database.ExecuteSqlRawAsync(@"
                    DROP INDEX IF EXISTS ""IX_WorkSchedules_Employee_Date"";
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_WorkSchedules_Employee_Date_Shift""
                        ON ""WorkSchedules"" (""EmployeeId"", ""Date"", ""ShiftId"");
                ");

                // OrgAssignments: fix index to allow multiple assignments per person as long as one is active
                await context.Database.ExecuteSqlRawAsync(@"
                    DO $$ BEGIN
                        DROP INDEX IF EXISTS ""IX_OrgAssignments_Emp_Dept_Pos"";
                        IF NOT EXISTS (
                            SELECT 1 FROM pg_indexes WHERE indexname = 'IX_OrgAssignments_Emp_Dept_Pos_Active'
                        ) THEN
                            CREATE UNIQUE INDEX ""IX_OrgAssignments_Emp_Dept_Pos_Active""
                                ON ""OrgAssignments"" (""EmployeeId"", ""DepartmentId"", ""PositionId"")
                                WHERE ""Deleted"" IS NULL AND ""EndDate"" IS NULL;
                        END IF;
                    END $$;
                ");

                // AttendanceLogs: unique index on (DeviceId, PIN, AttendanceTime)
                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE UNIQUE INDEX IF NOT EXISTS ""UX_Attendance_Device_Pin_Time""
                        ON ""AttendanceLogs"" (""DeviceId"", ""PIN"", ""AttendanceTime"");
                ");

                // FK → AttendanceLogs: ON DELETE SET NULL (xóa chấm công / phiếu duyệt xóa)
                try
                {
                    await context.Database.ExecuteSqlRawAsync(@"
                        DO $$
                        DECLARE r RECORD;
                        DECLARE att_oid oid;
                        BEGIN
                            SELECT c.oid INTO att_oid
                            FROM pg_class c
                            JOIN pg_namespace n ON n.oid = c.relnamespace
                            WHERE n.nspname = 'public' AND c.relname = 'AttendanceLogs';
                            IF att_oid IS NULL THEN
                                RETURN;
                            END IF;

                            FOR r IN
                                SELECT c.conname, t.relname AS tbl
                                FROM pg_constraint c
                                JOIN pg_class t ON c.conrelid = t.oid
                                WHERE c.contype = 'f'
                                  AND c.confrelid = att_oid
                                  AND t.relname IN (
                                      'AttendanceCorrectionRequests','PenaltyTickets',
                                      'MealRecords','Shifts')
                            LOOP
                                EXECUTE format(
                                    'ALTER TABLE %I DROP CONSTRAINT %I',
                                    r.tbl, r.conname);
                            END LOOP;

                            IF NOT EXISTS (
                                SELECT 1 FROM pg_constraint
                                WHERE conname = 'FK_AttendanceCorrectionRequests_AttendanceLogs_AttendanceId')
                            THEN
                                ALTER TABLE ""AttendanceCorrectionRequests""
                                    ADD CONSTRAINT ""FK_AttendanceCorrectionRequests_AttendanceLogs_AttendanceId""
                                    FOREIGN KEY (""AttendanceId"") REFERENCES ""AttendanceLogs""(""Id"")
                                    ON DELETE SET NULL;
                            END IF;

                            IF NOT EXISTS (
                                SELECT 1 FROM pg_constraint
                                WHERE conname = 'FK_PenaltyTickets_AttendanceLogs_AttendanceId')
                            THEN
                                ALTER TABLE ""PenaltyTickets""
                                    ADD CONSTRAINT ""FK_PenaltyTickets_AttendanceLogs_AttendanceId""
                                    FOREIGN KEY (""AttendanceId"") REFERENCES ""AttendanceLogs""(""Id"")
                                    ON DELETE SET NULL;
                            END IF;

                            IF NOT EXISTS (
                                SELECT 1 FROM pg_constraint
                                WHERE conname = 'FK_MealRecords_AttendanceLogs_AttendanceId')
                            THEN
                                ALTER TABLE ""MealRecords""
                                    ADD CONSTRAINT ""FK_MealRecords_AttendanceLogs_AttendanceId""
                                    FOREIGN KEY (""AttendanceId"") REFERENCES ""AttendanceLogs""(""Id"")
                                    ON DELETE SET NULL;
                            END IF;

                            IF NOT EXISTS (
                                SELECT 1 FROM pg_constraint WHERE conname = 'FK_Shifts_AttendanceLogs_CheckIn')
                            THEN
                                ALTER TABLE ""Shifts""
                                    ADD CONSTRAINT ""FK_Shifts_AttendanceLogs_CheckIn""
                                    FOREIGN KEY (""CheckInAttendanceId"") REFERENCES ""AttendanceLogs""(""Id"")
                                    ON DELETE SET NULL;
                            END IF;

                            IF NOT EXISTS (
                                SELECT 1 FROM pg_constraint WHERE conname = 'FK_Shifts_AttendanceLogs_CheckOut')
                            THEN
                                ALTER TABLE ""Shifts""
                                    ADD CONSTRAINT ""FK_Shifts_AttendanceLogs_CheckOut""
                                    FOREIGN KEY (""CheckOutAttendanceId"") REFERENCES ""AttendanceLogs""(""Id"")
                                    ON DELETE SET NULL;
                            END IF;
                        END $$;
                    ");
                }
                catch (Exception fkEx)
                {
                    logger.LogWarning(fkEx,
                        "AttendanceLogs FK repair skipped (non-fatal). Delete-unlink still uses AttendanceDeletePreparer SQL.");
                }

                // InternalCommunications: public share token index
                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_InternalCommunications_PublicShareToken""
                        ON ""InternalCommunications"" (""PublicShareToken"")
                        WHERE ""PublicShareToken"" IS NOT NULL;
                ");

                // MaintenanceWindows table
                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""MaintenanceWindows"" (
                        ""Id""                     uuid         NOT NULL PRIMARY KEY,
                        ""Title""                  varchar(200) NOT NULL DEFAULT '',
                        ""Message""                text         NOT NULL DEFAULT '',
                        ""StartAt""                timestamp    NOT NULL DEFAULT NOW(),
                        ""EndAt""                  timestamp    NOT NULL DEFAULT NOW(),
                        ""AffectedModulesJson""    jsonb        NULL,
                        ""IsActive""               boolean      NOT NULL DEFAULT false,
                        ""BlockAccess""            boolean      NOT NULL DEFAULT true,
                        ""NotifyBeforeMinutesCsv"" varchar(100) NULL,
                        ""NotifiedMinutesCsv""     varchar(100) NULL,
                        ""StartNotified""          boolean      NOT NULL DEFAULT false,
                        ""EndNotified""            boolean      NOT NULL DEFAULT false,
                        ""CreatedByUserId""        uuid         NOT NULL DEFAULT gen_random_uuid(),
                        ""CreatedAt""              timestamp    NOT NULL DEFAULT (now() AT TIME ZONE 'utc'),
                        ""CreatedBy""              text         NULL,
                        ""UpdatedAt""              timestamp    NULL,
                        ""UpdatedBy""              text         NULL
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_MaintenanceWindows_Active_Range""
                        ON ""MaintenanceWindows"" (""IsActive"", ""StartAt"", ""EndAt"");
                ");

                // Fix EmployeeTaxDeductions column names (lowercase → PascalCase)
                await context.Database.ExecuteSqlRawAsync(@"
                    DO $$
                    BEGIN
                        IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'EmployeeTaxDeductions' AND column_name = 'id') THEN
                            ALTER TABLE ""EmployeeTaxDeductions"" RENAME COLUMN ""id"" TO ""Id"";
                            ALTER TABLE ""EmployeeTaxDeductions"" RENAME COLUMN ""employeeid"" TO ""EmployeeId"";
                            ALTER TABLE ""EmployeeTaxDeductions"" RENAME COLUMN ""numberofdependents"" TO ""NumberOfDependents"";
                            ALTER TABLE ""EmployeeTaxDeductions"" RENAME COLUMN ""mandatoryinsurance"" TO ""MandatoryInsurance"";
                            ALTER TABLE ""EmployeeTaxDeductions"" RENAME COLUMN ""otherexemptions"" TO ""OtherExemptions"";
                            ALTER TABLE ""EmployeeTaxDeductions"" RENAME COLUMN ""storeid"" TO ""StoreId"";
                            ALTER TABLE ""EmployeeTaxDeductions"" RENAME COLUMN ""createdat"" TO ""CreatedAt"";
                            ALTER TABLE ""EmployeeTaxDeductions"" RENAME COLUMN ""updatedat"" TO ""UpdatedAt"";
                            ALTER TABLE ""EmployeeTaxDeductions"" RENAME COLUMN ""updatedby"" TO ""UpdatedBy"";
                            ALTER TABLE ""EmployeeTaxDeductions"" RENAME COLUMN ""createdby"" TO ""CreatedBy"";
                        END IF;
                    END $$;");

                // Notification Categories & Preferences tables
                // Feedbacks table
                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""Feedbacks"" (
                        ""Id"" UUID NOT NULL PRIMARY KEY,
                        ""SenderEmployeeId"" UUID,
                        ""IsAnonymous"" BOOLEAN NOT NULL DEFAULT FALSE,
                        ""RecipientEmployeeId"" UUID,
                        ""Title"" VARCHAR(300) NOT NULL,
                        ""Content"" VARCHAR(5000) NOT NULL,
                        ""Category"" VARCHAR(50) NOT NULL DEFAULT 'General',
                        ""Status"" VARCHAR(30) NOT NULL DEFAULT 'Pending',
                        ""Response"" VARCHAR(5000),
                        ""RespondedByEmployeeId"" UUID,
                        ""RespondedAt"" TIMESTAMP WITHOUT TIME ZONE,
                        ""StoreId"" UUID,
                        ""CreatedAt"" TIMESTAMP WITHOUT TIME ZONE NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" TIMESTAMP WITHOUT TIME ZONE,
                        ""UpdatedBy"" TEXT,
                        ""CreatedBy"" TEXT
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_Feedbacks_StoreId_Status"" ON ""Feedbacks"" (""StoreId"", ""Status"");
                    CREATE INDEX IF NOT EXISTS ""IX_Feedbacks_SenderEmployeeId"" ON ""Feedbacks"" (""SenderEmployeeId"");
                    CREATE INDEX IF NOT EXISTS ""IX_Feedbacks_RecipientEmployeeId"" ON ""Feedbacks"" (""RecipientEmployeeId"");
                    ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""ImageUrls"" VARCHAR(2000);
                    ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""IsActive"" BOOLEAN NOT NULL DEFAULT TRUE;
                    ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""LastModified"" TIMESTAMP WITHOUT TIME ZONE;
                    ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""LastModifiedBy"" TEXT;
                    ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""Deleted"" TIMESTAMP WITHOUT TIME ZONE;
                    ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""DeletedBy"" TEXT;
                ");

                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""FeedbackReplies"" (
                        ""Id"" UUID NOT NULL PRIMARY KEY,
                        ""FeedbackId"" UUID NOT NULL,
                        ""SenderEmployeeId"" UUID,
                        ""Content"" VARCHAR(5000) NOT NULL,
                        ""ImageUrls"" VARCHAR(2000),
                        ""IsFromSender"" BOOLEAN NOT NULL DEFAULT FALSE,
                        ""StoreId"" UUID,
                        ""CreatedAt"" TIMESTAMP WITHOUT TIME ZONE NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" TIMESTAMP WITHOUT TIME ZONE,
                        ""UpdatedBy"" TEXT,
                        ""CreatedBy"" TEXT
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_FeedbackReplies_FeedbackId"" ON ""FeedbackReplies"" (""FeedbackId"");
                    CREATE INDEX IF NOT EXISTS ""IX_FeedbackReplies_SenderEmployeeId"" ON ""FeedbackReplies"" (""SenderEmployeeId"");
                    CREATE INDEX IF NOT EXISTS ""IX_FeedbackReplies_StoreId"" ON ""FeedbackReplies"" (""StoreId"");
                ");

                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""ConsultationRequests"" (
                        ""Id"" UUID NOT NULL PRIMARY KEY,
                        ""Name"" VARCHAR(150) NOT NULL,
                        ""Phone"" VARCHAR(30) NOT NULL,
                        ""NormalizedPhone"" VARCHAR(30) NOT NULL DEFAULT '',
                        ""Company"" VARCHAR(200),
                        ""Province"" VARCHAR(120),
                        ""InterestedPlan"" VARCHAR(100),
                        ""Status"" VARCHAR(30) NOT NULL DEFAULT 'New',
                        ""Source"" VARCHAR(50) NOT NULL DEFAULT 'LandingPage',
                        ""Notes"" VARCHAR(1000),
                        ""AdminNote"" VARCHAR(1000),
                        ""ClientIp"" VARCHAR(100),
                        ""UserAgent"" VARCHAR(500),
                        ""StoreId"" UUID,
                        ""IsActive"" BOOLEAN NOT NULL DEFAULT TRUE,
                        ""LastModified"" TIMESTAMP WITHOUT TIME ZONE,
                        ""LastModifiedBy"" TEXT,
                        ""Deleted"" TIMESTAMP WITHOUT TIME ZONE,
                        ""DeletedBy"" TEXT,
                        ""CreatedAt"" TIMESTAMP WITHOUT TIME ZONE NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" TIMESTAMP WITHOUT TIME ZONE,
                        ""UpdatedBy"" TEXT,
                        ""CreatedBy"" TEXT
                    );
                    ALTER TABLE ""ConsultationRequests"" ADD COLUMN IF NOT EXISTS ""NormalizedPhone"" VARCHAR(30) NOT NULL DEFAULT '';
                    ALTER TABLE ""ConsultationRequests"" ADD COLUMN IF NOT EXISTS ""Province"" VARCHAR(120);
                    ALTER TABLE ""ConsultationRequests"" ADD COLUMN IF NOT EXISTS ""AdminNote"" VARCHAR(1000);
                    ALTER TABLE ""ConsultationRequests"" ADD COLUMN IF NOT EXISTS ""ClientIp"" VARCHAR(100);
                    ALTER TABLE ""ConsultationRequests"" ADD COLUMN IF NOT EXISTS ""UserAgent"" VARCHAR(500);
                    CREATE INDEX IF NOT EXISTS ""IX_ConsultationRequests_CreatedAt"" ON ""ConsultationRequests"" (""CreatedAt"");
                    CREATE INDEX IF NOT EXISTS ""IX_ConsultationRequests_Status"" ON ""ConsultationRequests"" (""Status"");
                    CREATE INDEX IF NOT EXISTS ""IX_ConsultationRequests_Phone"" ON ""ConsultationRequests"" (""Phone"");
                    CREATE INDEX IF NOT EXISTS ""IX_ConsultationRequests_NormalizedPhone"" ON ""ConsultationRequests"" (""NormalizedPhone"");
                ");

                await context.Database.ExecuteSqlRawAsync(@"
                    DO $$ BEGIN
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'Notifications') THEN
                            ALTER TABLE ""Notifications"" ADD COLUMN IF NOT EXISTS ""CategoryCode"" VARCHAR(50);
                            CREATE INDEX IF NOT EXISTS ""IX_Notifications_CategoryCode"" ON ""Notifications"" (""CategoryCode"");
                        END IF;
                    END $$;
                ");

                // Chi nhánh: gắn chi nhánh cho chứng từ bán / kho / quỹ + tồn kho theo chi nhánh + chuyển kho
                await context.Database.ExecuteSqlRawAsync(@"
                    ALTER TABLE ""PosSaleOrders"" ADD COLUMN IF NOT EXISTS ""BranchId"" uuid;
                    CREATE INDEX IF NOT EXISTS ""IX_PosSaleOrders_StoreId_BranchId"" ON ""PosSaleOrders"" (""StoreId"", ""BranchId"");
                    ALTER TABLE ""PosStockReceipts"" ADD COLUMN IF NOT EXISTS ""BranchId"" uuid;
                    CREATE INDEX IF NOT EXISTS ""IX_PosStockReceipts_StoreId_BranchId"" ON ""PosStockReceipts"" (""StoreId"", ""BranchId"");
                    ALTER TABLE ""PosStockIssues"" ADD COLUMN IF NOT EXISTS ""BranchId"" uuid;
                    CREATE INDEX IF NOT EXISTS ""IX_PosStockIssues_StoreId_BranchId"" ON ""PosStockIssues"" (""StoreId"", ""BranchId"");
                    ALTER TABLE ""PosStockCounts"" ADD COLUMN IF NOT EXISTS ""BranchId"" uuid;
                    CREATE INDEX IF NOT EXISTS ""IX_PosStockCounts_StoreId_BranchId"" ON ""PosStockCounts"" (""StoreId"", ""BranchId"");
                    ALTER TABLE ""PosPurchaseReturns"" ADD COLUMN IF NOT EXISTS ""BranchId"" uuid;
                    CREATE INDEX IF NOT EXISTS ""IX_PosPurchaseReturns_StoreId_BranchId"" ON ""PosPurchaseReturns"" (""StoreId"", ""BranchId"");
                    ALTER TABLE ""CashTransactions"" ADD COLUMN IF NOT EXISTS ""BranchId"" uuid;
                    CREATE INDEX IF NOT EXISTS ""IX_CashTransactions_StoreId_BranchId"" ON ""CashTransactions"" (""StoreId"", ""BranchId"");
                    ALTER TABLE ""PosCashierShifts"" ADD COLUMN IF NOT EXISTS ""BranchId"" uuid;
                    CREATE INDEX IF NOT EXISTS ""IX_PosCashierShifts_StoreId_BranchId"" ON ""PosCashierShifts"" (""StoreId"", ""BranchId"");
                    ALTER TABLE ""PosStockTransactions"" ADD COLUMN IF NOT EXISTS ""BranchId"" uuid;
                    CREATE INDEX IF NOT EXISTS ""IX_PosStockTransactions_StoreId_BranchId"" ON ""PosStockTransactions"" (""StoreId"", ""BranchId"");
                    CREATE TABLE IF NOT EXISTS ""PosBranchStocks"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""BranchId"" uuid NOT NULL,
                        ""ProductId"" uuid NOT NULL,
                        ""VariantId"" uuid,
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""UpdatedAt"" timestamp without time zone NOT NULL DEFAULT NOW()
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosBranchStocks_Store_Branch"" ON ""PosBranchStocks"" (""StoreId"", ""BranchId"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosBranchStocks_Product"" ON ""PosBranchStocks"" (""ProductId"", ""VariantId"");
                    CREATE TABLE IF NOT EXISTS ""PosStockTransfers"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""TransferNo"" character varying(30) NOT NULL DEFAULT '',
                        ""FromBranchId"" uuid NOT NULL,
                        ""ToBranchId"" uuid NOT NULL,
                        ""Status"" integer NOT NULL DEFAULT 0,
                        ""Note"" character varying(500),
                        ""CreatedByName"" character varying(200),
                        ""SentByName"" character varying(200),
                        ""ReceivedByName"" character varying(200),
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""SentAt"" timestamp without time zone,
                        ""ReceivedAt"" timestamp without time zone
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosStockTransfers_Store"" ON ""PosStockTransfers"" (""StoreId"", ""Status"");
                    CREATE TABLE IF NOT EXISTS ""PosStockTransferLines"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""TransferId"" uuid NOT NULL REFERENCES ""PosStockTransfers""(""Id"") ON DELETE CASCADE,
                        ""ProductId"" uuid NOT NULL,
                        ""VariantId"" uuid,
                        ""ProductName"" character varying(300) NOT NULL DEFAULT '',
                        ""Sku"" character varying(100),
                        ""Unit"" character varying(50),
                        ""Qty"" numeric(18,4) NOT NULL DEFAULT 0,
                        ""ReceivedQty"" numeric(18,4)
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_PosStockTransferLines_Transfer"" ON ""PosStockTransferLines"" (""TransferId"");
                    CREATE INDEX IF NOT EXISTS ""IX_PosStockTransferLines_Product"" ON ""PosStockTransferLines"" (""ProductId"");
                    ALTER TABLE ""PosStockTransferLines"" ADD COLUMN IF NOT EXISTS ""WrittenOffQty"" numeric(18,4);
                ");

                // Mỗi cửa hàng có chi nhánh phải có 1 trụ sở cố định (tồn trụ sở tính ngầm dựa vào nó).
                await context.Database.ExecuteSqlRawAsync(@"
                    UPDATE ""Branches"" SET ""IsHeadquarter"" = TRUE
                    WHERE ""Id"" IN (
                        SELECT DISTINCT ON (b.""StoreId"") b.""Id"" FROM ""Branches"" b
                        WHERE b.""Deleted"" IS NULL AND NOT EXISTS (
                            SELECT 1 FROM ""Branches"" h WHERE h.""StoreId"" = b.""StoreId"" AND h.""IsHeadquarter"" AND h.""Deleted"" IS NULL)
                        ORDER BY b.""StoreId"", b.""IsActive"" DESC, (b.""ParentBranchId"" IS NULL) DESC, b.""SortOrder"", b.""CreatedAt"");
                ");

                // Chứng từ cũ (trước khi dùng chi nhánh) → gán về trụ sở, để lọc theo chi nhánh không sót.
                await context.Database.ExecuteSqlRawAsync(@"
                    WITH hq AS (
                        SELECT DISTINCT ON (""StoreId"") ""StoreId"", ""Id""
                        FROM ""Branches"" WHERE ""Deleted"" IS NULL
                        ORDER BY ""StoreId"", ""IsHeadquarter"" DESC, ""IsActive"" DESC, (""ParentBranchId"" IS NULL) DESC, ""SortOrder"", ""CreatedAt""
                    )
                    , u_possaleorders AS (UPDATE ""PosSaleOrders"" x SET ""BranchId"" = hq.""Id"" FROM hq WHERE x.""StoreId"" = hq.""StoreId"" AND x.""BranchId"" IS NULL RETURNING 1)
                    , u_posstockreceipts AS (UPDATE ""PosStockReceipts"" x SET ""BranchId"" = hq.""Id"" FROM hq WHERE x.""StoreId"" = hq.""StoreId"" AND x.""BranchId"" IS NULL RETURNING 1)
                    , u_posstockissues AS (UPDATE ""PosStockIssues"" x SET ""BranchId"" = hq.""Id"" FROM hq WHERE x.""StoreId"" = hq.""StoreId"" AND x.""BranchId"" IS NULL RETURNING 1)
                    , u_posstockcounts AS (UPDATE ""PosStockCounts"" x SET ""BranchId"" = hq.""Id"" FROM hq WHERE x.""StoreId"" = hq.""StoreId"" AND x.""BranchId"" IS NULL RETURNING 1)
                    , u_pospurchasereturns AS (UPDATE ""PosPurchaseReturns"" x SET ""BranchId"" = hq.""Id"" FROM hq WHERE x.""StoreId"" = hq.""StoreId"" AND x.""BranchId"" IS NULL RETURNING 1)
                    , u_cashtransactions AS (UPDATE ""CashTransactions"" x SET ""BranchId"" = hq.""Id"" FROM hq WHERE x.""StoreId"" = hq.""StoreId"" AND x.""BranchId"" IS NULL RETURNING 1)
                    , u_poscashiershifts AS (UPDATE ""PosCashierShifts"" x SET ""BranchId"" = hq.""Id"" FROM hq WHERE x.""StoreId"" = hq.""StoreId"" AND x.""BranchId"" IS NULL RETURNING 1)
                    , u_posstocktransactions AS (UPDATE ""PosStockTransactions"" x SET ""BranchId"" = hq.""Id"" FROM hq WHERE x.""StoreId"" = hq.""StoreId"" AND x.""BranchId"" IS NULL RETURNING 1)
                    SELECT 1;
                ");

                // Thông báo: cài đặt đẩy / giờ yên lặng theo tài khoản + mẫu thông báo của cửa hàng
                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""UserNotificationSettings"" (
                        ""UserId"" uuid NOT NULL PRIMARY KEY,
                        ""PushEnabled"" boolean NOT NULL DEFAULT TRUE,
                        ""QuietEnabled"" boolean NOT NULL DEFAULT FALSE,
                        ""QuietStartMinute"" integer NOT NULL DEFAULT 1320,
                        ""QuietEndMinute"" integer NOT NULL DEFAULT 420,
                        ""AllowUrgentInQuiet"" boolean NOT NULL DEFAULT TRUE,
                        ""UpdatedAt"" timestamp without time zone NOT NULL DEFAULT NOW()
                    );
                    CREATE TABLE IF NOT EXISTS ""StoreNotificationTemplates"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""Name"" character varying(120) NOT NULL DEFAULT '',
                        ""Title"" character varying(200) NOT NULL DEFAULT '',
                        ""Body"" character varying(2000) NOT NULL DEFAULT '',
                        ""CategoryCode"" character varying(50) NOT NULL DEFAULT 'internal_comm',
                        ""Type"" integer NOT NULL DEFAULT 0,
                        ""UsageCount"" integer NOT NULL DEFAULT 0,
                        ""LastUsedAt"" timestamp without time zone,
                        ""CreatedByUserId"" uuid,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""IsActive"" boolean NOT NULL DEFAULT TRUE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_StoreNotificationTemplates_StoreId"" ON ""StoreNotificationTemplates"" (""StoreId"");
                    CREATE INDEX IF NOT EXISTS ""IX_Notifications_Target_Store_Time"" ON ""Notifications"" (""TargetUserId"", ""StoreId"", ""Timestamp"");
                ");

                // Bản đồ nhân sự: lịch sử vị trí GPS trong ca (vẽ lộ trình)
                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""EmployeeLocationPoints"" (
                        ""Id"" uuid NOT NULL PRIMARY KEY,
                        ""StoreId"" uuid NOT NULL,
                        ""UserId"" uuid NOT NULL,
                        ""EmployeeId"" uuid,
                        ""Latitude"" double precision NOT NULL,
                        ""Longitude"" double precision NOT NULL,
                        ""Accuracy"" double precision,
                        ""Speed"" double precision,
                        ""Battery"" integer,
                        ""RecordedAt"" timestamp without time zone NOT NULL,
                        ""ShiftId"" uuid
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_EmployeeLocationPoints_Store_User_Time""
                        ON ""EmployeeLocationPoints"" (""StoreId"", ""UserId"", ""RecordedAt"");
                    CREATE INDEX IF NOT EXISTS ""IX_EmployeeLocationPoints_Store_Time""
                        ON ""EmployeeLocationPoints"" (""StoreId"", ""RecordedAt"");
                ");

                // Kiến nghị / khiếu nại: mã phiếu, chủ đề, mức độ, hạn xử lý, người xử lý, đánh giá
                await context.Database.ExecuteSqlRawAsync(@"
                    DO $$ BEGIN
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'Feedbacks') THEN
                            ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""Code"" VARCHAR(20);
                            ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""Topic"" VARCHAR(60);
                            ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""Priority"" INTEGER NOT NULL DEFAULT 1;
                            ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""DueAt"" TIMESTAMP WITHOUT TIME ZONE;
                            ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""AssigneeEmployeeId"" UUID;
                            ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""FirstResponseAt"" TIMESTAMP WITHOUT TIME ZONE;
                            ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""ResolvedAt"" TIMESTAMP WITHOUT TIME ZONE;
                            ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""Rating"" INTEGER;
                            ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""RatingComment"" VARCHAR(1000);
                            ALTER TABLE ""Feedbacks"" ADD COLUMN IF NOT EXISTS ""ReopenCount"" INTEGER NOT NULL DEFAULT 0;
                            CREATE INDEX IF NOT EXISTS ""IX_Feedbacks_AssigneeEmployeeId"" ON ""Feedbacks"" (""AssigneeEmployeeId"");
                        END IF;
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'FeedbackReplies') THEN
                            ALTER TABLE ""FeedbackReplies"" ADD COLUMN IF NOT EXISTS ""Kind"" INTEGER NOT NULL DEFAULT 0;
                        END IF;
                    END $$;
                ");

                // Chấm cơm: số phiếu ăn / giá chốt / nguồn / trạng thái in phiếu
                await context.Database.ExecuteSqlRawAsync(@"
                    DO $$ BEGIN
                        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'MealRecords') THEN
                            ALTER TABLE ""MealRecords"" ADD COLUMN IF NOT EXISTS ""TicketNo"" INTEGER NOT NULL DEFAULT 0;
                            ALTER TABLE ""MealRecords"" ADD COLUMN IF NOT EXISTS ""Price"" NUMERIC(18,2);
                            ALTER TABLE ""MealRecords"" ADD COLUMN IF NOT EXISTS ""Source"" INTEGER NOT NULL DEFAULT 0;
                            ALTER TABLE ""MealRecords"" ADD COLUMN IF NOT EXISTS ""PrintedAt"" TIMESTAMP WITHOUT TIME ZONE;
                            ALTER TABLE ""MealRecords"" ADD COLUMN IF NOT EXISTS ""PrintCount"" INTEGER NOT NULL DEFAULT 0;
                            CREATE INDEX IF NOT EXISTS ""IX_MealRecords_Store_Date"" ON ""MealRecords"" (""StoreId"", ""Date"");
                        END IF;
                    END $$;
                ");

                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""NotificationCategories"" (
                        ""Id"" UUID NOT NULL PRIMARY KEY,
                        ""Code"" VARCHAR(50) NOT NULL,
                        ""DisplayName"" VARCHAR(100) NOT NULL,
                        ""Description"" VARCHAR(255),
                        ""Icon"" VARCHAR(50),
                        ""DisplayOrder"" INTEGER NOT NULL DEFAULT 0,
                        ""IsSystem"" BOOLEAN NOT NULL DEFAULT TRUE,
                        ""DefaultEnabled"" BOOLEAN NOT NULL DEFAULT TRUE,
                        ""StoreId"" UUID,
                        ""CreatedAt"" TIMESTAMP WITHOUT TIME ZONE NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" TIMESTAMP WITHOUT TIME ZONE,
                        ""UpdatedBy"" TEXT,
                        ""CreatedBy"" TEXT
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_NotificationCategories_Code"" ON ""NotificationCategories"" (""Code"");
                    CREATE INDEX IF NOT EXISTS ""IX_NotificationCategories_StoreId"" ON ""NotificationCategories"" (""StoreId"");
                ");

                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""NotificationPreferences"" (
                        ""Id"" UUID NOT NULL PRIMARY KEY,
                        ""UserId"" UUID NOT NULL,
                        ""CategoryCode"" VARCHAR(50) NOT NULL,
                        ""IsEnabled"" BOOLEAN NOT NULL DEFAULT TRUE,
                        ""StoreId"" UUID,
                        ""CreatedAt"" TIMESTAMP WITHOUT TIME ZONE NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" TIMESTAMP WITHOUT TIME ZONE,
                        ""UpdatedBy"" TEXT,
                        ""CreatedBy"" TEXT
                    );
                    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_NotificationPreferences_User_Category_Store"" ON ""NotificationPreferences"" (""UserId"", ""CategoryCode"", ""StoreId"");
                    CREATE INDEX IF NOT EXISTS ""IX_NotificationPreferences_UserId"" ON ""NotificationPreferences"" (""UserId"");
                ");

                // =============== System Announcements (banner / renewal reminders) ===============
                await context.Database.ExecuteSqlRawAsync(@"
                    CREATE TABLE IF NOT EXISTS ""SystemAnnouncements"" (
                        ""Id"" uuid NOT NULL,
                        ""Title"" character varying(200) NOT NULL,
                        ""Content"" text NOT NULL,
                        ""Kind"" integer NOT NULL,
                        ""Severity"" integer NOT NULL,
                        ""Status"" integer NOT NULL,
                        ""Channels"" integer NOT NULL,
                        ""AudienceJson"" jsonb NOT NULL DEFAULT '{{}}',
                        ""ScheduleAt"" timestamp without time zone,
                        ""ExpiresAt"" timestamp without time zone,
                        ""RequireAck"" boolean NOT NULL DEFAULT false,
                        ""AllowDismiss"" boolean NOT NULL DEFAULT true,
                        ""ImageUrl"" character varying(500),
                        ""ActionUrl"" character varying(500),
                        ""ActionLabel"" character varying(100),
                        ""RecipientCount"" integer NOT NULL DEFAULT 0,
                        ""DeliveredCount"" integer NOT NULL DEFAULT 0,
                        ""SeenCount"" integer NOT NULL DEFAULT 0,
                        ""ClickedCount"" integer NOT NULL DEFAULT 0,
                        ""AckedCount"" integer NOT NULL DEFAULT 0,
                        ""SentAt"" timestamp without time zone,
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        CONSTRAINT ""PK_SystemAnnouncements"" PRIMARY KEY (""Id"")
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_SystemAnnouncements_Status"" ON ""SystemAnnouncements"" (""Status"");
                    CREATE INDEX IF NOT EXISTS ""IX_SystemAnnouncements_ScheduleAt"" ON ""SystemAnnouncements"" (""ScheduleAt"");
                    CREATE INDEX IF NOT EXISTS ""IX_SystemAnnouncements_ExpiresAt"" ON ""SystemAnnouncements"" (""ExpiresAt"");
                    CREATE INDEX IF NOT EXISTS ""IX_SystemAnnouncements_Status_Expires"" ON ""SystemAnnouncements"" (""Status"", ""ExpiresAt"");

                    CREATE TABLE IF NOT EXISTS ""AnnouncementDeliveries"" (
                        ""Id"" uuid NOT NULL,
                        ""AnnouncementId"" uuid NOT NULL,
                        ""UserId"" uuid NOT NULL,
                        ""StoreId"" uuid,
                        ""Channel"" integer NOT NULL,
                        ""Status"" integer NOT NULL,
                        ""DeliveredAt"" timestamp without time zone,
                        ""SeenAt"" timestamp without time zone,
                        ""ClickedAt"" timestamp without time zone,
                        ""AckedAt"" timestamp without time zone,
                        ""DismissedAt"" timestamp without time zone,
                        ""ErrorMessage"" character varying(500),
                        ""CreatedAt"" timestamp without time zone NOT NULL DEFAULT NOW(),
                        ""UpdatedAt"" timestamp without time zone,
                        ""UpdatedBy"" text,
                        ""CreatedBy"" text,
                        CONSTRAINT ""PK_AnnouncementDeliveries"" PRIMARY KEY (""Id""),
                        CONSTRAINT ""FK_AnnouncementDeliveries_AspNetUsers_UserId""
                            FOREIGN KEY (""UserId"") REFERENCES ""AspNetUsers"" (""Id"") ON DELETE CASCADE,
                        CONSTRAINT ""FK_AnnouncementDeliveries_Stores_StoreId""
                            FOREIGN KEY (""StoreId"") REFERENCES ""Stores"" (""Id"") ON DELETE SET NULL,
                        CONSTRAINT ""FK_AnnouncementDeliveries_SystemAnnouncements_AnnouncementId""
                            FOREIGN KEY (""AnnouncementId"") REFERENCES ""SystemAnnouncements"" (""Id"") ON DELETE CASCADE
                    );
                    CREATE INDEX IF NOT EXISTS ""IX_AnnouncementDeliveries_AnnId"" ON ""AnnouncementDeliveries"" (""AnnouncementId"");
                    CREATE INDEX IF NOT EXISTS ""IX_AnnouncementDeliveries_UserId"" ON ""AnnouncementDeliveries"" (""UserId"");
                    CREATE INDEX IF NOT EXISTS ""IX_AnnouncementDeliveries_StoreId"" ON ""AnnouncementDeliveries"" (""StoreId"");
                    CREATE INDEX IF NOT EXISTS ""IX_AnnouncementDeliveries_User_Status"" ON ""AnnouncementDeliveries"" (""UserId"", ""Status"");
                    CREATE UNIQUE INDEX IF NOT EXISTS ""UX_AnnouncementDeliveries_Ann_User_Channel""
                        ON ""AnnouncementDeliveries"" (""AnnouncementId"", ""UserId"", ""Channel"");
                ");

                // Seed notification categories
                // Ensure CreatedAt has a default (migration-created table may not have one)
                await context.Database.ExecuteSqlRawAsync(@"
                    ALTER TABLE ""NotificationCategories"" ALTER COLUMN ""CreatedAt"" SET DEFAULT NOW();
                ");
                await context.Database.ExecuteSqlRawAsync(@"
                    INSERT INTO ""NotificationCategories"" (""Id"", ""Code"", ""DisplayName"", ""Description"", ""Icon"", ""DisplayOrder"", ""IsSystem"", ""DefaultEnabled"", ""CreatedAt"")
                    VALUES 
                    ('a0000001-0000-0000-0000-000000000001', 'attendance', 'Chấm công', 'Thông báo chấm công vào/ra, trễ giờ, vắng mặt', 'fingerprint', 1, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000002', 'leave', 'Nghỉ phép', 'Đơn nghỉ phép, duyệt/từ chối phép', 'event_busy', 2, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000003', 'overtime', 'Tăng ca', 'Đăng ký tăng ca, duyệt/từ chối tăng ca', 'more_time', 3, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000004', 'payroll', 'Lương & Phiếu lương', 'Phiếu lương, thay đổi lương, thanh toán', 'payments', 4, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000005', 'task', 'Công việc', 'Giao việc, cập nhật tiến độ, deadline', 'task_alt', 5, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000006', 'approval', 'Phê duyệt', 'Yêu cầu phê duyệt, kết quả phê duyệt', 'approval', 6, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000007', 'device', 'Thiết bị', 'Trạng thái máy chấm công online/offline', 'router', 7, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000008', 'hr', 'Nhân sự', 'Hợp đồng, bổ nhiệm, thuyên chuyển', 'people', 8, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000009', 'system', 'Hệ thống', 'Cập nhật hệ thống, bảo trì, thông báo chung', 'settings', 9, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000010', 'kpi', 'KPI', 'Đánh giá KPI, lương KPI, mục tiêu', 'trending_up', 10, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000011', 'internal_comm', 'Truyền thông nội bộ', 'Thông báo nội bộ, tin tức công ty', 'campaign', 11, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000012', 'pos', 'Bán hàng POS', 'Tồn kho thấp, đơn bán, nhập hàng', 'point_of_sale', 12, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000019', 'feedback', 'Góp ý, kiến nghị', 'Phiếu góp ý, khiếu nại và trả lời', 'forum', 19, TRUE, TRUE, NOW()),
                    ('a0000001-0000-0000-0000-000000000020', 'production', 'Sản lượng', 'Sản lượng được ghi, sửa, xóa', 'precision_manufacturing', 20, TRUE, TRUE, NOW())
                    ON CONFLICT DO NOTHING;
                ");

                await ApplyFeatureSchemaPatchesAsync();
            }
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "An error occurred while initialising the database. API will still start; apply remaining SQL on next boot.");
        }
    }

    /// <summary>
    /// ComboTrackStock đổi nghĩa: quản lý tồn gói combo (mặc định tắt).
    /// Một lần — combo cũ đang true + tồn 0 không bị kẹt «không đủ hàng».
    /// </summary>
    private async Task ApplyComboPackStockDefaultOffOnceAsync()
    {
        await context.Database.ExecuteSqlRawAsync("""
            CREATE TABLE IF NOT EXISTS "PosOneShotPatches" (
                "Id" text PRIMARY KEY,
                "AppliedAt" timestamptz NOT NULL DEFAULT now()
            );
            """);
        await context.Database.ExecuteSqlRawAsync("""
            DO $p$
            BEGIN
              IF NOT EXISTS (
                SELECT 1 FROM "PosOneShotPatches" WHERE "Id" = 'combo-pack-stock-off-20260919'
              ) THEN
                UPDATE "PosProducts" SET "ComboTrackStock" = false WHERE "ProductType" = 2;
                INSERT INTO "PosOneShotPatches" ("Id") VALUES ('combo-pack-stock-off-20260919');
              END IF;
            END
            $p$;
            """);
    }

    private const string SchemaPatchPrefix = "ZKTecoADMS.Infrastructure.SchemaPatches.";
    private const string CompleteSchemaResource = SchemaPatchPrefix + "EnsureCompleteSchema.sql";

    private async Task ApplyCompleteSchemaPatchAsync()
    {
        var asm = typeof(ZKTecoDbInitializer).Assembly;
        if (!asm.GetManifestResourceNames().Contains(CompleteSchemaResource))
        {
            logger.LogWarning("EnsureCompleteSchema.sql embedded resource was not found.");
            return;
        }
        await ApplySchemaResourceAsync(asm, CompleteSchemaResource);
    }

    /// <summary>
    /// Các file SchemaPatches/*.sql khác (mỗi tính năng một file) — chạy cuối, sau khi đã tạo đủ bảng POS / HRM.
    /// </summary>
    private async Task ApplyFeatureSchemaPatchesAsync()
    {
        var asm = typeof(ZKTecoDbInitializer).Assembly;
        var names = asm.GetManifestResourceNames()
            .Where(n => n.StartsWith(SchemaPatchPrefix, StringComparison.Ordinal)
                && n.EndsWith(".sql", StringComparison.Ordinal)
                && n != CompleteSchemaResource)
            .OrderBy(n => n, StringComparer.Ordinal)
            .ToList();
        // Bảng đánh dấu patch chạy một lần — trước đây không ai tạo nên các patch dùng nó bị bỏ qua mỗi lần khởi động
        // (vd cột PenaltySettings.AutoApproveHoursAfterShift chưa có → lỗi mọi truy vấn thiết lập phạt).
        await context.Database.ExecuteSqlRawAsync(
            @"CREATE TABLE IF NOT EXISTS ""__SchemaPatches"" (""Name"" character varying(200) NOT NULL PRIMARY KEY, ""AppliedAt"" timestamp with time zone NOT NULL DEFAULT now());");
        foreach (var name in names)
            await ApplySchemaResourceAsync(asm, name);
    }

    private async Task ApplySchemaResourceAsync(System.Reflection.Assembly asm, string resourceName)
    {
        await using var stream = asm.GetManifestResourceStream(resourceName);
        if (stream == null) return;

        using var reader = new StreamReader(stream);
        var sql = await reader.ReadToEndAsync();
        // Không Split(';') thô — cắt vỡ khối DO $$ ... $$.
        foreach (var stmt in Helpers.SqlScriptSplitter.Split(sql))
        {
            try
            {
                // ExecuteSqlRaw coi {n} là chỗ điền tham số → regex như [0-9a-f-]{36} bị lỗi FormatException.
                await context.Database.ExecuteSqlRawAsync(stmt.Replace("{", "{{").Replace("}", "}}"));
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "{Resource} statement skipped.", resourceName);
            }
        }
    }

    /// <summary>Schema public chưa có bảng nào (DB vừa tạo).</summary>
    private async Task<bool> IsEmptyDatabaseAsync()
    {
        var tables = await context.Database
            .SqlQueryRaw<int>("SELECT count(*)::int AS \"Value\" FROM information_schema.tables WHERE table_schema = 'public'")
            .SingleAsync();
        return tables == 0;
    }

    private async Task MarkAllMigrationsAppliedAsync()
    {
        var productVersion = typeof(DbContext).Assembly
            .GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion?.Split('+')[0] ?? "8.0.0";
        await context.Database.ExecuteSqlRawAsync(
            "CREATE TABLE IF NOT EXISTS \"__EFMigrationsHistory\" (\"MigrationId\" varchar(150) PRIMARY KEY, \"ProductVersion\" varchar(32) NOT NULL)");
        foreach (var id in context.Database.GetMigrations())
        {
            await context.Database.ExecuteSqlRawAsync(
                "INSERT INTO \"__EFMigrationsHistory\" (\"MigrationId\", \"ProductVersion\") VALUES ({0}, {1}) ON CONFLICT DO NOTHING",
                id, productVersion);
        }
    }

    public async Task SeedAsync()
    {
        try
        {
            await SeedRolesAsync();
            await SeedUsersAsync();
            await SeedEmployeeAsync();
            await SeedShiftTemplatesAsync();
            await SeedHolidaysAsync();
            await SeedPermissionModulesAsync();
            await PatchPosSellOpsRolePermissionsAsync();
            await PatchPermissionSplitAsync();
            await SeedServicePackagesAsync();
            // Không gọi PatchPosReportPackageModulesAsync — bỏ tick báo cáo phải được giữ.
            await context.SaveChangesAsync();
            // Mốc chức năng mỗi cửa hàng — sửa gói sau này biết chức năng nào mới để cấp quyền vai trò.
            var baselined = await StorePermissionSyncHelper.EnsureBaselineAsync(context);
            if (baselined > 0)
                logger.LogInformation("Permission package baseline set for {Count} stores", baselined);
            // Một lần: phiếu thu / chi cũ → nguồn chuẩn + chi nhánh của chứng từ gốc.
            try { await ZKTecoADMS.Infrastructure.Services.CashSourceBackfill.RunAsync(context, logger); }
            catch (Exception ex) { logger.LogWarning(ex, "Cash source backfill failed — sẽ thử lại lần khởi động sau"); }
            // Một lần: cửa hàng đang dùng Print Agent giữ được in từ máy nhân viên khi gói chưa tick «Máy in cloud».
            try { await ZKTecoADMS.Infrastructure.Services.PrintAgentPackageBackfill.RunAsync(context, logger); }
            catch (Exception ex) { logger.LogWarning(ex, "Print Agent package backfill failed — sẽ thử lại lần khởi động sau"); }
            // Một lần: Quản lý và Giám đốc của cửa hàng đang dùng có sẵn quyền gửi thông báo cho nhân viên.
            try { await ZKTecoADMS.Infrastructure.Services.NotificationSendBackfill.RunAsync(context, logger); }
            catch (Exception ex) { logger.LogWarning(ex, "Notification send backfill failed — sẽ thử lại lần khởi động sau"); }

            try
            {
                await SeedPosProductSampleCatalogAsync();
                await context.SaveChangesAsync();
            }
            catch (Exception catalogEx)
            {
                logger.LogWarning(catalogEx, "POS sample catalog seed skipped (table/schema not ready). Service packages already saved.");
            }

            logger.LogInformation("Database seeding completed successfully.");
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "An error occurred while seeding the database.");
        }
    }

    private async Task SeedPosProductSampleCatalogAsync()
    {
        if (await context.PosProductSampleCatalog.AnyAsync(x => x.Deleted == null))
            return;

        foreach (var row in PosSampleCatalogDefaults.All())
            context.PosProductSampleCatalog.Add(PosSampleCatalogDefaults.ToEntity(row, "System"));

        logger.LogInformation("Seeded default PosProductSampleCatalog rows.");
    }

    #region Seed Roles
    
    private async Task SeedRolesAsync()
    {
        var roles = new[] { nameof(Roles.SuperAdmin), nameof(Roles.Admin), nameof(Roles.Director), nameof(Roles.User), nameof(Roles.Manager), nameof(Roles.Employee), nameof(Roles.Agent), nameof(Roles.DepartmentHead), nameof(Roles.Accountant), nameof(Roles.Cashier), nameof(Roles.Waiter), nameof(Roles.Kitchen) };

        foreach (var roleName in roles)
        {
            if (!await roleManager.RoleExistsAsync(roleName))
            {
                var role = new IdentityRole<Guid>(roleName);
                await roleManager.CreateAsync(role);
                logger.LogInformation("Created role: {RoleName}", roleName);
            }
        }
    }

    #endregion

    private async Task SeedUsersAsync()
    {
        // Tài khoản mẫu có mật khẩu cố định trong mã nguồn — chỉ cho máy dev. Production: Super Admin đầu tiên
        // tạo qua POST /api/Auth/Setup; trước đây seed chạy mọi môi trường và tạo lại tài khoản đã xóa mỗi lần deploy.
        if (!string.Equals(Environment.GetEnvironmentVariable("ASPNETCORE_ENVIRONMENT"), "Development",
                StringComparison.OrdinalIgnoreCase))
            return;
        await SeedSuperAdminAsync();
        await SeedUserAsync(Roles.Admin);
        await SeedUserAsync(Roles.Manager);
        await SeedUserAsync(Roles.Employee);
        await SeedUserAsync(Roles.User);
    }

    private async Task SeedSuperAdminAsync()
    {
        const string email = "sanapos.vn@gmail.com";
        if (await userManager.Users.AnyAsync(u => u.Email == email))
        {
            logger.LogInformation("SuperAdmin user already exists.");
            return;
        }

        var user = new ApplicationUser
        {
            Id = Guid.NewGuid(),
            UserName = "superadmin",
            Email = email,
            FirstName = "Super",
            LastName = "Admin",
            Role = nameof(Roles.SuperAdmin),
            EmailConfirmed = true,
            PhoneNumber = "+1234567890",
            PhoneNumberConfirmed = true,
            TwoFactorEnabled = false,
            LockoutEnabled = false,
            AccessFailedCount = 0,
            CreatedAt = DateTime.Now,
            CreatedBy = "System"
        };

        var result = await userManager.CreateAsync(user, "123456aA@");
        if (result.Succeeded)
        {
            await userManager.AddToRoleAsync(user, nameof(Roles.SuperAdmin));
            logger.LogInformation("Created SuperAdmin user: {Email}", email);
        }
        else
        {
            logger.LogError("Failed to create SuperAdmin user: {Errors}", string.Join(", ", result.Errors.Select(e => e.Description)));
        }
    }

    private async Task SeedUserAsync(Roles role)
    {
        var userEmail = role.ToString().ToLower() + "@gmail.com";

        if (await userManager.Users.AnyAsync(u => u.Email == userEmail))
        {
            logger.LogInformation("User already exists.");
            return;
        }

        var user = new ApplicationUser
        {
            Id = role == Roles.Manager ? ManagerUserId : Guid.NewGuid(),
            UserName = userEmail.Split("@")[0],
            Email = userEmail,
            FirstName = "System",
            LastName = "" + role.ToString(),
            Role = role.ToString(),
            EmailConfirmed = true,
            PhoneNumber = "+1234567890",
            PhoneNumberConfirmed = true,
            TwoFactorEnabled = true,
            LockoutEnabled = true,
            AccessFailedCount = 0,
            CreatedAt = DateTime.Now,
            CreatedBy = "System"
        };

        var result = await userManager.CreateAsync(user, "Ti100600@");

        if (result.Succeeded)
        {
            await userManager.AddToRoleAsync(user, role.ToString());
            logger.LogInformation("Created user: {Email}", userEmail);
        }
        else
        {
            logger.LogError("Failed to create admin user: {Errors}", string.Join(", ", result.Errors.Select(e => e.Description)));
        }
    }

    private async Task SeedEmployeeAsync()
    {
        var manager = await userManager.FindByIdAsync(ManagerUserId.ToString());
        if (manager == null)
        {
            logger.LogWarning("Manager user not found. Cannot seed employees.");
            return;
        }

        var employees = new List<Employee>
        {
            new Employee
            {
                Id = Guid.NewGuid(),
                EmployeeCode = "EMP001",
                FirstName = "Nguyen Van",
                LastName = "An",
                Gender = "Male",
                DateOfBirth = new DateTime(1990, 5, 15),
                NationalIdNumber = "001234567890",
                NationalIdIssueDate = new DateTime(2015, 6, 1),
                NationalIdIssuePlace = "Ha Noi",
                PhoneNumber = "+84901234567",
                PersonalEmail = "nguyenvanan@gmail.com",
                CompanyEmail = "an.nguyen@company.com",
                PermanentAddress = "123 Nguyen Trai, Thanh Xuan, Ha Noi",
                TemporaryAddress = "123 Nguyen Trai, Thanh Xuan, Ha Noi",
                EmergencyContactName = "Nguyen Van B",
                EmergencyContactPhone = "+84902345678",
                Department = "IT",
                Position = "Senior Developer",
                Level = "Senior",
                JoinDate = new DateTime(2020, 1, 15),
                ProbationEndDate = new DateTime(2020, 3, 15),
                WorkStatus = EmployeeWorkStatus.Active,
                EmploymentType = EmploymentType.Monthly,
                ManagerId = manager.Id,
                CreatedAt = DateTime.Now,
                CreatedBy = "System"
            },
            new Employee
            {
                Id = Guid.NewGuid(),
                EmployeeCode = "EMP002",
                FirstName = "Tran Thi",
                LastName = "Binh",
                Gender = "Female",
                DateOfBirth = new DateTime(1995, 8, 20),
                NationalIdNumber = "001234567891",
                NationalIdIssueDate = new DateTime(2016, 7, 10),
                NationalIdIssuePlace = "Ho Chi Minh",
                PhoneNumber = "+84903456789",
                PersonalEmail = "tranthibinh@gmail.com",
                CompanyEmail = "binh.tran@company.com",
                PermanentAddress = "456 Le Van Viet, Thu Duc, Ho Chi Minh",
                TemporaryAddress = "456 Le Van Viet, Thu Duc, Ho Chi Minh",
                EmergencyContactName = "Tran Van C",
                EmergencyContactPhone = "+84904567890",
                Department = "HR",
                Position = "HR Manager",
                Level = "Lead",
                JoinDate = new DateTime(2019, 6, 1),
                ProbationEndDate = new DateTime(2019, 8, 1),
                WorkStatus = EmployeeWorkStatus.Active,
                EmploymentType = EmploymentType.Monthly,
                ManagerId = manager.Id,
                CreatedAt = DateTime.Now,
                CreatedBy = "System"
            },
            new Employee
            {
                Id = Guid.NewGuid(),
                EmployeeCode = "EMP003",
                FirstName = "Le Minh",
                LastName = "Chau",
                Gender = "Male",
                DateOfBirth = new DateTime(1992, 3, 10),
                NationalIdNumber = "001234567892",
                NationalIdIssueDate = new DateTime(2017, 4, 15),
                NationalIdIssuePlace = "Da Nang",
                PhoneNumber = "+84905678901",
                PersonalEmail = "leminhchau@gmail.com",
                CompanyEmail = "chau.le@company.com",
                PermanentAddress = "789 Tran Phu, Hai Chau, Da Nang",
                TemporaryAddress = "789 Tran Phu, Hai Chau, Da Nang",
                EmergencyContactName = "Le Van D",
                EmergencyContactPhone = "+84906789012",
                Department = "IT",
                Position = "Junior Developer",
                Level = "Junior",
                JoinDate = new DateTime(2022, 9, 1),
                ProbationEndDate = new DateTime(2022, 11, 1),
                WorkStatus = EmployeeWorkStatus.Active,
                EmploymentType = EmploymentType.Monthly,
                ManagerId = manager.Id,
                CreatedAt = DateTime.Now,
                CreatedBy = "System"
            },
            new Employee
            {
                Id = Guid.NewGuid(),
                EmployeeCode = "EMP004",
                FirstName = "Pham Thi",
                LastName = "Dung",
                Gender = "Female",
                DateOfBirth = new DateTime(1988, 12, 5),
                NationalIdNumber = "001234567893",
                NationalIdIssueDate = new DateTime(2014, 5, 20),
                NationalIdIssuePlace = "Ha Noi",
                PhoneNumber = "+84907890123",
                PersonalEmail = "phamthidung@gmail.com",
                CompanyEmail = "dung.pham@company.com",
                PermanentAddress = "321 Giai Phong, Dong Da, Ha Noi",
                TemporaryAddress = "321 Giai Phong, Dong Da, Ha Noi",
                EmergencyContactName = "Pham Van E",
                EmergencyContactPhone = "+84908901234",
                Department = "Finance",
                Position = "Accountant",
                Level = "Senior",
                JoinDate = new DateTime(2018, 3, 15),
                ProbationEndDate = new DateTime(2018, 5, 15),
                WorkStatus = EmployeeWorkStatus.Active,
                EmploymentType = EmploymentType.Monthly,
                ManagerId = manager.Id,
                CreatedAt = DateTime.Now,
                CreatedBy = "System"
            },
            new Employee
            {
                Id = Guid.NewGuid(),
                EmployeeCode = "EMP005",
                FirstName = "Hoang Van",
                LastName = "E",
                Gender = "Male",
                DateOfBirth = new DateTime(1993, 7, 25),
                NationalIdNumber = "001234567894",
                NationalIdIssueDate = new DateTime(2018, 8, 10),
                NationalIdIssuePlace = "Ho Chi Minh",
                PhoneNumber = "+84909012345",
                PersonalEmail = "hoangvane@gmail.com",
                CompanyEmail = "e.hoang@company.com",
                PermanentAddress = "654 Nguyen Hue, Quan 1, Ho Chi Minh",
                TemporaryAddress = "654 Nguyen Hue, Quan 1, Ho Chi Minh",
                EmergencyContactName = "Hoang Thi F",
                EmergencyContactPhone = "+84900123456",
                Department = "Sales",
                Position = "Sales Executive",
                Level = "Junior",
                JoinDate = new DateTime(2021, 11, 1),
                ProbationEndDate = new DateTime(2022, 1, 1),
                WorkStatus = EmployeeWorkStatus.Active,
                EmploymentType = EmploymentType.Hourly,
                ManagerId = manager.Id,
                CreatedAt = DateTime.Now,
                CreatedBy = "System"
            }
        };

        var currentEmployees = await context.Employees.ToListAsync();
        employees = employees.Where(e => !currentEmployees.Any(ce => ce.EmployeeCode == e.EmployeeCode)).ToList();
        await context.Employees.AddRangeAsync(employees);
        logger.LogInformation("Created {Count} default employees", employees.Count);
    }
    #region Seed Shift Templates

    private async Task SeedShiftTemplatesAsync()
    {
        // Check if shift templates already exist
        if (await context.ShiftTemplates.AnyAsync())
        {
            logger.LogInformation("Shift templates already exist. Skipping seed.");
            return;
        }

        // Get the manager user to assign templates to
        var managerEmail = Roles.Manager.ToString().ToLower() + "@gmail.com";
        var manager = await userManager.Users.FirstOrDefaultAsync(u => u.Email == managerEmail);

        if (manager == null)
        {
            logger.LogWarning("Manager user not found. Cannot seed shift templates.");
            return;
        }

        var shiftTemplates = new List<ShiftTemplate>
        {
            new ShiftTemplate
            {
                Id = Guid.NewGuid(),
                Name = "Morning Shift (8:00 - 17:00)",
                StartTime = new TimeSpan(8, 0, 0),
                EndTime = new TimeSpan(17, 0, 0),
                MaximumAllowedLateMinutes = 30,
                MaximumAllowedEarlyLeaveMinutes = 30,
                IsActive = true,
                ManagerId = manager.Id,
                CreatedAt = DateTime.Now,
                CreatedBy = "System"
            },
            new ShiftTemplate
            {
                Id = Guid.NewGuid(),
                Name = "Standard Shift (9:00 - 18:00)",
                StartTime = new TimeSpan(9, 0, 0),
                EndTime = new TimeSpan(18, 0, 0),
                MaximumAllowedLateMinutes = 30,
                MaximumAllowedEarlyLeaveMinutes = 30,
                IsActive = true,
                ManagerId = manager.Id,
                CreatedAt = DateTime.Now,
                CreatedBy = "System"
            },
            new ShiftTemplate
            {
                Id = Guid.NewGuid(),
                Name = "Late Morning Shift (10:00 - 19:00)",
                StartTime = new TimeSpan(10, 0, 0),
                EndTime = new TimeSpan(19, 0, 0),
                MaximumAllowedLateMinutes = 30,
                MaximumAllowedEarlyLeaveMinutes = 30,
                IsActive = true,
                ManagerId = manager.Id,
                CreatedAt = DateTime.Now,
                CreatedBy = "System"
            }
        };

        await context.ShiftTemplates.AddRangeAsync(shiftTemplates);
        logger.LogInformation("Created {Count} shift templates", shiftTemplates.Count);
    }

    #endregion

    #region Holidays

    private async Task SeedHolidaysAsync()
    {
        if (await context.Holidays.AnyAsync())
        {
            logger.LogInformation("Holidays already seeded");
            return;
        }

        logger.LogInformation("Seeding Vietnam holidays...");

        var currentYear = DateTime.Now.Year;
        var holidays = VietnamHolidays.GetDefaultHolidays(currentYear);

        // Set audit fields
        foreach (var holiday in holidays)
        {
            holiday.CreatedAt = DateTime.Now;
            holiday.CreatedBy = "System";
        }

        await context.Holidays.AddRangeAsync(holidays);
        await context.SaveChangesAsync();

        logger.LogInformation("Seeded {Count} Vietnam holidays for year {Year}", holidays.Count, currentYear);
    }

    #endregion

    #region Seed Service Packages

    private async Task SeedServicePackagesAsync()
    {
        const string basicName = PosPackageDefaults.BasicPackageName;
        var basicJson = System.Text.Json.JsonSerializer.Serialize(PosPackageDefaults.BasicModules);

        var basicId = Guid.Parse("b0000001-0000-0000-0000-000000000001");
        // Tìm theo Id trước: Super Admin có thể đổi tên gói (vd. "SBOX POS") — tìm theo tên
        // sẽ không thấy rồi INSERT trùng Id → hỏng cả lượt SaveChanges của SeedAsync.
        // AsTracking: DbContext mặc định NoTracking — sửa AllowedModules bên dưới mới được lưu.
        var existing = await context.ServicePackages.AsTracking().IgnoreQueryFilters()
                           .FirstOrDefaultAsync(p => p.Id == basicId)
                       ?? await context.ServicePackages.AsTracking()
                           .FirstOrDefaultAsync(p => p.Name == basicName);
        if (existing == null)
        {
            context.ServicePackages.Add(new ServicePackage
            {
                Id = basicId,
                Name = basicName,
                Description = "Bán hàng POS cơ bản: hàng hóa, bán hàng, đơn hàng, trả hàng, mẫu in",
                IsActive = true,
                DefaultDurationDays = 30,
                MaxUsers = 20,
                MaxDevices = 2,
                AllowedModules = basicJson,
                CreatedAt = DateTime.UtcNow,
                CreatedBy = "System",
            });
            logger.LogInformation("Seeded service package: {Name}", basicName);
        }
        else
        {
            var mods = StorePackageHelper.DeserializeModules(existing.AllowedModules);
            if (mods.Count == 0)
            {
                existing.AllowedModules = basicJson;
                existing.UpdatedAt = DateTime.UtcNow;
                existing.UpdatedBy = "System";
                logger.LogInformation("Updated empty modules for package: {Name}", basicName);
            }
        }

        // Không gắn lại addon mỗi lần khởi động — tick Super Admin bỏ phải được giữ.
    }

    #endregion

    #region Seed Permission Modules

    /// <summary>GUID cố định khớp Flutter permission_module_catalog + PermissionConfiguration.</summary>
    private static readonly Dictionary<string, Guid> StablePermissionIds = new(StringComparer.OrdinalIgnoreCase)
    {
        ["PosProducts"] = Guid.Parse("11111111-1111-1111-1111-111111111083"),
        ["PosSell"] = Guid.Parse("11111111-1111-1111-1111-111111111087"),
        ["PosSalesReport"] = Guid.Parse("11111111-1111-1111-1111-111111111084"),
        ["PosReportRevenue"] = Guid.Parse("11111111-1111-1111-1111-111111111108"),
        ["PosReportSoldGoods"] = Guid.Parse("11111111-1111-1111-1111-111111111109"),
        ["PosReportStock"] = Guid.Parse("11111111-1111-1111-1111-111111111110"),
        ["PosReportPurchases"] = Guid.Parse("11111111-1111-1111-1111-111111111111"),
        ["PosReportPayment"] = Guid.Parse("11111111-1111-1111-1111-111111111112"),
        ["PosReportDebt"] = Guid.Parse("11111111-1111-1111-1111-111111111113"),
        ["PosReportExpiry"] = Guid.Parse("11111111-1111-1111-1111-111111111114"),
        ["PosReportProfit"] = Guid.Parse("11111111-1111-1111-1111-111111111115"),
        ["PosReportExpense"] = Guid.Parse("11111111-1111-1111-1111-111111111116"),
        ["PosReportEndOfDay"] = Guid.Parse("11111111-1111-1111-1111-111111111117"),
        ["PosReportStaffRevenue"] = Guid.Parse("11111111-1111-1111-1111-111111111118"),
        ["PosReportStaffCommission"] = Guid.Parse("11111111-1111-1111-1111-111111111124"),
        ["PosReportCashbook"] = Guid.Parse("11111111-1111-1111-1111-111111111119"),
        ["PosReportPnl"] = Guid.Parse("11111111-1111-1111-1111-111111111120"),
        ["PosReportVoucher"] = Guid.Parse("11111111-1111-1111-1111-111111111121"),
        ["HkdBooks"] = Guid.Parse("11111111-1111-1111-1111-111111111102"),
        ["PosPrintTemplates"] = Guid.Parse("11111111-1111-1111-1111-111111111088"),
        ["PosSaleOrders"] = Guid.Parse("11111111-1111-1111-1111-111111111089"),
        ["PosSaleReturns"] = Guid.Parse("11111111-1111-1111-1111-111111111090"),
        ["PosPurchaseReceipts"] = Guid.Parse("11111111-1111-1111-1111-111111111091"),
        ["PosPurchaseReturns"] = Guid.Parse("11111111-1111-1111-1111-111111111092"),
        ["PosStockCounts"] = Guid.Parse("11111111-1111-1111-1111-111111111093"),
        ["PosDamageIssues"] = Guid.Parse("11111111-1111-1111-1111-111111111094"),
        ["PosInternalUseIssues"] = Guid.Parse("11111111-1111-1111-1111-111111111095"),
        ["PosBooking"] = Guid.Parse("11111111-1111-1111-1111-111111111097"),
        ["PosCustomers"] = Guid.Parse("11111111-1111-1111-1111-111111111098"),
        ["PosWarranty"] = Guid.Parse("11111111-1111-1111-1111-111111111099"),
        ["PosCustomerDisplay"] = Guid.Parse("11111111-1111-1111-1111-111111111100"),
        ["PosEInvoice"] = Guid.Parse("11111111-1111-1111-1111-111111111107"),
        ["PosKds"] = Guid.Parse("11111111-1111-1111-1111-111111111103"),
        ["PosQrOrder"] = Guid.Parse("11111111-1111-1111-1111-111111111104"),
        ["PosCashierShift"] = Guid.Parse("11111111-1111-1111-1111-111111111105"),
        ["PosPrinters"] = Guid.Parse("11111111-1111-1111-1111-111111111106"),
        ["PosStorePrinters"] = Guid.Parse("11111111-1111-1111-1111-111111111123"),
        ["PosShipping"] = Guid.Parse("11111111-1111-1111-1111-111111111122"),
        ["PosQuotes"] = Guid.Parse("11111111-1111-1111-1111-111111111125"),
        ["PosSellPriceEdit"] = Guid.Parse("11111111-1111-1111-1111-111111111126"),
        ["PosSellDiscount"] = Guid.Parse("11111111-1111-1111-1111-111111111127"),
        ["PosSellCancelPaid"] = Guid.Parse("11111111-1111-1111-1111-111111111128"),
        ["PosSellVoidSent"] = Guid.Parse("11111111-1111-1111-1111-111111111150"),
        ["PosSellPrintBill"] = Guid.Parse("11111111-1111-1111-1111-111111111151"),
        ["PosViewCost"] = Guid.Parse("11111111-1111-1111-1111-111111111129"),
        ["PosPromotions"] = Guid.Parse("11111111-1111-1111-1111-111111111141"),
    };

    private async Task SeedPermissionModulesAsync()
    {
        var requiredModules = FeatureModuleCatalog.All
            .Select(m => (m.Code, m.DisplayName, m.Description, m.Order))
            .ToArray();

        var existingModules = await context.Permissions.ToListAsync();
        var existingByModule = existingModules.ToDictionary(p => p.Module, p => p);
        var changed = false;

        foreach (var (module, displayName, description, order) in requiredModules)
        {
            if (existingByModule.TryGetValue(module, out var existing))
            {
                if (existing.ModuleDisplayName != displayName || existing.DisplayOrder != order || existing.Description != description)
                {
                    existing.ModuleDisplayName = displayName;
                    existing.Description = description;
                    existing.DisplayOrder = order;
                    changed = true;
                }
            }
            else
            {
                // Stable Ids khớp Flutter permission_module_catalog (tránh lệch GUID khi gán role).
                var id = StablePermissionIds.TryGetValue(module, out var fixedId)
                    ? fixedId
                    : Guid.NewGuid();
                context.Permissions.Add(new Permission
                {
                    Id = id,
                    Module = module,
                    ModuleDisplayName = displayName,
                    Description = description,
                    DisplayOrder = order,
                    CreatedAt = DateTime.Now,
                    CreatedBy = "System"
                });
                changed = true;
                logger.LogInformation("Added permission module: {Module}", module);
            }
        }

        // Remove obsolete modules
        var validModules = requiredModules.Select(m => m.Code).ToHashSet();
        var obsoleteModules = existingModules.Where(p => !validModules.Contains(p.Module)).ToList();
        if (obsoleteModules.Count > 0)
        {
            var obsoleteIds = obsoleteModules.Select(m => m.Id).ToList();
            var orphanedRolePerms = await context.RolePermissions
                .Where(rp => obsoleteIds.Contains(rp.PermissionId))
                .ToListAsync();
            if (orphanedRolePerms.Count > 0)
            {
                context.RolePermissions.RemoveRange(orphanedRolePerms);
                logger.LogInformation("Removed {Count} orphaned RolePermissions", orphanedRolePerms.Count);
            }

            context.Permissions.RemoveRange(obsoleteModules);
            foreach (var m in obsoleteModules)
                logger.LogInformation("Removed obsolete permission module: {Module}", m.Module);
            changed = true;
        }

        if (changed)
        {
            await context.SaveChangesAsync();
            logger.LogInformation("Permission modules synced: {Total} modules", requiredModules.Length);
        }
        else
        {
            logger.LogInformation("Permission modules already up to date ({Count} modules)", requiredModules.Length);
        }
    }

    /// <summary>Quyền con mới: sao chép từ quyền cha để không ai mất quyền đang có.</summary>
    static readonly (string Sub, string Parent, Func<bool, bool, bool, bool, bool, bool,
        (bool v, bool c, bool e, bool d, bool x, bool a)> Map)[] SubPermissionCopies =
    [
        // Đổi giá / chiết khấu trước đây đi theo quyền Thanh toán (PosSell · Duyệt).
        ("PosSellPriceEdit", "PosSell", (v, c, e, d, x, a) => (v && a, false, a, false, false, false)),
        ("PosSellDiscount", "PosSell", (v, c, e, d, x, a) => (v && a, false, a, false, false, false)),
        // Hủy hóa đơn đã thu trước đây cũng là PosSell · Duyệt.
        ("PosSellCancelPaid", "PosSell", (v, c, e, d, x, a) => (v && a, false, false, false, false, a)),
        // Hủy món đã gửi bếp (2026-10) trước đây ai gọi món được cũng làm được — nay chỉ chủ / quản lý giữ nguyên;
        // thu ngân / order cần quản lý duyệt (hoặc chủ tick riêng) — xem RoleScopedSub.
        ("PosSellVoidSent", "PosSell", (v, c, e, d, x, a) => (v && a, false, false, false, false, a)),
        // In tạm tính (2026-12) trước đây ai gọi món được (Bán hàng · Thêm) cũng in được — giữ nguyên cho mọi vai trò;
        // chủ bỏ tick riêng cho tài khoản chỉ order.
        ("PosSellPrintBill", "PosSell", (v, c, e, d, x, a) => (v && c, false, false, false, false, c)),
        // Ai xem được Hàng hóa đều đang thấy giá vốn.
        ("PosViewCost", "PosProducts", (v, c, e, d, x, a) => (v, false, false, false, false, false)),
        // Hợp đồng & thu tiền theo đợt tách khỏi Báo giá — ai đang dùng Báo giá giữ nguyên quyền.
        ("PosContracts", "PosQuotes", (v, c, e, d, x, a) => (v, c, e, d, x, a)),
        // Khuyến mãi tự động (2026-10) — ai quản lý Hàng hóa (vd đang tạo voucher, bảng giá) được quản lý khuyến mãi.
        ("PosPromotions", "PosProducts", (v, c, e, d, x, a) => (v, c, e, d, false, false)),
        // Báo cáo phân tích tách khỏi Báo cáo chấm công; sổ khách / thẻ tập tách khỏi báo cáo POS chung.
        ("HrAnalyticsReport", "AttendanceReport", (v, c, e, d, x, a) => (v, false, false, false, x, false)),
        ("PosReportStayGuests", "PosSalesReport", (v, c, e, d, x, a) => (v, false, false, false, x, false)),
        ("PosReportSessionExpiry", "PosSalesReport", (v, c, e, d, x, a) => (v, false, false, false, x, false)),
        // Check-in gym (2026-10) tách khỏi Bán hàng: ai đang bán hàng giữ xem + check-in; sửa (bảo lưu, khung giờ,
        // gỡ hội viên) chỉ chủ / quản lý — xem RoleScopedSubs.
        ("PosGymCheckIn", "PosSell", (v, c, e, d, x, a) => (v, c, e, d, x, a)),
        // Điều chỉnh công nợ & hạn mức (2026-10) tách khỏi Khách hàng · Sửa — chỉ chủ / quản lý / kế toán.
        ("PosDebtAdjust", "PosCustomers", (v, c, e, d, x, a) => (v, false, e, false, false, false)),
        // PT · Khách của tôi (2026-10): chủ / quản lý thấy mọi PT; nhân viên PT do chủ cấp riêng (phòng ban PT).
        ("PosGymTrainer", "PosGymCheckIn", (v, c, e, d, x, a) => (v, c, e, d, false, false)),
    ];

    /// <summary>
    /// Quyền con chỉ sao chép cho một số vai trò (vai trò khác: giới hạn / không cấp), không sao chép quyền theo phòng ban.
    /// Trả null = không cấp.
    /// </summary>
    static (bool v, bool c, bool e, bool d, bool x, bool a)? RoleScopedSub(string sub, string role,
        (bool v, bool c, bool e, bool d, bool x, bool a) f) => sub switch
    {
        "PosGymCheckIn" => role is "Admin" or "Director" or "Manager" ? f : (f.v, f.c, false, false, f.x, false),
        "PosDebtAdjust" => role is "Admin" or "Director" or "Manager" or "Accountant" ? f : null,
        "PosGymTrainer" => role is "Admin" or "Director" or "Manager" ? f : null,
        "PosSellVoidSent" => role is "Admin" or "Director" or "Manager" ? f : null,
        _ => f,
    };

    static readonly HashSet<string> RoleOnlySubs = ["PosGymCheckIn", "PosDebtAdjust", "PosGymTrainer", "PosSellVoidSent"];

    /// <summary>Chức năng có nút / API xuất mới được kiểm quyền Xuất — cấp Xuất cho ai đang Xem (một lần).</summary>
    static readonly string[] ExportGateModules =
    [
        "ActivityLog", "KPI", "PosPrinters", "PosQuotes", "PosShipping", "Task", "Meal", "WorkSchedule",
        "PosEInvoice", "PosSaleOrders", "AttendanceSummary", "AttendanceByShift", "Attendance",
        "PosSalesReport", "PosReportRevenue", "PosReportSoldGoods", "PosReportStock", "PosReportPurchases",
        "PosReportPayment", "PosReportDebt", "PosReportExpiry", "PosReportProfit", "PosReportExpense",
        "PosReportEndOfDay", "PosReportStaffRevenue", "PosReportStaffCommission", "PosReportCashbook",
        "PosReportPnl", "PosReportVoucher",
    ];

    /// <summary>
    /// Tách quyền (2026-09): chèn dòng quyền con còn thiếu theo quyền cha (không ghi đè chỉnh tay),
    /// và một lần duy nhất bật Xuất cho ai đang Xem ở các chức năng mới kiểm quyền Xuất.
    /// </summary>
    private async Task PatchPermissionSplitAsync()
    {
        var codes = SubPermissionCopies.SelectMany(s => new[] { s.Sub, s.Parent }).Distinct().ToArray();
        var perms = await context.Permissions.AsNoTracking().Where(p => codes.Contains(p.Module)).ToListAsync();
        var idOf = perms.ToDictionary(p => p.Module, p => p.Id);
        var inserted = 0;
        foreach (var (sub, parent, map) in SubPermissionCopies)
        {
            if (!idOf.TryGetValue(sub, out var subId) || !idOf.TryGetValue(parent, out var parentId)) continue;

            var haveRole = (await context.RolePermissions.AsNoTracking()
                    .Where(r => r.PermissionId == subId)
                    .Select(r => new { r.RoleName, r.StoreId }).ToListAsync())
                .Select(x => (x.RoleName, x.StoreId)).ToHashSet();
            var parentRows = await context.RolePermissions.AsNoTracking()
                .Where(r => r.PermissionId == parentId && r.IsActive).ToListAsync();
            foreach (var src in parentRows)
            {
                if (haveRole.Contains((src.RoleName, src.StoreId))) continue;
                var f = map(src.CanView, src.CanCreate, src.CanEdit, src.CanDelete, src.CanExport, src.CanApprove);
                // Quản lý trước đây được đổi giá / chiết khấu không cần tick Duyệt.
                if (src.RoleName == "Manager" && sub is "PosSellPriceEdit" or "PosSellDiscount")
                    f = (src.CanView, false, true, false, false, false);
                if (RoleScopedSub(sub, src.RoleName, f) is not { } scoped) continue;
                f = scoped;
                if (!f.v && !f.c && !f.e && !f.d && !f.x && !f.a) continue;
                context.RolePermissions.Add(new RolePermission
                {
                    Id = Guid.NewGuid(),
                    RoleName = src.RoleName,
                    RoleDisplayName = src.RoleDisplayName,
                    PermissionId = subId,
                    StoreId = src.StoreId,
                    CanView = f.v, CanCreate = f.c, CanEdit = f.e, CanDelete = f.d, CanExport = f.x, CanApprove = f.a,
                    IsActive = true,
                    CreatedAt = DateTime.UtcNow,
                    CreatedBy = "System",
                });
                haveRole.Add((src.RoleName, src.StoreId));
                inserted++;
            }

            if (RoleOnlySubs.Contains(sub)) continue;
            var haveDept = (await context.DepartmentPermissions.AsNoTracking()
                    .Where(r => r.PermissionId == subId)
                    .Select(r => new { r.UserId, r.DepartmentId, r.StoreId }).ToListAsync())
                .Select(x => (x.UserId, x.DepartmentId, x.StoreId)).ToHashSet();
            var parentDept = await context.DepartmentPermissions.AsNoTracking()
                .Where(r => r.PermissionId == parentId && r.IsActive).ToListAsync();
            foreach (var src in parentDept)
            {
                if (haveDept.Contains((src.UserId, src.DepartmentId, src.StoreId))) continue;
                var f = map(src.CanView, src.CanCreate, src.CanEdit, src.CanDelete, src.CanExport, src.CanApprove);
                if (!f.v && !f.c && !f.e && !f.d && !f.x && !f.a) continue;
                context.DepartmentPermissions.Add(new DepartmentPermission
                {
                    Id = Guid.NewGuid(),
                    UserId = src.UserId,
                    DepartmentId = src.DepartmentId,
                    PermissionId = subId,
                    IncludeChildren = src.IncludeChildren,
                    StoreId = src.StoreId,
                    CanView = f.v, CanCreate = f.c, CanEdit = f.e, CanDelete = f.d, CanExport = f.x, CanApprove = f.a,
                    IsActive = true,
                    GrantedBy = "System",
                    Note = "Tách quyền từ " + parent,
                });
                haveDept.Add((src.UserId, src.DepartmentId, src.StoreId));
                inserted++;
            }
        }
        if (inserted > 0)
        {
            await context.SaveChangesAsync();
            logger.LogInformation("Permission split: inserted {Count} sub-permission rows", inserted);
        }

        // Một lần: bật Xuất cho ai đang Xem (trước đây xuất không cần quyền Xuất).
        var exportModules = string.Join(",", ExportGateModules.Select(m => "'" + m + "'"));
        await context.Database.ExecuteSqlRawAsync(
            @"CREATE TABLE IF NOT EXISTS ""SboxDataMigrations"" (""Id"" character varying(100) NOT NULL PRIMARY KEY, ""AppliedAt"" timestamp with time zone NOT NULL DEFAULT now());
DO $$ BEGIN
IF NOT EXISTS (SELECT 1 FROM ""SboxDataMigrations"" WHERE ""Id"" = 'perm-export-v1') THEN
  UPDATE ""RolePermissions"" rp SET ""CanExport"" = true
    FROM ""Permissions"" p WHERE p.""Id"" = rp.""PermissionId"" AND p.""Module"" IN (" + exportModules + @")
    AND rp.""CanView"" AND NOT rp.""CanExport"";
  UPDATE ""DepartmentPermissions"" dp SET ""CanExport"" = true
    FROM ""Permissions"" p WHERE p.""Id"" = dp.""PermissionId"" AND p.""Module"" IN (" + exportModules + @")
    AND dp.""CanView"" AND NOT dp.""CanExport"";
  INSERT INTO ""SboxDataMigrations"" (""Id"") VALUES ('perm-export-v1');
END IF;
END $$;");

        // Một lần: tách báo cáo phân tích nhân sự / sổ khách lưu trú / thẻ tập thành chức năng gói riêng —
        // gói / cửa hàng đang thấy các báo cáo này (qua Báo cáo chấm công / Bán hàng) giữ nguyên.
        await context.Database.ExecuteSqlRawAsync(
            @"DO $$ BEGIN
IF NOT EXISTS (SELECT 1 FROM ""SboxDataMigrations"" WHERE ""Id"" = 'pkg-report-split-v1') THEN
  UPDATE ""ServicePackages"" SET ""AllowedModules"" = (""AllowedModules""::jsonb || '[""HrAnalyticsReport""]'::jsonb)::text
    WHERE ""AllowedModules"" IS NOT NULL AND ""AllowedModules"" LIKE '[%'
      AND ""AllowedModules""::jsonb ? 'AttendanceReport' AND NOT (""AllowedModules""::jsonb ? 'HrAnalyticsReport');
  UPDATE ""ServicePackages"" SET ""AllowedModules"" = (""AllowedModules""::jsonb || '[""PosReportStayGuests"",""PosReportSessionExpiry""]'::jsonb)::text
    WHERE ""AllowedModules"" IS NOT NULL AND ""AllowedModules"" LIKE '[%'
      AND ""AllowedModules""::jsonb ? 'PosSell' AND NOT (""AllowedModules""::jsonb ? 'PosReportStayGuests');
  UPDATE ""Stores"" SET ""ExtraModules"" = (""ExtraModules""::jsonb || '[""HrAnalyticsReport""]'::jsonb)::text
    WHERE ""ExtraModules"" IS NOT NULL AND ""ExtraModules"" LIKE '[%'
      AND ""ExtraModules""::jsonb ? 'AttendanceReport' AND NOT (""ExtraModules""::jsonb ? 'HrAnalyticsReport');
  UPDATE ""Stores"" SET ""ExtraModules"" = (""ExtraModules""::jsonb || '[""PosReportStayGuests"",""PosReportSessionExpiry""]'::jsonb)::text
    WHERE ""ExtraModules"" IS NOT NULL AND ""ExtraModules"" LIKE '[%'
      AND ""ExtraModules""::jsonb ? 'PosSell' AND NOT (""ExtraModules""::jsonb ? 'PosReportStayGuests');
  INSERT INTO ""SboxDataMigrations"" (""Id"") VALUES ('pkg-report-split-v1');
END IF;
END $$;");

        // Một lần: Check-in gym thành chức năng gói riêng — cửa hàng đang dùng (có hội viên trên máy / lượt tập)
        // được thêm vào chức năng riêng của cửa hàng, cửa hàng khác (bán lẻ…) không còn thấy.
        await context.Database.ExecuteSqlRawAsync(
            @"DO $$ BEGIN
IF NOT EXISTS (SELECT 1 FROM ""SboxDataMigrations"" WHERE ""Id"" = 'pkg-pos-gym-v1') THEN
  UPDATE ""Stores"" s SET ""ExtraModules"" =
      (CASE WHEN s.""ExtraModules"" IS NOT NULL AND s.""ExtraModules"" LIKE '[%' THEN s.""ExtraModules""::jsonb ELSE '[]'::jsonb END
       || '[""PosGymCheckIn""]'::jsonb)::text
    WHERE (EXISTS (SELECT 1 FROM ""PosGymMemberDevices"" m WHERE m.""StoreId"" = s.""Id"")
           OR EXISTS (SELECT 1 FROM ""PosGymVisits"" v WHERE v.""StoreId"" = s.""Id""))
      AND NOT (CASE WHEN s.""ExtraModules"" IS NOT NULL AND s.""ExtraModules"" LIKE '[%' THEN s.""ExtraModules""::jsonb ELSE '[]'::jsonb END
               @> '[""PosGymCheckIn""]'::jsonb);
  UPDATE ""ServicePackages"" SET ""AllowedModules"" = (""AllowedModules""::jsonb || '[""PosGymCheckIn""]'::jsonb)::text
    WHERE ""AllowedModules"" IS NOT NULL AND ""AllowedModules"" LIKE '[%'
      AND ""AllowedModules""::jsonb @> '[""PosKds"",""PosQuotes"",""PosContracts""]'::jsonb
      AND NOT (""AllowedModules""::jsonb @> '[""PosGymCheckIn""]'::jsonb);
  INSERT INTO ""SboxDataMigrations"" (""Id"") VALUES ('pkg-pos-gym-v1');
END IF;
END $$;");

        // Một lần: tách «Hợp đồng & thu tiền theo đợt» khỏi «Báo giá» — gói / cửa hàng đang có Báo giá được thêm Hợp đồng.
        await context.Database.ExecuteSqlRawAsync(
            @"DO $$ BEGIN
IF NOT EXISTS (SELECT 1 FROM ""SboxDataMigrations"" WHERE ""Id"" = 'pkg-pos-contracts-v1') THEN
  UPDATE ""ServicePackages"" SET ""AllowedModules"" = (""AllowedModules""::jsonb || '[""PosContracts""]'::jsonb)::text
    WHERE ""AllowedModules"" IS NOT NULL AND ""AllowedModules"" LIKE '[%'
      AND ""AllowedModules""::jsonb @> '[""PosQuotes""]'::jsonb AND NOT (""AllowedModules""::jsonb @> '[""PosContracts""]'::jsonb);
  UPDATE ""Stores"" SET ""ExtraModules"" = (""ExtraModules""::jsonb || '[""PosContracts""]'::jsonb)::text
    WHERE ""ExtraModules"" IS NOT NULL AND ""ExtraModules"" LIKE '[%'
      AND ""ExtraModules""::jsonb @> '[""PosQuotes""]'::jsonb AND NOT (""ExtraModules""::jsonb @> '[""PosContracts""]'::jsonb);
  INSERT INTO ""SboxDataMigrations"" (""Id"") VALUES ('pkg-pos-contracts-v1');
END IF;
END $$;");

        // Một lần: chức năng mới «Khuyến mãi tự động» — gói / cửa hàng đang bán hàng (có Hàng hóa) được bật sẵn;
        // Super Admin bỏ tick ở gói nào không muốn cho dùng.
        await context.Database.ExecuteSqlRawAsync(
            @"DO $$ BEGIN
IF NOT EXISTS (SELECT 1 FROM ""SboxDataMigrations"" WHERE ""Id"" = 'pkg-pos-promotions-v1') THEN
  UPDATE ""ServicePackages"" SET ""AllowedModules"" = (""AllowedModules""::jsonb || '[""PosPromotions""]'::jsonb)::text
    WHERE ""AllowedModules"" IS NOT NULL AND ""AllowedModules"" LIKE '[%'
      AND ""AllowedModules""::jsonb @> '[""PosProducts""]'::jsonb AND NOT (""AllowedModules""::jsonb @> '[""PosPromotions""]'::jsonb);
  UPDATE ""Stores"" SET ""ExtraModules"" = (""ExtraModules""::jsonb || '[""PosPromotions""]'::jsonb)::text
    WHERE ""ExtraModules"" IS NOT NULL AND ""ExtraModules"" LIKE '[%'
      AND ""ExtraModules""::jsonb @> '[""PosProducts""]'::jsonb AND NOT (""ExtraModules""::jsonb @> '[""PosPromotions""]'::jsonb);
  INSERT INTO ""SboxDataMigrations"" (""Id"") VALUES ('pkg-pos-promotions-v1');
END IF;
END $$;");

        // Một lần: Truyền thông bắt đầu kiểm quyền «Thêm» khi đăng bài — ai đang Xem thì giữ quyền đăng như cũ.
        await context.Database.ExecuteSqlRawAsync(
            @"DO $$ BEGIN
IF NOT EXISTS (SELECT 1 FROM ""SboxDataMigrations"" WHERE ""Id"" = 'perm-comm-create-v1') THEN
  UPDATE ""RolePermissions"" rp SET ""CanCreate"" = true
    FROM ""Permissions"" p WHERE p.""Id"" = rp.""PermissionId"" AND p.""Module"" = 'Communication'
    AND rp.""CanView"" AND NOT rp.""CanCreate"";
  UPDATE ""DepartmentPermissions"" dp SET ""CanCreate"" = true
    FROM ""Permissions"" p WHERE p.""Id"" = dp.""PermissionId"" AND p.""Module"" = 'Communication'
    AND dp.""CanView"" AND NOT dp.""CanCreate"";
  INSERT INTO ""SboxDataMigrations"" (""Id"") VALUES ('perm-comm-create-v1');
END IF;
END $$;");

        // Một lần: chốt lương chuyển từ quyền «Xuất» sang «Duyệt» bảng lương — ai đang chốt được (có Xuất) giữ nguyên.
        await context.Database.ExecuteSqlRawAsync(
            @"DO $$ BEGIN
IF NOT EXISTS (SELECT 1 FROM ""SboxDataMigrations"" WHERE ""Id"" = 'perm-payroll-approve-v1') THEN
  UPDATE ""RolePermissions"" rp SET ""CanApprove"" = true
    FROM ""Permissions"" p WHERE p.""Id"" = rp.""PermissionId"" AND p.""Module"" = 'Payroll'
    AND rp.""CanExport"" AND NOT rp.""CanApprove"";
  UPDATE ""DepartmentPermissions"" dp SET ""CanApprove"" = true
    FROM ""Permissions"" p WHERE p.""Id"" = dp.""PermissionId"" AND p.""Module"" = 'Payroll'
    AND dp.""CanExport"" AND NOT dp.""CanApprove"";
  INSERT INTO ""SboxDataMigrations"" (""Id"") VALUES ('perm-payroll-approve-v1');
END IF;
END $$;");

        // Một lần: thu hồi quyền nhạy cảm do cách cấp mặc định cũ để lại (không phải chủ cửa hàng tick) —
        // thu ngân: báo cáo lợi nhuận / lãi lỗ / sổ quỹ, hủy hóa đơn đã thu, sửa giá, xem giá vốn;
        // phục vụ: giá vốn; nhân viên: bảng lương cửa hàng, thiết lập lương. Chủ cửa hàng tick lại nếu cần.
        await context.Database.ExecuteSqlRawAsync(
            @"DO $$ BEGIN
IF NOT EXISTS (SELECT 1 FROM ""SboxDataMigrations"" WHERE ""Id"" = 'perm-revoke-legacy-v1') THEN
  UPDATE ""RolePermissions"" rp SET ""CanView"" = false, ""CanCreate"" = false, ""CanEdit"" = false,
      ""CanDelete"" = false, ""CanExport"" = false, ""CanApprove"" = false,
      ""UpdatedAt"" = now(), ""UpdatedBy"" = 'perm-revoke-legacy-v1'
    FROM ""Permissions"" p
    WHERE p.""Id"" = rp.""PermissionId""
      AND (rp.""CanView"" OR rp.""CanCreate"" OR rp.""CanEdit"" OR rp.""CanDelete"" OR rp.""CanExport"" OR rp.""CanApprove"")
      AND (
        (rp.""RoleName"" = 'Cashier' AND p.""Module"" IN
          ('PosReportProfit', 'PosReportPnl', 'PosReportCashbook', 'PosSellCancelPaid', 'PosSellPriceEdit', 'PosViewCost'))
        OR (rp.""RoleName"" = 'Waiter' AND p.""Module"" = 'PosViewCost')
        OR (rp.""RoleName"" = 'Employee' AND p.""Module"" IN ('Payroll', 'SalarySettings')));
  INSERT INTO ""SboxDataMigrations"" (""Id"") VALUES ('perm-revoke-legacy-v1');
END IF;
END $$;");
    }

    /// <summary>
    /// Role đã có PosSell nhưng chưa có dòng KDS/QR/ca/máy in/HĐĐT → chèn (không ghi đè chỉnh tay).
    /// </summary>
    private async Task PatchPosSellOpsRolePermissionsAsync()
    {
        var opsCodes = PosPackageDefaults.SellAddonModules
            .Concat(["PosKds", "PosQrOrder", "PosCashierShift", "PosPrinters", "PosStorePrinters", "PosEInvoice", "PosShipping"])
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToArray();
        var perms = await context.Permissions
            .Where(p => p.Module == "PosSell" || opsCodes.Contains(p.Module))
            .ToListAsync();
        var sell = perms.FirstOrDefault(p => p.Module == "PosSell");
        if (sell == null) return;
        var ops = perms.Where(p => p.Module != "PosSell").ToList();
        if (ops.Count == 0) return;

        var sellRows = await context.RolePermissions
            .Where(rp => rp.PermissionId == sell.Id && rp.IsActive)
            .ToListAsync();
        if (sellRows.Count == 0) return;

        var opIds = ops.Select(o => o.Id).ToList();
        var existing = await context.RolePermissions
            .Where(rp => opIds.Contains(rp.PermissionId))
            .Select(rp => new { rp.RoleName, rp.StoreId, rp.PermissionId })
            .ToListAsync();
        var have = existing
            .Select(x => (x.RoleName, Store: x.StoreId, x.PermissionId))
            .ToHashSet();

        var inserted = 0;
        foreach (var src in sellRows)
        {
            foreach (var op in ops)
            {
                if (have.Contains((src.RoleName, src.StoreId, op.Id))) continue;
                // Không copy PosSell sang chức năng tick riêng — dòng thiếu hoặc đã tắt phải giữ nguyên.
                if (op.Module is "PosKds" or "PosQrOrder" or "PosQuotes" or "PosEInvoice"
                    or "PosShipping" or "PosCustomerDisplay" or "PosBooking" or "PosPrinters"
                    or "PosStorePrinters" or "SettingsHub" or "PosCustomers" or "PosWarranty"
                    or "PosCashierShift")
                    continue;
                var (v, c, e, d, x, a) = ModulePermissionDefaults.Get(src.RoleName, op.Module);
                if (!v && !c && !e && !d && !x && !a)
                {
                    // Thiết lập POS: admin tick trên ma trận — không copy từ PosSell.
                    if (op.Module is "PosStorePrinters" or "SettingsHub") continue;
                    v = src.CanView;
                    c = src.CanCreate && op.Module is "PosKds" or "PosCashierShift";
                    e = (src.CanEdit || src.CanCreate) && op.Module is "PosQrOrder" or "PosPrinters";
                    if (op.Module == "PosShipping")
                    {
                        v = src.CanView;
                        c = src.CanCreate;
                        e = src.CanEdit;
                    }
                    a = src.CanApprove && op.Module == "PosEInvoice";
                    if (op.Module == "PosEInvoice") v = src.CanView;
                    if (op.Module is "PosPrinters" or "PosQrOrder" or "PosKds") v = src.CanView;
                }
                if (!v && !c && !e && !d && !x && !a) continue;
                context.RolePermissions.Add(new RolePermission
                {
                    Id = Guid.NewGuid(),
                    RoleName = src.RoleName,
                    RoleDisplayName = src.RoleDisplayName,
                    PermissionId = op.Id,
                    StoreId = src.StoreId,
                    CanView = v,
                    CanCreate = c,
                    CanEdit = e,
                    CanDelete = d,
                    CanExport = x,
                    CanApprove = a,
                    IsActive = true,
                    CreatedAt = DateTime.UtcNow,
                    CreatedBy = "System",
                });
                inserted++;
            }
        }
        if (inserted > 0)
            logger.LogInformation("Patched {Count} POS ops RolePermissions from PosSell", inserted);
    }

    /// <summary>
    /// Role đã có PosSalesReport hoặc PosProducts (xem/xuất) → chèn 14 báo cáo tách (không ghi đè).
    /// </summary>
    private async Task PatchPosReportRolePermissionsAsync()
    {
        var reportCodes = PosPackageDefaults.ReportModules;
        var perms = await context.Permissions
            .Where(p => p.Module == "PosSalesReport" || p.Module == "PosProducts" || reportCodes.Contains(p.Module))
            .ToListAsync();
        var srcPerms = perms.Where(p => p.Module is "PosSalesReport" or "PosProducts").ToList();
        var reports = perms.Where(p => reportCodes.Contains(p.Module, StringComparer.OrdinalIgnoreCase)).ToList();
        if (srcPerms.Count == 0 || reports.Count == 0) return;

        var srcIds = srcPerms.Select(p => p.Id).ToList();
        var srcRows = await context.RolePermissions
            .Where(rp => srcIds.Contains(rp.PermissionId) && rp.IsActive && (rp.CanView || rp.CanExport))
            .ToListAsync();
        if (srcRows.Count == 0) return;

        var reportIds = reports.Select(r => r.Id).ToList();
        var existing = await context.RolePermissions
            .Where(rp => reportIds.Contains(rp.PermissionId))
            .Select(rp => new { rp.RoleName, rp.StoreId, rp.PermissionId })
            .ToListAsync();
        var have = existing
            .Select(x => (x.RoleName, Store: x.StoreId, x.PermissionId))
            .ToHashSet();

        var inserted = 0;
        foreach (var grp in srcRows.GroupBy(r => (r.RoleName, r.StoreId)))
        {
            var view = grp.Any(r => r.CanView);
            var export = grp.Any(r => r.CanExport);
            if (!view && !export) continue;
            var sample = grp.First();
            foreach (var report in reports)
            {
                if (have.Contains((sample.RoleName, sample.StoreId, report.Id))) continue;
                var (v, c, e, d, x, a) = ModulePermissionDefaults.Get(sample.RoleName, report.Module);
                if (!v && !x)
                {
                    v = view;
                    x = export;
                }
                if (!v && !x) continue;
                context.RolePermissions.Add(new RolePermission
                {
                    Id = Guid.NewGuid(),
                    RoleName = sample.RoleName,
                    RoleDisplayName = sample.RoleDisplayName,
                    PermissionId = report.Id,
                    StoreId = sample.StoreId,
                    CanView = v,
                    CanCreate = c,
                    CanEdit = e,
                    CanDelete = d,
                    CanExport = x,
                    CanApprove = a,
                    IsActive = true,
                    CreatedAt = DateTime.UtcNow,
                    CreatedBy = "System",
                });
                inserted++;
            }
        }
        if (inserted > 0)
            logger.LogInformation("Patched {Count} POS report RolePermissions from PosSalesReport/PosProducts", inserted);
    }

    /// <summary>Gói đang có PosSalesReport (hoặc kho PosProducts) → bổ sung 14 báo cáo tách.</summary>
    private async Task PatchPosReportPackageModulesAsync()
    {
        var packages = await context.ServicePackages
            .Where(p => p.IsActive)
            .ToListAsync();
        foreach (var pkg in packages)
        {
            var mods = StorePackageHelper.DeserializeModules(pkg.AllowedModules);
            var hasHub = mods.Contains("PosSalesReport", StringComparer.OrdinalIgnoreCase);
            var hasWh = mods.Contains("PosProducts", StringComparer.OrdinalIgnoreCase);
            if (!hasHub && !hasWh) continue;
            var add = hasHub
                ? PosPackageDefaults.ReportModules
                : new[] { "PosReportSoldGoods", "PosReportStock", "PosReportExpiry", "PosReportEndOfDay" };
            var changed = false;
            foreach (var code in add)
            {
                if (mods.Contains(code, StringComparer.OrdinalIgnoreCase)) continue;
                mods.Add(code);
                changed = true;
            }
            if (!changed) continue;
            pkg.AllowedModules = System.Text.Json.JsonSerializer.Serialize(mods);
            pkg.UpdatedAt = DateTime.UtcNow;
            pkg.UpdatedBy = "System";
            logger.LogInformation("Added POS report modules to package: {Name}", pkg.Name);
        }
    }

    #endregion

}
