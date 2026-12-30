using Microsoft.Extensions.Caching.Memory;
using System.Security.Claims;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Infrastructure.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Middlewares;

/// <summary>
/// Blocks store-scoped API calls when the route maps to a module outside the store's service package.
/// </summary>
public class StorePackageModuleMiddleware
{
    private readonly RequestDelegate _next;
    private readonly ILogger<StorePackageModuleMiddleware> _logger;

    private static readonly string[] BypassPrefixes =
    [
        "/api/auth",
        "/api/agent",
        "/api/agentregistration",
        "/api/system-admin",
        "/api/settings/my-modules",
        "/api/settings/public",
        "/api/publicsettings",
        "/api/webhooks/payment",
        "/api/webhooks/shipping",
        "/api/upload/public-serve",
        "/api/pos/customer-display/public-state",
        "/api/store/license",
        "/api/permission-management/my-permissions",
        "/api/notifications",
        "/api/notification-preferences",
        "/api/hubs/",
        "/health",
    ];

  private static readonly (string Prefix, string Module)[] RouteModuleMap =
    [
        ("/api/ai/assistant", "AIAssistant"),
        // Cấu hình / thử khóa AI: theo gói có Trợ lý AI (không bắt buộc gói Truyền thông nội bộ).
        ("/api/communications/ai/config", "AIAssistant"),
        ("/api/communications/ai/test", "AIAssistant"),
        ("/api/employees", "Employee"),
        ("/api/departments", "Department"),
        ("/api/deviceusers", "DeviceUser"),
        ("/api/leaves", "Leave"),
        ("/api/annual-leave", "Leave"),
        ("/api/attendances", "Attendance"),
        ("/api/boss/staff-today", "Attendance"),
        ("/api/workschedules", "WorkSchedule"),
        ("/api/payroll", "Payroll"),
        ("/api/payslips", "Payslip"),
        // Chốt lương / trả lương / file chuyển lương là việc của Bảng lương (Phiếu lương cá nhân luôn mở).
        ("/api/payslips/finalize", "Payroll"),
        ("/api/payslips/payment-info", "Payroll"),
        ("/api/payslips/pay", "Payroll"),
        ("/api/payslips/bank-export", "Payroll"),
        ("/api/bonuspenalties", "BonusPenalty"),
        ("/api/penaltytickets", "PenaltyTickets"),
        ("/api/advancerequests", "AdvanceRequests"),
        ("/api/businesstripcases", "BusinessTripExpense"),
        ("/api/cashtransactions", "CashTransaction"),
        ("/api/assets", "Asset"),
        ("/api/tasks", "Task"),
        ("/api/task-projects", "Task"),
        ("/api/communications", "Communication"),
        ("/api/kpi", "KPI"),
        ("/api/production", "Production"),
        ("/api/feedback", "Feedback"),
        ("/api/meals", "Meal"),
        ("/api/devices", "Device"),
        ("/api/shifts", "ShiftSetup"),
        ("/api/shift-salary-levels", "ShiftSetup"),
        ("/api/allowances", "Allowance"),
        ("/api/penalties", "PenaltySetup"),
        ("/api/insurance", "Insurance"),
        ("/api/tax", "Tax"),
        ("/api/permission-management", "Role"),
        ("/api/orgchart", "OrgChart"),
        ("/api/geofences", "Geofence"),
        ("/api/mobile-attendance", "MobileAttendance"),
        ("/api/mobile-devices", "MobileAttendance"),
        ("/api/reports/attendance", "AttendanceReport"),
        ("/api/reports/attendance-analytics", "AttendanceReport"),
        ("/api/reports/finance", "CashReport"),
        ("/api/reports/assets", "AssetReport"),
        ("/api/reports/executive", "Dashboard"),
        ("/api/reports/performance", "KPI"),
        ("/api/dashboard", "Dashboard"),
        ("/api/pos/payment-gateway", "PosSell"),
        ("/api/pos/shipping", "PosShipping"),
        ("/api/pos/sales/return-history", "PosSaleReturns"),
        ("/api/pos/sales", "PosSell"),
        ("/api/pos/purchase/receipts", "PosPurchaseReceipts"),
        ("/api/pos/purchase/returns", "PosPurchaseReturns"),
        ("/api/pos/purchase/suppliers", "PosPurchaseReceipts"),
        ("/api/pos/stock/counts", "PosStockCounts"),
        ("/api/pos/stock/damage", "PosDamageIssues"),
        ("/api/pos/stock/internal-use", "PosInternalUseIssues"),
        ("/api/pos/stock/issues", "PosProducts"),
        // Ledger / phiếu nhập nhanh / điều chỉnh tồn — thuộc kho hàng (PosProducts).
        ("/api/pos/stock", "PosProducts"),
        ("/api/pos/print-templates", "PosPrintTemplates"),
        ("/api/pos/quotes", "PosQuotes"),
        ("/api/pos/commercial-profile", "PosQuotes"),
        ("/api/pos/printers", "PosStorePrinters"),
        ("/api/pos/print-jobs", "PosSell"),
        ("/api/pos/product-printers", "PosStorePrinters"),
        ("/api/pos/kds", "PosKds"),
        ("/api/pos/qr-order", "PosQrOrder"),
        ("/api/pos/cashier-shifts", "PosCashierShift"),
        ("/api/pos/einvoice", "PosEInvoice"),
        ("/api/pos/vouchers", "PosProducts"),
        // Khuyến mãi theo gói: gói không có → màn bán không nhận chương trình (/active bị chặn).
        ("/api/pos/promotions", "PosPromotions"),
        ("/api/pos/warranty", "PosSell"),
        ("/api/pos/topping-groups", "PosProducts"),
        // Báo cáo POS — path → module tách; sibling được phép qua IsImplicitlyAllowed.
        ("/api/pos/reports/sales", "PosReportRevenue"),
        ("/api/pos/reports/goods", "PosReportSoldGoods"),
        ("/api/pos/reports/stock/health", "PosProducts"),
        ("/api/pos/reports/stock/lots", "PosReportExpiry"),
        ("/api/pos/reports/stock", "PosReportStock"),
        ("/api/pos/reports/purchases", "PosReportPurchases"),
        ("/api/pos/reports/customer-debt", "PosReportDebt"),
        ("/api/pos/reports/supplier-debt", "PosReportDebt"),
        ("/api/pos/reports/expenses", "PosReportExpense"),
        ("/api/pos/reports/cashbook", "PosReportCashbook"),
        ("/api/pos/reports/pnl", "PosReportPnl"),
        ("/api/pos/reports/vouchers", "PosReportVoucher"),
        ("/api/pos/reports/staff-commission", "PosReportStaffCommission"),
        ("/api/pos/reports/end-of-day", "PosReportEndOfDay"),
        ("/api/pos/reports/profit", "PosReportProfit"),
        ("/api/pos/reports/analysis", "PosSalesReport"),
        ("/api/pos/reports", "PosSalesReport"),
        ("/api/hkd", "HkdBooks"),
        ("/api/pos/customers", "PosCustomers"),
        // Check-in hội viên gym: chức năng gói riêng (trước đây rơi vào «/api/pos» = Bán hàng → mọi gói đều có).
        ("/api/pos/gym", "PosGymCheckIn"),
        ("/api/pos/resource-reservations", "PosBooking"),
        ("/api/pos/warranty", "PosWarranty"),
        ("/api/pos/customer-display", "PosCustomerDisplay"),
        ("/api/pos/catalog", "PosProducts"),
        ("/api/pos/products", "PosProducts"),
        ("/api/pos/price-lists", "PosSell"),
        // Floor / ngành hàng / kitchen-void / cancel-return-audits / sell-settings…
        ("/api/pos", "PosSell"),
    ];

    public StorePackageModuleMiddleware(RequestDelegate next, ILogger<StorePackageModuleMiddleware> logger)
    {
        _next = next;
        _logger = logger;
    }

    public async Task InvokeAsync(HttpContext context, ZKTecoDbContext db, Microsoft.Extensions.Caching.Memory.IMemoryCache cache)
    {
        if (!context.User.Identity?.IsAuthenticated ?? true)
        {
            await _next(context);
            return;
        }

        var role = context.User.FindFirst(ClaimTypes.Role)?.Value;
        if (role is "SuperAdmin" or "Agent")
        {
            await _next(context);
            return;
        }

        var storeIdClaim = context.User.FindFirst("storeId")?.Value;
        if (string.IsNullOrEmpty(storeIdClaim) || !Guid.TryParse(storeIdClaim, out var storeId))
        {
            await _next(context);
            return;
        }

        var path = context.Request.Path.Value?.ToLowerInvariant() ?? string.Empty;
        if (BypassPrefixes.Any(p => path.StartsWith(p, StringComparison.OrdinalIgnoreCase)))
        {
            await _next(context);
            return;
        }

        var module = ResolveModule(path);
        // Đường dẫn chưa khai trong bản đồ → suy chức năng từ thuộc tính quyền gắn trên API.
        var required = module == null
            ? Authorization.PackageEndpointRule.RequiredModules(context.GetEndpoint()).ToList()
            : [];
        if (module == null ? required.Count == 0 : FeatureModuleCatalog.IsSelfService(module))
        {
            await _next(context);
            return;
        }

        // Cache ngắn theo cửa hàng: tránh 1–2 truy vấn DB ở mỗi request (đổi gói có hiệu lực sau tối đa 30 giây).
        var allowed = await cache.GetOrCreateAsync($"pkgmods:{storeId}", async e =>
        {
            e.AbsoluteExpirationRelativeToNow = TimeSpan.FromSeconds(30);
            e.Size = 1; // MemoryCache của API có SizeLimit — thiếu Size là lỗi 500 mọi request
            return await StorePackageHelper.ResolveAllowedModulesAsync(db, storeId, context.RequestAborted);
        }) ?? [];
        var read = HttpMethods.IsGet(context.Request.Method) || HttpMethods.IsHead(context.Request.Method);
        var missing = module == null
            ? Authorization.PackageEndpointRule.Missing(path, read, required, allowed)
            : !StorePackageHelper.PackageIncludes(allowed, module)
              && !IsImplicitlyAllowed(path, context.Request.Method, module, allowed)
                ? module
                : null;
        if (missing != null)
        {
            await DenyAsync(context, storeId, role, path, missing,
                $"Gói dịch vụ của cửa hàng không bao gồm chức năng \"{FeatureModuleCatalog.DisplayNameOf(missing)}\". Vui lòng nâng cấp gói.");
            return;
        }

        if (IsStaffCloudPrintSubmit(path, context.Request.Method) &&
            !PosPackageDefaults.AllowsStaffCloudPrint(allowed))
        {
            await DenyAsync(context, storeId, role, path, PosPackageDefaults.PrintAgentModule,
                "Gói dịch vụ chưa có «Máy in cloud (Print Agent)» — máy này không gửi lệnh in qua máy in dùng chung được. " +
                "In bằng máy in nối trực tiếp hoặc nâng cấp gói.");
            return;
        }

        await _next(context);
    }

    async Task DenyAsync(HttpContext context, Guid storeId, string? role, string path, string module, string message)
    {
        _logger.LogWarning(
            "Package block: store {StoreId} role {Role} path {Path} module {Module}",
            storeId, role, path, module);

        context.Response.StatusCode = StatusCodes.Status403Forbidden;
        context.Response.Headers["X-SBOX-Error-Code"] = "PACKAGE_MODULE_DENIED";
        await context.Response.WriteAsJsonAsync(new
        {
            isSuccess = false,
            message,
            errors = new[] { "PACKAGE_MODULE_DENIED" }
        });
    }

    /// <summary>
    /// Máy nhân viên tạo lệnh in cloud (POST /api/pos/print-jobs) — cần gói Print Agent. In lại / hủy / Agent
    /// nhận lệnh vẫn theo gói Bán hàng: phiếu QR order, Tingee do máy chủ tạo vẫn in qua Agent.
    /// </summary>
    public static bool IsStaffCloudPrintSubmit(string path, string method) =>
        HttpMethods.IsPost(method) &&
        (path.TrimEnd('/').Equals("/api/pos/print-jobs", StringComparison.OrdinalIgnoreCase) ||
         // In thẳng qua Agent Windows cùng máy (trình duyệt ghi lại lần in) — cùng gói với in cloud.
         path.TrimEnd('/').Equals("/api/pos/print-jobs/local-log", StringComparison.OrdinalIgnoreCase));

    /// <summary>Module theo đường dẫn API (dùng chung cho gói dịch vụ + Lịch sử thao tác).</summary>
    public static string? ResolveModule(string path)
    {
        // Trả hàng bán: /api/pos/sales/{id}/return|returns/... (không chỉ return-history).
        if (path.StartsWith("/api/pos/sales/", StringComparison.OrdinalIgnoreCase) &&
            path.Contains("/return", StringComparison.OrdinalIgnoreCase))
            return "PosSaleReturns";

        // Hợp đồng & thu tiền theo đợt: /api/pos/quotes/{id}/contract|payments, /api/pos/quotes/receivables.
        if (path.StartsWith("/api/pos/quotes/", StringComparison.OrdinalIgnoreCase) &&
            (path.Contains("/contract", StringComparison.OrdinalIgnoreCase) ||
             path.Contains("/payments", StringComparison.OrdinalIgnoreCase) ||
             path.EndsWith("/receivables", StringComparison.OrdinalIgnoreCase)))
            return "PosContracts";

        // Longer / more specific prefixes first (map order is not guaranteed to be path-length sorted).
        string? best = null;
        var bestLen = -1;
        foreach (var (prefix, module) in RouteModuleMap)
        {
            if (path.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) &&
                prefix.Length > bestLen)
            {
                best = module;
                bestLen = prefix.Length;
            }
        }
        return best;
    }

    /// <summary>Mã chức năng mở menu Thiết lập Sbox (khớp app: PermissionNavigation.settingsMenuPackageModules).</summary>
    static readonly string[] SettingsMenuModules =
    [
        "SettingsHub", "ShiftSetup", "Holiday", "Device", "Allowance", "PenaltySetup", "Insurance", "Tax",
        "ProductSalary", "SalarySettings", "Branch", "Geofence", "SystemSettings", "NotificationSettings", "AIGemini",
        "PosPrintTemplates", "PosPrinters", "PosStorePrinters", "PosEInvoice", "PosShipping", "PosCustomerDisplay",
    ];

    static bool PackageOpensSettings(IReadOnlyList<string> allowed) =>
        SettingsMenuModules.Any(m => allowed.Contains(m, StringComparer.OrdinalIgnoreCase));

    /// <summary>Gói chỉ có PosSell vẫn đọc catalog/mẫu in; trả hàng cũng mở nếu có PosSell.</summary>
    private static bool IsImplicitlyAllowed(
        string path, string method, string module, IReadOnlyList<string> allowed)
    {
        // Trả hàng trên phiếu bán đi cùng gói Bán hàng.
        if (module.Equals("PosSaleReturns", StringComparison.OrdinalIgnoreCase) &&
            allowed.Contains("PosSell", StringComparer.OrdinalIgnoreCase))
            return true;

        // Ca thu ngân: thanh toán vẫn kiểm tra ca khi cửa hàng bật ca, dù menu đã tick riêng.
        if (module.Equals("PosCashierShift", StringComparison.OrdinalIgnoreCase) &&
            allowed.Contains("PosSell", StringComparer.OrdinalIgnoreCase))
            return true;

        // Máy in cloud: Super Admin tick PosStorePrinters. Gói cũ chỉ có PosPrinters vẫn dùng được.
        if (module.Equals("PosStorePrinters", StringComparison.OrdinalIgnoreCase) &&
            (allowed.Contains("PosStorePrinters", StringComparer.OrdinalIgnoreCase) ||
             allowed.Contains("PosPrinters", StringComparer.OrdinalIgnoreCase)))
            return true;

        // Thiết lập Sbox có ở mọi gói: «Thông tin cửa hàng» (tên, logo, địa chỉ, hồ sơ công ty) dùng chung API
        // /api/pos/sell-settings + /api/pos/commercial-profile — gói HRM (không có Bán hàng) vẫn phải mở được.
        if (PackageOpensSettings(allowed) &&
            (path.StartsWith("/api/pos/sell-settings", StringComparison.OrdinalIgnoreCase) ||
             path.StartsWith("/api/pos/commercial-profile", StringComparison.OrdinalIgnoreCase)))
            return true;

        // «Tài khoản nhận tiền» (VietQR / Tingee) dùng cho cả thu chi, không chỉ bán hàng.
        if ((allowed.Contains("CashTransaction", StringComparer.OrdinalIgnoreCase) ||
             allowed.Contains("BankAccount", StringComparer.OrdinalIgnoreCase)) &&
            (path.StartsWith("/api/pos/payment-gateway", StringComparison.OrdinalIgnoreCase) ||
             path.StartsWith("/api/pos/sales/bank-accounts", StringComparison.OrdinalIgnoreCase)))
            return true;

        if (!HttpMethods.IsGet(method) && !HttpMethods.IsHead(method))
            return false;

        if (!allowed.Contains("PosSell", StringComparer.OrdinalIgnoreCase))
            return false;

        if (module.Equals("PosProducts", StringComparison.OrdinalIgnoreCase))
        {
            return PosPackageDefaults.SellCatalogReadPrefixes.Any(p =>
                path.StartsWith(p, StringComparison.OrdinalIgnoreCase));
        }

        if (module.Equals("PosPrintTemplates", StringComparison.OrdinalIgnoreCase))
        {
            return path.StartsWith(
                PosPackageDefaults.SellPrintTemplatesReadPrefix,
                StringComparison.OrdinalIgnoreCase);
        }

        // Thu ngân cần tra khách / bảo hành khi bán dù gói chưa tick CRM/BH (chỉ GET).
        if (module.Equals("PosCustomers", StringComparison.OrdinalIgnoreCase) &&
            path.StartsWith("/api/pos/customers", StringComparison.OrdinalIgnoreCase))
            return true;
        if (module.Equals("PosWarranty", StringComparison.OrdinalIgnoreCase) &&
            path.StartsWith("/api/pos/warranty", StringComparison.OrdinalIgnoreCase))
            return true;

        if (path.StartsWith("/api/pos/reports", StringComparison.OrdinalIgnoreCase) &&
            PosPackageDefaults.PackageAllowsReportApi(path, allowed))
            return true;

        return false;
    }
}

public static class StorePackageModuleMiddlewareExtensions
{
    public static IApplicationBuilder UseStorePackageModuleCheck(this IApplicationBuilder app)
        => app.UseMiddleware<StorePackageModuleMiddleware>();
}
