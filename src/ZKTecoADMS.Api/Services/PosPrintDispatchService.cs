using System.Text.Json;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Interceptors;

namespace ZKTecoADMS.Api.Services;

public interface IPosPrintDispatchService
{
    Task<PosStorePrinter?> ResolvePrinterAsync(Guid storeId, PosPrintDocumentType documentType, CancellationToken ct = default);
    Task<IReadOnlyList<PosStorePrinter>> ResolvePrintersAsync(Guid storeId, PosPrintDocumentType documentType, CancellationToken ct = default);
    /// <summary>Như <see cref="ResolvePrintersAsync"/> nhưng chỉ máy dùng chung + máy của chi nhánh (ưu tiên máy chi nhánh).</summary>
    Task<IReadOnlyList<PosStorePrinter>> ResolvePrintersForBranchAsync(Guid storeId, PosPrintDocumentType documentType,
        Guid? branchId, CancellationToken ct = default);
    /// <summary>
    /// Đổi máy in gán cho món sang máy đúng chi nhánh của đơn: máy dùng chung / cùng chi nhánh giữ nguyên; máy chi nhánh
    /// khác → máy cùng «mã máy in» ở chi nhánh này; không có → null (dùng máy mặc định của chi nhánh).
    /// </summary>
    Task<Func<Guid?, Guid?>> BranchPrinterMapperAsync(Guid storeId, Guid? branchId, CancellationToken ct = default);
    Task EnsureDefaultRoutesAsync(Guid storeId, CancellationToken ct = default);
    Task<PosPrintJob> EnqueueJobAsync(EnqueuePrintJobRequest request, CancellationToken ct = default);
    /// <param name="excludePrinterIds">Máy in đang bận trên chính Agent (Agent chạy song song theo máy in).</param>
    Task<PosPrintJob?> ClaimNextJobAsync(Guid storeId, Guid agentId, CancellationToken ct = default,
        IReadOnlyCollection<Guid>? excludePrinterIds = null);
    /// <summary>Dọn lệnh treo / quá hạn của cửa hàng (job nền gọi định kỳ, không phụ thuộc Agent).</summary>
    Task SweepStuckJobsAsync(Guid storeId, CancellationToken ct = default);
    Task<PosPrintJob?> ClaimJobByIdAsync(Guid storeId, Guid agentId, Guid jobId, CancellationToken ct = default);
    Task<PosPrintJob?> MarkPrintingAsync(Guid jobId, Guid agentId, CancellationToken ct = default);
    Task<PosPrintJob?> CompleteJobAsync(Guid jobId, Guid agentId, CancellationToken ct = default);
    Task<PosPrintJob?> FailJobAsync(Guid jobId, Guid? agentId, string errorCode, string errorMessage, CancellationToken ct = default);
    /// Agent nhận nhầm (vd. USB không gắn) → trả Queued để máy Agent khác claim.
    Task<PosPrintJob?> ReleaseClaimAsync(Guid jobId, Guid agentId, string? reason, string? errorCode = null, CancellationToken ct = default);
    Task RegisterAgentHeartbeatAsync(Guid storeId, string deviceId, string? deviceName, string? employeeName, string? userId, IEnumerable<Guid> printerIds, string? appVersion, IEnumerable<Guid>? onlinePrinterIds = null, CancellationToken ct = default);
    Task MarkAgentOfflineAsync(Guid storeId, string deviceId, bool forceStop = true, CancellationToken ct = default);
    Task SetPrinterHealthAsync(Guid printerId, PosPrinterHealthStatus status, string? errorMessage, CancellationToken ct = default);
    /// <summary>In lại / chuyển máy in khác cho lệnh lỗi, bị hủy hoặc treo (đưa về «Chờ in», làm mới hạn).</summary>
    Task<PosPrintJob?> RetryJobAsync(Guid storeId, Guid jobId, Guid? printerId, string? by, CancellationToken ct = default);
    /// <summary>Hủy lệnh chưa in xong (thu ngân bỏ phiếu treo).</summary>
    Task<PosPrintJob?> CancelJobAsync(Guid storeId, Guid jobId, string? by, CancellationToken ct = default);
    /// <summary>Phiếu bếp server tự gửi không in được → trả dòng món về «chưa báo bếp», báo các máy bán.</summary>
    Task RevertKitchenLinesAsync(Guid storeId, Guid orderId, IReadOnlyCollection<KitchenLineRef> rows,
        string? referenceNo, CancellationToken ct = default);
    /// <summary>Các lệnh bếp vừa bị hủy / lỗi mà chắc chắn chưa in → trả món về «chưa báo bếp» (mỗi lệnh một lần).</summary>
    Task RevertUnprintedKitchenAsync(IReadOnlyCollection<Guid> jobIds, CancellationToken ct = default);
    /// <summary>Máy «nhận mọi món» (phiếu tổng) đang bật, không phải máy tem — máy nội bộ đổi sang bản dùng chung.</summary>
    Task<IReadOnlyList<Guid>> KitchenCopyAllPrinterIdsAsync(Guid storeId, CancellationToken ct = default, Guid? branchId = null);
    /// <summary>
    /// Ghi lại một lần trình duyệt đã in thẳng qua Agent Windows cùng máy (không qua hàng đợi): lệnh
    /// Completed, không payload — để «Hàng đợi in», lịch sử, đếm lần in vẫn đủ. Cùng clientRequestId → lệnh cũ.
    /// </summary>
    Task<PosPrintJob> RecordLocalPrintAsync(LocalPrintRecord record, CancellationToken ct = default);
}

public record LocalPrintRecord(
    Guid StoreId,
    Guid PrinterId,
    Guid? AgentId,
    PosPrintDocumentType DocumentType,
    PosPrintPayloadFormat PayloadFormat,
    int Copies,
    string? ReferenceNo,
    Guid? ReferenceId,
    string? RequestedByUserId,
    string? RequestedByName,
    string? ClientRequestId,
    /// <summary>Chi nhánh người in — ghi vào lệnh để lọc hàng đợi in theo chi nhánh.</summary>
    Guid? BranchId = null);

/// <summary>Một dòng món (và số lượng) mà phiếu bếp server tự gửi đã đánh dấu «đã báo bếp».</summary>
/// <param name="Key">Nhóm món (SP + biến thể + topping + ghi chú). Lưu nháp xóa-tạo lại dòng với id mới →
/// tìm theo id không thấy thì tìm theo nhóm món.</param>
public record KitchenLineRef(Guid LineId, decimal Qty, string? Key = null)
{
    public static KitchenLineRef Of(PosSaleOrderLine line, decimal qty) =>
        new(line.Id, qty, Controllers.PosSalesController.KitchenMergeKey(line));
}

public record EnqueuePrintJobRequest(
    Guid StoreId,
    PosPrintDocumentType DocumentType,
    PosPrintPayloadFormat PayloadFormat,
    string Payload,
    int Copies,
    string? ReferenceNo,
    Guid? ReferenceId,
    string? RequestedByUserId,
    string? RequestedByName,
    Guid? PrinterIdOverride = null,
    /// <summary>Mã chống trùng của máy gửi (gửi lại do lỗi mạng → trả đúng job cũ, kể cả đã in xong).</summary>
    string? ClientRequestId = null,
    /// <summary>
    /// In lại phiếu treo: mã tham chiếu GỐC của lần gửi đầu. Lần đầu thật ra đã tới server và in xong
    /// (máy gửi mất mạng nên không biết) → trả lệnh đó, không in phiếu thứ hai.
    /// </summary>
    string? RetryOfReference = null,
    /// <summary>Phiếu bếp server tự gửi: dòng món đã đánh dấu «đã báo bếp» (PosPrintDispatchService.SerializeKitchenLines).</summary>
    string? KitchenLinesJson = null,
    /// <summary>Chi nhánh của đơn / người gửi — chọn máy theo chi nhánh khi không chỉ định máy, ghi vào lệnh để lọc hàng đợi.</summary>
    Guid? BranchId = null);

public class PosPrintDispatchService(
    ZKTecoDbContext db,
    IHubContext<AttendanceHub> hubContext,
    ILogger<PosPrintDispatchService> logger,
    IHttpContextAccessor? http = null) : IPosPrintDispatchService
{
    static readonly TimeSpan JobTtl = TimeSpan.FromHours(24);
    static readonly TimeSpan AgentOfflineThreshold = TimeSpan.FromSeconds(90);
    /// <summary>Claimed quá lâu chưa MarkPrinting → Queued lại.</summary>
    static readonly TimeSpan StuckClaimReclaimAfter = TimeSpan.FromSeconds(90);
    /// <summary>Printing quá lâu (Sunmi có thể &gt;40s) → Queued lại.</summary>
    static readonly TimeSpan StuckPrintingReclaimAfter = TimeSpan.FromSeconds(180);
    /// <summary>Reclaim quá số lần này → hủy (tránh in đôi). Trước = 2 dễ hủy sớm
    /// khi A7 claim+release outbound rồi A6 claim (AttemptCount=2).</summary>
    const int MaxPrintAttemptsBeforeCancel = 5;
    /// <summary>Agent vừa nhả job không được nhận lại job đó trong khoảng này.</summary>
    static readonly TimeSpan ReleaseCooldown = TimeSpan.FromSeconds(60);
    /// <summary>
    /// Job Queued quá lâu (Agent tắt/offline) → hủy thay vì để dồn hàng đợi.
    /// Trước là 20 phút — Agent tắt máy nửa buổi rồi mở lại sẽ in ồ ạt cả loạt
    /// hóa đơn/phiếu bếp cũ trong 1 lần, trông như "in linh tinh khi bật máy".
    /// 5 phút vẫn đủ chịu được mất kết nối mạng ngắn, nhưng chặn được dồn lô lớn.
    /// </summary>
    static readonly TimeSpan StaleQueuedCancelAfter = TimeSpan.FromMinutes(5);

    public async Task EnsureDefaultRoutesAsync(Guid storeId, CancellationToken ct = default)
    {
        // Bản «In hộ» (SharedFromPrinterId) tự quản vai trò theo ô người dùng chọn — không làm máy mặc định
        // (fallback cho mọi loại chưa có route) và không bị tự gán đủ loại chứng từ.
        var printers = await db.PosStorePrinters
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive && !p.IsDeviceLocal
                && p.SharedFromPrinterId == null)
            .OrderByDescending(p => p.IsDefault)
            .ThenBy(p => p.SortOrder)
            .ToListAsync(ct);

        if (printers.Count == 0) return;

        var defaultPrinter = printers.FirstOrDefault(p => p.IsDefault) ?? printers[0];
        if (!printers.Any(p => p.IsDefault))
        {
            var now = DateTime.UtcNow;
            await db.PosStorePrinters
                .Where(p => p.Id == defaultPrinter.Id)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.IsDefault, true)
                    .SetProperty(p => p.UpdatedAt, now), ct);
            defaultPrinter.IsDefault = true;
        }

        if (printers.Count == 1)
        {
            // Chỉ cài vai trò mặc định cho máy chưa có vai trò nào (máy mới / vừa khôi phục).
            // Trước: chạy mỗi lần gọi và hồi sinh vai trò người dùng đã bỏ tick → bỏ không được.
            var hasLiveRoute = await db.PosPrinterDocumentRoutes.AsNoTracking()
                .AnyAsync(r => r.StoreId == storeId && r.PrinterId == defaultPrinter.Id
                               && r.Deleted == null && r.IsActive, ct);
            if (!hasLiveRoute)
            {
                // Chỉ chứng từ hợp loại máy: máy nhiệt K80 không nhận vai trò tem (trước nhận cả
                // KitchenLabel/BarcodeLabel → app coi là máy tem, gán món báo bếp rơi vào lane tem).
                var label = PosPrinterKind.IsLabelHardware(defaultPrinter);
                foreach (PosPrintDocumentType dt in Enum.GetValues<PosPrintDocumentType>())
                {
                    if (PosPrinterKind.IsLabelDocument(dt) != label) continue;
                    await UpsertRouteAsync(storeId, defaultPrinter.Id, dt, ct);
                }
            }
        }

        // Hệ thống tự cài vai trò khi app đọc danh sách máy in (mỗi lần mở app), không phải người dùng thao tác:
        // không ghi vào Lịch sử thao tác, nơi từng hiện «Thêm Định tuyến máy in» sau mỗi lần mở app.
        var audit = http?.HttpContext?.RequestServices.GetService<ActivityAuditCollector>();
        var wasSuspended = audit?.Suspended ?? false;
        if (audit != null) audit.Suspended = true;
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateException ex) when (ex.InnerException?.Message.Contains("IX_PosPrinterDocumentRoutes", StringComparison.Ordinal) == true)
        {
            // App gọi danh sách máy in và danh sách vai trò cùng lúc: yêu cầu kia đã cài trước, không phải lỗi.
            logger.LogDebug("EnsureDefaultRoutes: vai trò đã được cài bởi yêu cầu khác (store {StoreId})", storeId);
            foreach (var entry in db.ChangeTracker.Entries<PosPrinterDocumentRoute>().Where(e => e.State == EntityState.Added).ToList())
                entry.State = EntityState.Detached;
        }
        finally
        {
            if (audit != null) audit.Suspended = wasSuspended;
        }
    }

    public async Task<IReadOnlyList<Guid>> KitchenCopyAllPrinterIdsAsync(Guid storeId, CancellationToken ct = default,
        Guid? branchId = null)
    {
        var printers = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive && p.KitchenCopyAll
                && (branchId == null || p.BranchId == null || p.BranchId == branchId))
            .OrderBy(p => p.SortOrder).ThenBy(p => p.Name)
            .ToListAsync(ct);
        var ids = new List<Guid>();
        foreach (var p in printers)
        {
            if (PosPrinterKind.IsLabelHardware(p)) continue;
            var twin = await ResolveCloudAgentTwinAsync(p, ct);
            if (!ids.Contains(twin.Id)) ids.Add(twin.Id);
        }
        return ids;
    }

    /// <summary>
    /// Phiếu tổng (như app): mỗi máy «nhận mọi món» nhận thêm bản sao các món của lần gửi này chưa có trong phiếu
    /// của chính máy đó (máy đã gán món / máy mặc định thì không in trùng). Trả về các cặp (máy, dòng) chỉ là bản
    /// sao — không ghi vào KitchenLinesJson: bản sao in lỗi không được trả món về «chưa báo bếp».
    /// </summary>
    public static HashSet<(Guid PrinterId, Guid LineId)> AddKitchenCopies<T>(
        Dictionary<Guid, List<T>> groups, IReadOnlyList<T> covered, Func<T, Guid> lineId,
        IEnumerable<Guid> copyPrinterIds)
    {
        var copies = new HashSet<(Guid, Guid)>();
        if (covered.Count == 0) return copies;
        foreach (var pid in copyPrinterIds)
        {
            groups.TryGetValue(pid, out var list);
            var have = (list ?? []).Select(lineId).ToHashSet();
            var extra = covered.Where(r => have.Add(lineId(r))).ToList();
            if (extra.Count == 0) continue;
            if (list == null) groups[pid] = list = [];
            list.AddRange(extra);
            foreach (var r in extra) copies.Add((pid, lineId(r)));
        }
        return copies;
    }

    public async Task<PosStorePrinter?> ResolvePrinterAsync(Guid storeId, PosPrintDocumentType documentType, CancellationToken ct = default)
    {
        var list = await ResolvePrintersAsync(storeId, documentType, ct);
        return list.FirstOrDefault();
    }

    public Task<IReadOnlyList<PosStorePrinter>> ResolvePrintersAsync(
        Guid storeId, PosPrintDocumentType documentType, CancellationToken ct = default) =>
        ResolvePrintersForBranchAsync(storeId, documentType, null, ct);

    async Task<PosStorePrinter?> ResolvePrinterForBranchAsync(
        Guid storeId, PosPrintDocumentType documentType, Guid? branchId, CancellationToken ct) =>
        (await ResolvePrintersForBranchAsync(storeId, documentType, branchId, ct)).FirstOrDefault();

    public async Task<Func<Guid?, Guid?>> BranchPrinterMapperAsync(Guid storeId, Guid? branchId, CancellationToken ct = default)
    {
        if (branchId == null) return id => id;
        var printers = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive)
            .Select(p => new { p.Id, p.BranchId, p.SlotCode, p.Name, p.SortOrder })
            .ToListAsync(ct);
        if (printers.All(p => p.BranchId == null)) return id => id;
        var byId = printers.ToDictionary(p => p.Id, p => new { p.BranchId, Code = PosPrinterSlots.CodeOf(p.SlotCode, p.Name) });
        // Cùng mã ở chi nhánh này: máy riêng chi nhánh trước, máy dùng chung sau.
        var slotHere = printers
            .Where(p => p.BranchId == branchId || p.BranchId == null)
            .Select(p => new { p.Id, p.BranchId, p.SortOrder, Code = PosPrinterSlots.CodeOf(p.SlotCode, p.Name) })
            .Where(p => p.Code != null)
            .GroupBy(p => p.Code!, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.OrderBy(p => p.BranchId == null ? 1 : 0).ThenBy(p => p.SortOrder).First().Id,
                StringComparer.OrdinalIgnoreCase);
        return id =>
        {
            if (id is not Guid pid || !byId.TryGetValue(pid, out var p)) return id;
            if (p.BranchId == null || p.BranchId == branchId) return pid;
            return p.Code != null && slotHere.TryGetValue(p.Code, out var same) ? same : null;
        };
    }

    public async Task<IReadOnlyList<PosStorePrinter>> ResolvePrintersForBranchAsync(
        Guid storeId, PosPrintDocumentType documentType, Guid? branchId, CancellationToken ct = default)
    {
        await EnsureDefaultRoutesAsync(storeId, ct);

        var routed = await db.PosPrinterDocumentRoutes.AsNoTracking()
            .Include(r => r.Printer)
            .Where(r => r.StoreId == storeId && r.DocumentType == documentType
                && r.Deleted == null && r.IsActive && r.Printer != null
                && r.Printer.Deleted == null && r.Printer.IsActive)
            // Ưu tiên máy cloud/Agent — device-local không được Agent claim.
            .OrderBy(r => r.Printer!.IsDeviceLocal)
            .ThenBy(r => r.CreatedAt)
            .Select(r => new { Printer = r.Printer!, r.CreatedAt })
            .ToListAsync(ct);
        // Đơn chi nhánh B: bỏ máy chỉ thuộc chi nhánh khác (trước đây phiếu bếp QR chi nhánh B ra máy bếp chi nhánh A).
        if (branchId != null)
            routed = routed.Where(r => r.Printer.BranchId == null || r.Printer.BranchId == branchId).ToList();

        if (routed.Count > 0)
        {
            var remapped = new List<(PosStorePrinter Printer, DateTime RouteAt)>();
            var seen = new HashSet<Guid>();
            foreach (var r in routed)
            {
                var twin = await ResolveCloudAgentTwinAsync(r.Printer, ct);
                if (seen.Add(twin.Id)) remapped.Add((twin, r.CreatedAt));
            }
            // Phiếu bếp / hủy bếp: quy tắc «máy bếp mặc định» dùng chung với trạm KDS nhận món chưa gán
            // (PosKitchenDefaultPrinter) — máy đang lỗi / mất kết nối xếp cuối, rồi USB > LAN > BT > Sunmi …
            // Trước: đơn QR in Sunmi (máy tạo trước) còn thu ngân gửi món chưa gán lại in máy LAN.
            if (documentType is PosPrintDocumentType.KitchenSlip or PosPrintDocumentType.KitchenVoid)
                remapped = PosKitchenDefaultPrinter.Order(remapped, x => new PosKitchenDefaultPrinter.Candidate(
                    x.Printer.Id, x.Printer.ConnectionType, x.Printer.IsDeviceLocal, x.Printer.IsDefault,
                    x.Printer.HealthStatus, x.RouteAt, x.Printer.SortOrder), considerHealth: true);
            // Máy riêng của chi nhánh đứng trước máy dùng chung (sắp xếp ổn định — giữ thứ tự trên trong từng nhóm).
            if (branchId != null)
                remapped = remapped.OrderBy(x => x.Printer.BranchId == branchId ? 0 : 1).ToList();
            return remapped.Select(x => x.Printer).ToList();
        }

        // Hóa đơn / tạm tính: không fallback máy mặc định (thường là máy bếp).
        if (IsInvoiceFamily(documentType))
            return [];

        var fallback = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive && p.IsDefault
                && (branchId == null || p.BranchId == null || p.BranchId == branchId))
            .OrderBy(p => p.BranchId == branchId ? 0 : 1)
            .FirstOrDefaultAsync(ct);

        return fallback != null ? [fallback] : [];
    }

    static bool IsInvoiceFamily(PosPrintDocumentType dt) =>
        dt is PosPrintDocumentType.SaleInvoice
            or PosPrintDocumentType.SaleOrder
            or PosPrintDocumentType.SaleReturn
            or PosPrintDocumentType.Delivery;

    static bool IsLabel(PosPrintDocumentType dt) =>
        dt is PosPrintDocumentType.KitchenLabel
            or PosPrintDocumentType.BarcodeLabel
            or PosPrintDocumentType.ShippingLabel
            or PosPrintDocumentType.ScaleLabel
            or PosPrintDocumentType.SpecLabel;

    /// <summary>
    /// Máy device-local (sync từ A6) không nằm trong AssignedPrinterIds của Agent.
    /// Đổi sang bản cloud cùng cổng (USB/LAN/BT/Sunmi) để A7/web gửi job Agent nhận được.
    /// </summary>
    async Task<PosStorePrinter> ResolveCloudAgentTwinAsync(
        PosStorePrinter printer, CancellationToken ct = default)
    {
        if (!printer.IsDeviceLocal) return printer;

        var candidates = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == printer.StoreId
                && p.Deleted == null
                && p.IsActive
                && !p.IsDeviceLocal
                && p.ConnectionType == printer.ConnectionType)
            .OrderByDescending(p => p.RequiresAgent)
            .ThenBy(p => p.SortOrder)
            .ToListAsync(ct);

        // Bản «In hộ» tạo từ chính máy nội bộ này (SharedFromPrinterId) — liên kết tường minh, ưu tiên trước
        // mọi cách đoán theo cổng / tên bên dưới.
        PosStorePrinter? twin = candidates.FirstOrDefault(p => p.SharedFromPrinterId == printer.Id);
        if (twin != null)
        {
            logger.LogInformation(
                "Remap device-local printer {LocalId} → shared cloud {CloudId} ({Name})",
                printer.Id, twin.Id, twin.Name);
            return twin;
        }
        switch (printer.ConnectionType)
        {
            case PosPrinterConnectionType.Usb:
                var usb = NormPortKey(printer.UsbDeviceName);
                if (usb.Length > 0)
                {
                    twin = candidates.FirstOrDefault(p =>
                        NormPortKey(p.UsbDeviceName) == usb
                        || NormPortKey(p.UsbDeviceName).StartsWith(usb)
                        || usb.StartsWith(NormPortKey(p.UsbDeviceName)));
                }
                // Fallback: cùng tên (bỏ prefix nội bộ) khi USB id lệch path.
                twin ??= candidates.FirstOrDefault(p =>
                    string.Equals(StripLocalPrefix(p.Name), StripLocalPrefix(printer.Name),
                        StringComparison.OrdinalIgnoreCase));
                break;
            case PosPrinterConnectionType.Lan:
                var host = (printer.LanHost ?? "").Trim().ToLowerInvariant();
                if (host.Length > 0)
                    twin = candidates.FirstOrDefault(p =>
                        string.Equals((p.LanHost ?? "").Trim(), host, StringComparison.OrdinalIgnoreCase));
                twin ??= candidates.FirstOrDefault(p =>
                    string.Equals(StripLocalPrefix(p.Name), StripLocalPrefix(printer.Name),
                        StringComparison.OrdinalIgnoreCase));
                break;
            case PosPrinterConnectionType.Bluetooth:
                var bt = (printer.BluetoothAddress ?? "").Trim().ToLowerInvariant();
                if (bt.Length > 0)
                    twin = candidates.FirstOrDefault(p =>
                        string.Equals((p.BluetoothAddress ?? "").Trim(), bt,
                            StringComparison.OrdinalIgnoreCase));
                break;
            case PosPrinterConnectionType.Sunmi:
            case PosPrinterConnectionType.Imin:
                // Máy in tích hợp: bản cloud của CHÍNH thiết bị đó. Bản cloud cũ chưa ghi thiết bị chỉ dùng khi
                // cửa hàng có đúng một bản như vậy (một máy POS) — không in phiếu sang máy POS khác.
                var owner = (printer.OwnerDeviceId ?? "").Trim();
                twin = owner.Length == 0
                    ? null
                    : candidates.FirstOrDefault(p =>
                        string.Equals((p.OwnerDeviceId ?? "").Trim(), owner, StringComparison.OrdinalIgnoreCase));
                if (twin == null && candidates.Count == 1 && string.IsNullOrWhiteSpace(candidates[0].OwnerDeviceId))
                    twin = candidates[0];
                break;
        }

        if (twin == null)
        {
            logger.LogWarning(
                "No cloud Agent twin for device-local printer {PrinterId} ({Name}/{Conn}) store {StoreId}",
                printer.Id, printer.Name, printer.ConnectionType, printer.StoreId);
            return printer;
        }

        logger.LogInformation(
            "Remap device-local printer {LocalId} → cloud Agent {CloudId} ({Name})",
            printer.Id, twin.Id, twin.Name);
        return twin;
    }

    static string NormPortKey(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        var t = raw.Trim();
        var pipe = t.IndexOf('|');
        if (pipe > 0) t = t[..pipe];
        return t.ToLowerInvariant();
    }

    /// <summary>
    /// Khóa nhận dạng «cùng một máy in vật lý»: VID:PID:serial cho USB (bỏ
    /// /dev/bus/usb/… vì đổi mỗi lần cắm lại), host:port cho LAN, MAC cho BT.
    /// Không có cổng thì rơi về tên đã bỏ prefix nội bộ.
    /// </summary>
    static string PhysicalPrinterKey(PosStorePrinter p)
    {
        var port = p.ConnectionType switch
        {
            PosPrinterConnectionType.Usb => NormPortKey(p.UsbDeviceName),
            PosPrinterConnectionType.Lan =>
                $"{(p.LanHost ?? "").Trim().ToLowerInvariant()}:{p.LanPort}",
            PosPrinterConnectionType.Bluetooth =>
                (p.BluetoothAddress ?? "").Trim().ToLowerInvariant(),
            _ => "",
        };
        if (p.ConnectionType == PosPrinterConnectionType.Lan &&
            port.StartsWith(':')) port = "";
        if (port.Length > 0) return $"{p.ConnectionType}|{port}";
        return $"{p.ConnectionType}|name:{StripLocalPrefix(p.Name).ToLowerInvariant()}";
    }

    /// <summary>
    /// Cùng một máy in vật lý thường có nhiều bản ghi cloud (cắm lại USB đổi
    /// /dev/bus/usb/… → app tạo chip mới). Agent chỉ claim theo đúng PrinterId
    /// đã chọn, nên job gửi vào bản ghi «anh em» sẽ nằm Queued tới khi hết hạn:
    /// người dùng thấy «gán máy in rồi mà không in, chỉ máy WiFi ra phiếu».
    /// Trước khi tạo job: nếu máy đích không Agent nào online phục vụ mà có bản
    /// ghi cùng cổng đang được phục vụ thì chuyển job sang bản ghi đó.
    /// </summary>
    async Task<PosStorePrinter> RedirectToLiveAgentTwinAsync(
        PosStorePrinter printer, CancellationToken ct = default)
    {
        if (printer.IsDeviceLocal) return printer;

        var staleBefore = DateTime.UtcNow.Subtract(AgentOfflineThreshold);
        var agentJsons = await db.PosPrintAgents.AsNoTracking()
            .Where(a => a.StoreId == printer.StoreId && a.Deleted == null
                && a.IsOnline && a.LastHeartbeatAt != null
                && a.LastHeartbeatAt >= staleBefore)
            .Select(a => a.AssignedPrinterIdsJson)
            .ToListAsync(ct);
        if (agentJsons.Count == 0) return printer;

        var served = new HashSet<Guid>();
        foreach (var json in agentJsons)
        {
            foreach (var id in ParsePrinterIds(json)) served.Add(id);
        }
        if (served.Count == 0 || served.Contains(printer.Id)) return printer;

        var key = PhysicalPrinterKey(printer);
        var twins = await db.PosStorePrinters.AsNoTracking()
            .Where(p => p.StoreId == printer.StoreId && p.Deleted == null
                && p.IsActive && !p.IsDeviceLocal && p.Id != printer.Id
                && p.ConnectionType == printer.ConnectionType
                && served.Contains(p.Id))
            .ToListAsync(ct);

        var twin = twins.FirstOrDefault(p => PhysicalPrinterKey(p) == key)
            ?? twins.FirstOrDefault(p => string.Equals(
                StripLocalPrefix(p.Name), StripLocalPrefix(printer.Name),
                StringComparison.OrdinalIgnoreCase));
        if (twin == null) return printer;

        logger.LogWarning(
            "Printer {PrinterId} ({Name}) has no online Agent — redirect job to twin {TwinId} store {StoreId}",
            printer.Id, printer.Name, twin.Id, printer.StoreId);
        return twin;
    }

    static readonly TimeSpan OrphanAgentWindow = TimeSpan.FromDays(14);

    /// <summary>Agent báo offline: nhịp tim lùi lại bằng chừng này — quá mọi ngưỡng «còn sống», trong <see cref="OrphanAgentWindow"/>.</summary>
    internal static readonly TimeSpan OfflineHeartbeatBackdate = TimeSpan.FromHours(1);

    static bool IsPagePayload(PosPrintPayloadFormat format) =>
        format is PosPrintPayloadFormat.PdfBase64 or PosPrintPayloadFormat.HtmlUtf8;

    /// <summary>Máy in được Agent (còn hoạt động trong <see cref="OrphanAgentWindow"/>) nhận phục vụ.</summary>
    async Task<HashSet<Guid>> ServedPrinterIdsAsync(Guid storeId, CancellationToken ct)
    {
        var since = DateTime.UtcNow.Subtract(OrphanAgentWindow);
        var agentJsons = await db.PosPrintAgents.AsNoTracking()
            .Where(a => a.StoreId == storeId && a.Deleted == null
                && a.LastHeartbeatAt != null && a.LastHeartbeatAt >= since)
            .Select(a => a.AssignedPrinterIdsJson)
            .ToListAsync(ct);
        var served = new HashSet<Guid>();
        foreach (var json in agentJsons)
            foreach (var id in ParsePrinterIds(json)) served.Add(id);
        return served;
    }

    async Task<PosStorePrinter> RedirectOrphanPrinterAsync(
        PosStorePrinter printer, PosPrintDocumentType documentType, CancellationToken ct, Guid? branchId = null)
    {
        var served = await ServedPrinterIdsAsync(printer.StoreId, ct);
        // Chưa có Agent nào (cửa hàng chỉ in nội bộ / web) → giữ nguyên như trước.
        if (served.Count == 0 || served.Contains(printer.Id)) return printer;

        var alt = (await ResolvePrintersForBranchAsync(printer.StoreId, documentType, branchId ?? printer.BranchId, ct))
            .FirstOrDefault(p => served.Contains(p.Id));
        if (alt == null) return printer;
        logger.LogWarning(
            "Printer {PrinterId} ({Name}) not served by any Agent — job {Doc} → {AltId} ({AltName}) store {StoreId}",
            printer.Id, printer.Name, documentType, alt.Id, alt.Name, printer.StoreId);
        return alt;
    }

    static string StripLocalPrefix(string? name)
    {
        var n = (name ?? "").Trim();
        if (n.StartsWith("[Nội bộ]", StringComparison.OrdinalIgnoreCase))
            n = n["[Nội bộ]".Length..].Trim();
        return n;
    }

    /// <summary>
    /// ReferenceNo là varchar(64). Client bếp/kho ghép order + id máy + id món nên
    /// dễ vượt 64 → insert lỗi 22001 → app không tạo được job, phiếu treo hàng chờ.
    /// Rút gọn ổn định (đầu chuỗi + hash) để dedup theo ReferenceNo vẫn đúng.
    /// </summary>
    internal static string? FitReferenceNo(string? referenceNo, int maxLen = 64)
    {
        var value = referenceNo?.Trim();
        if (string.IsNullOrEmpty(value) || value.Length <= maxLen) return value;

        var hash = 0x811c9dc5u;
        foreach (var c in value)
        {
            hash = (hash ^ c) * 0x01000193u;
        }
        var suffix = hash.ToString("x8");
        return string.Concat(value.AsSpan(0, maxLen - suffix.Length - 1), "~", suffix);
    }

    public async Task<PosPrintJob> EnqueueJobAsync(EnqueuePrintJobRequest request, CancellationToken ct = default)
    {
        request = request with { ReferenceNo = FitReferenceNo(request.ReferenceNo) };

        // Gửi lại cùng mã (mạng lỗi lúc trả kết quả) → đúng job cũ, dù đã in xong.
        // «In lại» chủ động luôn dùng mã mới nên vẫn ra bản mới.
        var clientRequestId = PosIdempotency.Normalize(request.ClientRequestId);
        if (clientRequestId != null
            && await FindJobByClientRequestAsync(request.StoreId, clientRequestId, ct) is { } sameRequest)
        {
            logger.LogInformation("Print job idempotent hit — reuse {JobId} key={Key}", sameRequest.Id, clientRequestId);
            return sameRequest;
        }

        var printer = request.PrinterIdOverride.HasValue
            ? await db.PosStorePrinters.FirstOrDefaultAsync(p =>
                p.Id == request.PrinterIdOverride && p.StoreId == request.StoreId && p.Deleted == null, ct)
            : await ResolvePrinterForBranchAsync(request.StoreId, request.DocumentType, request.BranchId, ct);

        // Máy đã xóa — món / app còn giữ id cũ → máy mặc định của loại phiếu (như máy đã tắt bên dưới).
        // Trước đây báo «Chưa cấu hình máy in» và phiếu bếp không in.
        if (printer == null && request.PrinterIdOverride.HasValue)
        {
            printer = await ResolvePrinterForBranchAsync(request.StoreId, request.DocumentType, request.BranchId, ct);
            if (printer != null)
                logger.LogWarning("Print job to deleted printer {PrinterId} → default {FallbackId} store {StoreId}",
                    request.PrinterIdOverride, printer.Id, request.StoreId);
        }

        if (printer == null)
            throw new InvalidOperationException("Chưa cấu hình máy in cho loại chứng từ này");

        // Máy đã tắt (dọn máy cũ / tắt tay) — món / app còn gán id cũ → máy mặc định của loại phiếu.
        if (!printer.IsActive
            && await ResolvePrinterForBranchAsync(request.StoreId, request.DocumentType, request.BranchId, ct) is { } activeFallback)
        {
            logger.LogWarning("Print job to inactive printer {PrinterId} ({Name}) → default {FallbackId} store {StoreId}",
                printer.Id, printer.Name, activeFallback.Id, request.StoreId);
            printer = activeFallback;
        }

        printer = await ResolveCloudAgentTwinAsync(printer, ct);
        if (IsPagePayload(request.PayloadFormat))
        {
            // Chứng từ khổ trang (PDF A4/A5): chỉ Agent Windows của đúng máy văn phòng in được —
            // không đổi sang máy nhiệt (trước đây PDF bị đẩy sang máy bếp K58 rồi báo lỗi định dạng).
            var served = await ServedPrinterIdsAsync(printer.StoreId, ct);
            if (!served.Contains(printer.Id))
                throw new InvalidOperationException(
                    $"Máy in «{StripLocalPrefix(printer.Name)}» chưa gắn SBOX Print Agent — mở Print Agent trên máy tính nối máy in và thêm máy này.");
        }
        else
        {
            // Hóa đơn / tạm tính: đúng máy đã cài. Máy offline → job treo, không đổi máy.
            if (!IsInvoiceFamily(request.DocumentType))
                printer = await RedirectToLiveAgentTwinAsync(printer, ct);

            // Hóa đơn / tạm tính gửi ĐÍCH DANH một máy: app đã gửi riêng từng máy có vai trò Hóa đơn, nên đổi
            // máy không Agent sang «máy hóa đơn đầu tiên» là in đôi ở máy kia (tạm tính T1 từng bị đẩy sang
            // chính Sunmi của T1). Báo lỗi rõ thay vì đổi máy.
            if (IsInvoiceFamily(request.DocumentType) && request.PrinterIdOverride.HasValue)
            {
                var served = await ServedPrinterIdsAsync(printer.StoreId, ct);
                if (served.Count > 0 && !served.Contains(printer.Id))
                    throw new InvalidOperationException(
                        $"Máy in «{StripLocalPrefix(printer.Name)}» không có máy bán hàng nào nhận lệnh in (Print Agent) — " +
                        "bỏ vai trò Hóa đơn của máy này hoặc bật Print Agent trên máy nối máy in.");
            }
            else
            {
                // Máy không thuộc Agent nào (kể cả Agent đang tắt) → không bao giờ có ai nhận, treo «Chờ in» mãi.
                // Đổi sang máy mặc định có Agent. Máy của Agent đang offline tạm thời thì GIỮ — không in nhầm quầy.
                printer = await RedirectOrphanPrinterAsync(printer, request.DocumentType, ct, request.BranchId);
            }
        }

        var tracked = await db.PosStorePrinters.FirstAsync(p => p.Id == printer.Id, ct);

        if (!string.IsNullOrWhiteSpace(request.RetryOfReference)
            && await FindPrintedOrActiveByReferenceAsync(
                request.StoreId, tracked.Id, request.RetryOfReference, ct) is { } already)
        {
            logger.LogInformation(
                "Print retry skipped — original {JobId} ({Status}) ref={Ref}", already.Id, already.Status,
                request.RetryOfReference);
            return already;
        }

        // Chặn in trùng khi job còn đang chạy (Queued/Claimed/Printing).
        // KHÔNG dedup Completed — nếu không, «In lại» trong 10 phút báo thành công
        // nhưng không ra giấy (sót bill khi khách xin thêm bản).
        var since = DateTime.UtcNow.AddMinutes(-10);
        PosPrintJob? duplicate = null;
        // Theo đơn (ReferenceId) chỉ cho hóa đơn / tạm tính (in lại cùng một bill). Phiếu bếp / tem / kho
        // là phần THÊM của cùng đơn: QR bàn gọi 2 lần liền → lần 2 bị coi là trùng, mất phiếu bếp
        // (test 20 đơn QR / 4 bàn: chỉ ra 5 phiếu). Các loại đó chỉ chặn khi nội dung giống hệt (hash).
        if (IsInvoiceFamily(request.DocumentType)
            && request.ReferenceId is { } refId && refId != Guid.Empty)
        {
            duplicate = await db.PosPrintJobs.AsNoTracking()
                .Where(j => j.StoreId == request.StoreId
                    && j.PrinterId == tracked.Id
                    && j.Deleted == null
                    && j.CreatedAt >= since
                    && j.ReferenceId == refId
                    && j.DocumentType == request.DocumentType
                    && (j.Status == PosPrintJobStatus.Queued
                        || j.Status == PosPrintJobStatus.Claimed
                        || j.Status == PosPrintJobStatus.Printing))
                .OrderByDescending(j => j.CreatedAt)
                .FirstOrDefaultAsync(ct);
        }
        var payloadHash = HashPayload(request.Payload);
        // Cùng đơn nhưng NỘI DUNG khác (in tạm tính → gọi thêm món / thanh toán → in hóa đơn): trước đây trả lệnh cũ
        // → ra giấy tổng tiền cũ, hóa đơn mới không bao giờ in mà app vẫn báo «đã gửi».
        if (duplicate != null && duplicate.PayloadHash != payloadHash)
            duplicate = await ReplaceQueuedInvoiceContentAsync(duplicate, request, payloadHash, ct);
        // Tem: mỗi tem của đơn là một lệnh, mã tham chiếu là số hóa đơn (app mới thêm «· 2/5»). Chỉ là một tem gửi lặp khi
        // trùng cả nội dung lẫn mã. Trước đây chặn theo mã: tem 1 chưa in xong thì tem 2 của đơn bị bỏ, quầy thiếu tem.
        var label = IsLabel(request.DocumentType);
        duplicate ??= await db.PosPrintJobs.AsNoTracking()
            .Where(j => j.StoreId == request.StoreId
                && j.PrinterId == tracked.Id
                && j.Deleted == null
                && j.CreatedAt >= since
                && j.PayloadFormat == request.PayloadFormat
                && j.PayloadHash == payloadHash
                && (!label || j.ReferenceNo == request.ReferenceNo)
                && (j.Status == PosPrintJobStatus.Queued
                    || j.Status == PosPrintJobStatus.Claimed
                    || j.Status == PosPrintJobStatus.Printing))
            .OrderByDescending(j => j.CreatedAt)
            .FirstOrDefaultAsync(ct);
        if (duplicate != null)
        {
            logger.LogInformation(
                "Print job dedup hit — reuse {JobId} (printer {PrinterId}, age {AgeSec:F0}s)",
                duplicate.Id, tracked.Id,
                (DateTime.UtcNow - duplicate.CreatedAt).TotalSeconds);
            var reused = await db.PosPrintJobs.FirstAsync(j => j.Id == duplicate.Id, ct);
            // Job cũ còn nằm hàng đợi nghĩa là không Agent nào nhận được tín hiệu
            // lần trước (mất mạng / vừa mở lại app). Không phát lại thì lệnh in
            // thứ hai bị nuốt, treo tới lúc hết hạn rồi im lặng mất phiếu.
            if (reused.Status == PosPrintJobStatus.Queued)
                await BroadcastJobAsync("PrintJobNew", reused, tracked, ct);
            return reused;
        }

        // Dedup theo ReferenceNo (bếp/kho gửi chuỗi ổn định, không phải Guid).
        if (!label && !string.IsNullOrWhiteSpace(request.ReferenceNo))
        {
            var refNo = request.ReferenceNo.Trim();
            duplicate = await db.PosPrintJobs.AsNoTracking()
                .Where(j => j.StoreId == request.StoreId
                    && j.PrinterId == tracked.Id
                    && j.Deleted == null
                    && j.CreatedAt >= since
                    && j.ReferenceNo == refNo
                    && j.DocumentType == request.DocumentType
                    && (j.Status == PosPrintJobStatus.Queued
                        || j.Status == PosPrintJobStatus.Claimed
                        || j.Status == PosPrintJobStatus.Printing))
                .OrderByDescending(j => j.CreatedAt)
                .FirstOrDefaultAsync(ct);
            if (duplicate != null && IsInvoiceFamily(request.DocumentType) && duplicate.PayloadHash != payloadHash)
                duplicate = await ReplaceQueuedInvoiceContentAsync(duplicate, request, payloadHash, ct);
            if (duplicate != null)
            {
                logger.LogInformation(
                    "Print job dedup by ReferenceNo — reuse {JobId} ref={Ref}",
                    duplicate.Id, refNo);
                return await db.PosPrintJobs.FirstAsync(j => j.Id == duplicate.Id, ct);
            }
        }

        var job = new PosPrintJob
        {
            Id = Guid.NewGuid(),
            StoreId = request.StoreId,
            PrinterId = tracked.Id,
            DocumentType = request.DocumentType,
            ReferenceNo = request.ReferenceNo,
            ReferenceId = request.ReferenceId,
            PayloadFormat = request.PayloadFormat,
            Payload = request.Payload,
            PayloadHash = payloadHash,
            Copies = Math.Clamp(request.Copies, 1, 10),
            Status = PosPrintJobStatus.Queued,
            RequestedByUserId = request.RequestedByUserId,
            RequestedByName = request.RequestedByName,
            ExpiresAt = DateTime.UtcNow.Add(JobTtl),
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
            CreatedBy = request.RequestedByUserId,
            ClientRequestId = clientRequestId,
            KitchenLinesJson = request.KitchenLinesJson,
            // Máy riêng chi nhánh → chi nhánh của máy; máy dùng chung → chi nhánh người gửi / đơn.
            BranchId = tracked.BranchId ?? request.BranchId,
        };

        db.PosPrintJobs.Add(job);
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateException ex) when (clientRequestId != null
            && PosIdempotency.IsUniqueViolation(ex, PosIdempotency.PrintJobIndex))
        {
            // Hai yêu cầu cùng mã đến cùng lúc — dùng job của yêu cầu kia.
            db.Entry(job).State = EntityState.Detached;
            var winner = await FindJobByClientRequestAsync(request.StoreId, clientRequestId, ct);
            if (winner != null) return winner;
            throw;
        }

        await BroadcastJobAsync("PrintJobNew", job, tracked, ct);
        logger.LogInformation("Print job {JobId} queued for printer {PrinterId} store {StoreId}",
            job.Id, tracked.Id, request.StoreId);

        return job;
    }

    /// <summary>
    /// Hóa đơn cùng đơn còn nằm chờ nhưng nội dung đã đổi: thay nội dung lệnh chờ (vẫn một tờ, đúng số mới).
    /// Lệnh đã có Agent nhận / đang in thì không đụng → trả null để tạo lệnh mới.
    /// </summary>
    async Task<PosPrintJob?> ReplaceQueuedInvoiceContentAsync(
        PosPrintJob duplicate, EnqueuePrintJobRequest request, string payloadHash, CancellationToken ct)
    {
        if (duplicate.Status != PosPrintJobStatus.Queued) return null;
        var now = DateTime.UtcNow;
        var copies = Math.Clamp(request.Copies, 1, 10);
        var rows = await db.PosPrintJobs
            .Where(j => j.Id == duplicate.Id && j.Status == PosPrintJobStatus.Queued)
            .ExecuteUpdateAsync(s => s
                .SetProperty(j => j.Payload, request.Payload)
                .SetProperty(j => j.PayloadHash, payloadHash)
                .SetProperty(j => j.PayloadFormat, request.PayloadFormat)
                .SetProperty(j => j.Copies, copies)
                .SetProperty(j => j.ExpiresAt, now.Add(JobTtl))
                .SetProperty(j => j.UpdatedAt, (DateTime?)now), ct);
        if (rows == 0) return null;
        logger.LogInformation("Print job {JobId} content replaced (same order, new payload)", duplicate.Id);
        return await db.PosPrintJobs.AsNoTracking().FirstAsync(j => j.Id == duplicate.Id, ct);
    }

    static readonly TimeSpan RetryOfReferenceWindow = TimeSpan.FromMinutes(30);

    /// <summary>Lần gửi gốc (cùng mã tham chiếu, cùng máy) đã in xong trong 30 phút hoặc đang chờ / in.</summary>
    async Task<PosPrintJob?> FindPrintedOrActiveByReferenceAsync(
        Guid storeId, Guid printerId, string reference, CancellationToken ct)
    {
        var refNo = FitReferenceNo(reference);
        var since = DateTime.UtcNow - RetryOfReferenceWindow;
        return await db.PosPrintJobs.AsNoTracking()
            .Where(j => j.StoreId == storeId && j.PrinterId == printerId && j.Deleted == null
                && j.ReferenceNo == refNo && j.CreatedAt >= since
                && (j.Status == PosPrintJobStatus.Completed
                    || j.Status == PosPrintJobStatus.Queued
                    || j.Status == PosPrintJobStatus.Claimed
                    || j.Status == PosPrintJobStatus.Printing))
            .OrderByDescending(j => j.CreatedAt)
            .FirstOrDefaultAsync(ct);
    }

    async Task<PosPrintJob?> FindJobByClientRequestAsync(Guid storeId, string clientRequestId, CancellationToken ct)
    {
        var existing = await db.PosPrintJobs
            .FirstOrDefaultAsync(j => j.StoreId == storeId
                && j.ClientRequestId == clientRequestId
                && j.Deleted == null, ct);
        if (existing == null) return null;
        // Gửi lại cùng mã mà lệnh cũ đã lỗi / bị hủy (chưa ra giấy) → xếp lại lệnh cũ để in.
        // Trước trả lệnh chết → máy gửi tưởng xong, phiếu không bao giờ in.
        // Chỉ xếp lại khi CHẮC CHẮN chưa in: người dùng tự hủy (USER_CANCELLED) mà máy gửi lại thì không được
        // sống lại; STUCK_PRINTING / PRINT_TIMEOUT có thể đã ra giấy → trả lệnh cũ, không in lần hai.
        if (IsSurelyUnprinted(existing.Status, existing.ErrorCode)
            && !string.IsNullOrEmpty(existing.Payload))
        {
            try
            {
                return await RetryJobAsync(storeId, existing.Id, null, "client-retry", ct) ?? existing;
            }
            catch (InvalidOperationException)
            {
                return existing;
            }
        }
        // Còn chờ: phát lại tín hiệu cho Agent (lần trước có thể không ai nhận được).
        if (existing.Status == PosPrintJobStatus.Queued)
        {
            var printer = await db.PosStorePrinters.AsNoTracking()
                .FirstOrDefaultAsync(p => p.Id == existing.PrinterId, ct);
            if (printer != null)
                await BroadcastJobAsync("PrintJobNew", existing, printer, ct);
        }
        return existing;
    }

    /// <summary>
    /// Server tự hủy job (kẹt / quá lượt / chờ quá lâu) — báo cho máy gửi để thu ngân
    /// thấy phiếu chưa in và in lại, thay vì mất phiếu im lặng.
    /// </summary>
    async Task BroadcastCancelledAsync(List<Guid> jobIds, CancellationToken ct)
    {
        if (jobIds.Count == 0) return;
        try
        {
            var jobs = await db.PosPrintJobs.AsNoTracking()
                .Where(j => jobIds.Contains(j.Id))
                .ToListAsync(ct);
            var printerIds = jobs.Select(j => j.PrinterId).Distinct().ToList();
            // Gồm cả máy in đã xóa (lệnh PRINTER_DELETED) — id lấy từ lệnh của chính cửa hàng.
            var printers = await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking()
                .Where(p => printerIds.Contains(p.Id))
                .ToDictionaryAsync(p => p.Id, ct);
            foreach (var j in jobs)
            {
                if (printers.TryGetValue(j.PrinterId, out var pr))
                    await BroadcastJobAsync("PrintJobStatusChanged", j, pr, ct);
            }
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Broadcast cancelled print jobs failed");
        }
    }

    public async Task<PosPrintJob?> ClaimNextJobAsync(Guid storeId, Guid agentId, CancellationToken ct = default,
        IReadOnlyCollection<Guid>? excludePrinterIds = null)
    {
        var agent = await db.PosPrintAgents
            .FirstOrDefaultAsync(a => a.Id == agentId && a.StoreId == storeId && a.Deleted == null, ct);
        if (agent == null) return null;

        var assignedIds = ParsePrinterIds(agent.AssignedPrinterIdsJson);
        if (assignedIds.Count == 0)
        {
            logger.LogWarning(
                "ClaimNext skipped — agent {AgentId} has empty AssignedPrinterIdsJson", agentId);
            return null;
        }

        var now = DateTime.UtcNow;
        await ReclaimStuckJobsAsync(storeId, now, ct);

        var exclude = excludePrinterIds is { Count: > 0 } ? excludePrinterIds.ToList() : [];
        var cooldownSince = now.Subtract(ReleaseCooldown);
        var candidates = await db.PosPrintJobs
            .Where(j => j.StoreId == storeId && j.Deleted == null
                && j.Status == PosPrintJobStatus.Queued
                && assignedIds.Contains(j.PrinterId)
                && !exclude.Contains(j.PrinterId)
                && j.ExpiresAt > now
                // Hết lượt thử: không nhận (lượt dọn sẽ hủy MAX_ATTEMPTS) — tránh chiếm chỗ 10 ứng viên đầu.
                && j.AttemptCount < MaxPrintAttemptsBeforeCancel
                // Job chính Agent này vừa nhả (không mở được cổng / máy gửi) → nhường Agent khác.
                && !(j.ReleasedByAgentId == agentId && j.ReleasedAt != null && j.ReleasedAt > cooldownSince))
            .OrderBy(j => j.CreatedAt)
            .Select(j => new { j.Id, j.PrinterId })
            .Take(10)
            .ToListAsync(ct);
        if (candidates.Count == 0) return null;

        var candidateId = Guid.Empty;
        foreach (var c in candidates)
        {
            if (await TryClaimSerializedAsync(c.Id, c.PrinterId, agentId, now, ct))
            {
                candidateId = c.Id;
                break;
            }
        }
        if (candidateId == Guid.Empty) return null;

        var job = await db.PosPrintJobs.FirstAsync(j => j.Id == candidateId, ct);

        // Không SaveChanges sau claim — lỗi DB (vd. cột ngắn) để job kẹt Claimed
        // rồi STUCK_NO_REQUEUE (tem hay dính).
        await db.PosStorePrinters
            .Where(p => p.Id == job.PrinterId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.HealthStatus, PosPrinterHealthStatus.Busy)
                .SetProperty(p => p.LastSeenAt, now)
                .SetProperty(p => p.UpdatedAt, now), ct);

        var printer = await db.PosStorePrinters.AsNoTracking()
            .FirstAsync(p => p.Id == job.PrinterId, ct);
        try
        {
            await BroadcastJobAsync("PrintJobStatusChanged", job, printer, ct);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Broadcast after claim failed for job {JobId}", job.Id);
        }
        return job;
    }

    /// <summary>Claim đúng 1 job (test cloud cùng máy / tránh lệch hàng đợi).</summary>
    public async Task<PosPrintJob?> ClaimJobByIdAsync(
        Guid storeId, Guid agentId, Guid jobId, CancellationToken ct = default)
    {
        var agent = await db.PosPrintAgents
            .FirstOrDefaultAsync(a => a.Id == agentId && a.StoreId == storeId && a.Deleted == null, ct);
        if (agent == null) return null;

        var assignedIds = ParsePrinterIds(agent.AssignedPrinterIdsJson);
        if (assignedIds.Count == 0)
        {
            logger.LogWarning(
                "ClaimById skipped — agent {AgentId} has empty AssignedPrinterIdsJson", agentId);
            return null;
        }

        var now = DateTime.UtcNow;
        await ReclaimStuckJobsAsync(storeId, now, ct);

        // Load lại sau reclaim — job kẹt có thể vừa về Queued.
        var job = await db.PosPrintJobs
            .FirstOrDefaultAsync(j => j.Id == jobId && j.StoreId == storeId && j.Deleted == null, ct);
        if (job == null) return null;

        // Đã claim bởi đúng agent này → trả lại để client in tiếp.
        if ((job.Status is PosPrintJobStatus.Claimed or PosPrintJobStatus.Printing)
            && job.AgentId == agentId)
        {
            return job;
        }

        // Job bị agent khác ôm rồi kẹt — reclaim xong mới claim lại.
        if (job.Status is PosPrintJobStatus.Claimed or PosPrintJobStatus.Printing)
            return null;

        if (job.Status != PosPrintJobStatus.Queued) return null;
        if (!assignedIds.Contains(job.PrinterId)) return null;
        if (job.ExpiresAt <= now) return null;

        // Qua cùng khóa theo máy in như ClaimNext: trước đây nhận thẳng → hai Agent cùng đẩy vào một máy LAN 9100
        // (phiếu lỗi / lẫn nhau) khi một Agent đang in lệnh khác trên máy đó.
        if (!await TryClaimSerializedAsync(jobId, job.PrinterId, agentId, now, ct)) return null;

        job = await db.PosPrintJobs.FirstAsync(j => j.Id == jobId, ct);
        await db.PosStorePrinters
            .Where(p => p.Id == job.PrinterId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.HealthStatus, PosPrinterHealthStatus.Busy)
                .SetProperty(p => p.LastSeenAt, now)
                .SetProperty(p => p.UpdatedAt, now), ct);

        var printer = await db.PosStorePrinters.AsNoTracking()
            .FirstAsync(p => p.Id == job.PrinterId, ct);
        try
        {
            await BroadcastJobAsync("PrintJobStatusChanged", job, printer, ct);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Broadcast after ClaimById failed for job {JobId}", job.Id);
        }
        return job;
    }

    public async Task<PosPrintJob?> MarkPrintingAsync(Guid jobId, Guid agentId, CancellationToken ct = default)
    {
        var now = DateTime.UtcNow;
        var updated = await db.PosPrintJobs
            .Where(j => j.Id == jobId && j.AgentId == agentId &&
                        (j.Status == PosPrintJobStatus.Claimed || j.Status == PosPrintJobStatus.Queued))
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(j => j.Status, PosPrintJobStatus.Printing)
                .SetProperty(j => j.StartedAt, now)
                .SetProperty(j => j.UpdatedAt, (DateTime?)now), ct);

        if (updated == 0)
        {
            var existing = await db.PosPrintJobs.AsNoTracking()
                .FirstOrDefaultAsync(j => j.Id == jobId && j.AgentId == agentId, ct);
            return existing?.Status == PosPrintJobStatus.Printing ? existing : null;
        }

        var job = await db.PosPrintJobs.FirstAsync(j => j.Id == jobId, ct);
        var printer = await db.PosStorePrinters.FirstAsync(p => p.Id == job.PrinterId, ct);
        await BroadcastJobAsync("PrintJobStatusChanged", job, printer, ct);
        return job;
    }

    public async Task<PosPrintJob?> CompleteJobAsync(Guid jobId, Guid agentId, CancellationToken ct = default)
    {
        var now = DateTime.UtcNow;

        // Đã complete rồi → idempotent OK (tránh Agent retry báo lỗi).
        var existing = await db.PosPrintJobs.FirstOrDefaultAsync(j => j.Id == jobId, ct);
        if (existing == null) return null;
        if (existing.Status == PosPrintJobStatus.Completed) return existing;

        if (!CanAcceptComplete(existing.Status, existing.AgentId, existing.ErrorCode, agentId, existing.ReleasedByAgentId))
            return null;

        // Báo in xong muộn (mất mạng lúc báo): server đã hủy STUCK / Agent đã báo timeout —
        // giấy thật sự đã ra → ghi «đã in» để máy gửi không in lại (in 2 phiếu).
        var updated = await db.PosPrintJobs
            .Where(j => j.Id == jobId &&
                        (((j.Status == PosPrintJobStatus.Claimed || j.Status == PosPrintJobStatus.Printing)
                            && j.AgentId == agentId)
                         || (j.Status == PosPrintJobStatus.Queued && j.AgentId == null && j.ErrorCode == "SOFT_REQUEUE"
                             && (j.ReleasedByAgentId == null || j.ReleasedByAgentId == agentId))
                         || (j.Status == PosPrintJobStatus.Cancelled && j.AgentId == agentId
                             && (j.ErrorCode == "STUCK_NO_REQUEUE" || j.ErrorCode == StuckPrinting
                                 || j.ErrorCode == StuckClaimed))
                         || (j.Status == PosPrintJobStatus.Failed && j.AgentId == agentId
                             && j.ErrorCode == "PRINT_TIMEOUT")))
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(j => j.Status, PosPrintJobStatus.Completed)
                .SetProperty(j => j.AgentId, agentId)
                .SetProperty(j => j.CompletedAt, now)
                .SetProperty(j => j.UpdatedAt, now)
                .SetProperty(j => j.ErrorCode, (string?)null)
                .SetProperty(j => j.ErrorMessage, (string?)null), ct);

        if (updated == 0)
        {
            existing = await db.PosPrintJobs.FirstOrDefaultAsync(j => j.Id == jobId, ct);
            return existing?.Status == PosPrintJobStatus.Completed ? existing : null;
        }

        var job = await db.PosPrintJobs.FirstAsync(j => j.Id == jobId, ct);
        // Giấy thật ra (báo muộn) sau khi đã trả món về «chưa báo bếp» → đánh dấu lại, tránh thu ngân báo bếp lần 2.
        await ReapplyKitchenLinesAsync(job, ct);
        await db.PosStorePrinters
            .Where(p => p.Id == job.PrinterId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.HealthStatus, PosPrinterHealthStatus.Online)
                .SetProperty(p => p.LastSeenAt, now)
                .SetProperty(p => p.LastErrorMessage, (string?)null), ct);
        var printer = await db.PosStorePrinters.FirstAsync(p => p.Id == job.PrinterId, ct);
        await BroadcastJobAsync("PrintJobStatusChanged", job, printer, ct);
        return job;
    }

    /// <summary>
    /// Trạng thái nhận được «in xong»:
    /// • Agent đang giữ job (Claimed / Printing);
    /// • job bị xếp lại vì Agent bị coi là mất (SOFT_REQUEUE, chưa ai nhận) — Agent đó thật ra đã in;
    /// • job server đã hủy STUCK / Agent tự báo PRINT_TIMEOUT nhưng giấy đã ra (đúng Agent).
    /// KHÔNG nhận job Queued do người dùng «In lại» (có thể đã chuyển máy in khác).
    /// </summary>
    /// SOFT_REQUEUE chỉ nhận từ đúng Agent đã giữ lệnh trước khi bị xếp lại (ReleasedByAgentId) — trước đây Agent
    /// bất kỳ báo «in xong» được, lệnh bị đánh đã in dù chưa ra giấy.
    internal static bool CanAcceptComplete(PosPrintJobStatus status, Guid? jobAgentId, string? errorCode, Guid agentId,
        Guid? releasedByAgentId = null) =>
        status switch
        {
            PosPrintJobStatus.Claimed or PosPrintJobStatus.Printing => jobAgentId == agentId,
            PosPrintJobStatus.Queued => jobAgentId == null && errorCode == "SOFT_REQUEUE"
                && (releasedByAgentId == null || releasedByAgentId == agentId),
            PosPrintJobStatus.Cancelled => jobAgentId == agentId
                && errorCode is "STUCK_NO_REQUEUE" or StuckPrinting or StuckClaimed,
            PosPrintJobStatus.Failed => jobAgentId == agentId && errorCode == "PRINT_TIMEOUT",
            _ => false,
        };

    public async Task<PosPrintJob?> FailJobAsync(Guid jobId, Guid? agentId, string errorCode, string errorMessage, CancellationToken ct = default)
    {
        var job = await db.PosPrintJobs.FirstOrDefaultAsync(j => j.Id == jobId, ct);
        if (job == null) return null;
        // Không ghi đè job đã xong — tránh Agent fail trùng sau khi đã in + Complete.
        if (job.Status is PosPrintJobStatus.Completed
            or PosPrintJobStatus.Cancelled)
        {
            return job;
        }
        // Agent chỉ được báo lỗi lệnh nó đang giữ. Lệnh đã được «In lại» (Queued, chưa ai nhận) mà Agent cũ báo lỗi
        // muộn → trước đây đánh Failed luôn lệnh vừa xếp lại → treo lại. Ngoại lệ: lệnh bị xếp lại vì tưởng Agent mất
        // (SOFT_REQUEUE) — chính Agent đó báo lỗi thật.
        if (agentId.HasValue && job.AgentId != agentId
            && !(job.AgentId == null && job.ErrorCode == "SOFT_REQUEUE"))
        {
            return null;
        }

        var now = DateTime.UtcNow;
        var safeError = errorMessage?.Length > 500 ? errorMessage[..500] : errorMessage;

        // Chỉ ghi khi lệnh còn đúng trạng thái / Agent vừa đọc: giữa lúc đọc và ghi, lệnh có thể vừa in xong,
        // bị hủy hoặc được «In lại» — trước đây ghi đè thành Failed bất kể.
        var seenStatus = job.Status;
        var seenAgent = job.AgentId;
        var updated = await db.PosPrintJobs
            .Where(j => j.Id == jobId && j.Status == seenStatus && j.AgentId == seenAgent)
            .ExecuteUpdateAsync(s => s
                .SetProperty(j => j.Status, PosPrintJobStatus.Failed)
                .SetProperty(j => j.CompletedAt, now)
                .SetProperty(j => j.UpdatedAt, now)
                .SetProperty(j => j.ErrorCode, errorCode)
                .SetProperty(j => j.ErrorMessage, safeError), ct);
        if (updated == 0)
            return await FinishedOrNullAsync(jobId, ct);

        await db.PosStorePrinters
            .Where(p => p.Id == job.PrinterId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.HealthStatus, PosPrinterHealthStatus.Error)
                .SetProperty(p => p.LastSeenAt, now)
                .SetProperty(p => p.LastErrorMessage, safeError), ct);

        job.Status = PosPrintJobStatus.Failed;
        job.CompletedAt = now;
        job.UpdatedAt = now;
        job.ErrorCode = errorCode;
        job.ErrorMessage = safeError;

        var printer = await db.PosStorePrinters.FirstAsync(p => p.Id == job.PrinterId, ct);
        await BroadcastJobAsync("PrintJobStatusChanged", job, printer, ct);
        await RevertUnprintedKitchenJobsAsync([jobId], ct);
        return job;
    }

    /// <summary>Lệnh vừa bị đổi bởi yêu cầu khác: đã kết thúc thì trả lệnh (idempotent), còn chạy thì null.</summary>
    async Task<PosPrintJob?> FinishedOrNullAsync(Guid jobId, CancellationToken ct)
    {
        var fresh = await db.PosPrintJobs.AsNoTracking().FirstOrDefaultAsync(j => j.Id == jobId, ct);
        return fresh?.Status is PosPrintJobStatus.Completed or PosPrintJobStatus.Cancelled or PosPrintJobStatus.Failed
            ? fresh
            : null;
    }

    public async Task<PosPrintJob?> ReleaseClaimAsync(
        Guid jobId, Guid agentId, string? reason, string? errorCode = null,
        CancellationToken ct = default)
    {
        var job = await db.PosPrintJobs.FirstOrDefaultAsync(j => j.Id == jobId, ct);
        if (job == null) return null;
        if (job.Status is PosPrintJobStatus.Completed
            or PosPrintJobStatus.Cancelled
            or PosPrintJobStatus.Failed)
        {
            return job;
        }

        if (job.AgentId != null && job.AgentId != agentId)
            return null;

        // Lệnh chưa ai nhận: chỉ Agent có gán máy in này được nhả (báo «không phải máy của tôi» / lỗi cổng).
        // Trước đây Agent bất kỳ của cửa hàng nhả được → đánh lỗi NO_AGENT_PORT lệnh người khác đang chờ,
        // hoặc nhả lặp làm AttemptCount giảm mãi không chạm giới hạn.
        var unclaimed = job.Status == PosPrintJobStatus.Queued && job.AgentId == null;
        if (unclaimed)
        {
            var agentPrinters = await db.PosPrintAgents.AsNoTracking()
                .Where(a => a.Id == agentId && a.StoreId == job.StoreId && a.Deleted == null)
                .Select(a => a.AssignedPrinterIdsJson)
                .FirstOrDefaultAsync(ct);
            if (agentPrinters == null || !ParsePrinterIds(agentPrinters).Contains(job.PrinterId))
                return null;
        }

        if (job.Status is not (PosPrintJobStatus.Claimed or PosPrintJobStatus.Printing
            or PosPrintJobStatus.Queued))
            return null;

        var now = DateTime.UtcNow;

        // Agent nhả vì không mở được cổng in (USB rút, LAN sai IP…). Nếu không
        // còn Agent nào khác nhận máy in này thì Queued = mất phiếu im lặng:
        // máy gửi chờ 60s mới báo treo, còn job nằm tới lúc hết hạn. Fail ngay
        // để thu ngân thấy lỗi và chọn máy khác / in lại trong 1 giây.
        var portRelease = IsPortUnavailableRelease(errorCode, reason);
        // Agent khác vừa nhả job này cũng vì không mở được cổng → không còn ai in được.
        var otherAlsoFailedPort = job.ErrorCode == "RELEASED_PORT"
            && job.ReleasedByAgentId != null && job.ReleasedByAgentId != agentId
            && job.ReleasedAt != null && job.ReleasedAt > now.Subtract(ReleaseCooldown);
        if (portRelease
            && (otherAlsoFailedPort
                || !await HasOtherLiveAgentForPrinterAsync(job.StoreId, job.PrinterId, agentId, now, ct)))
        {
            // Quyền với lệnh đã kiểm ở trên (Agent đang giữ / lệnh chưa ai nhận) → không kiểm lại theo Agent.
            return await FailJobAsync(
                jobId, null, "NO_AGENT_PORT",
                "Không máy nào mở được cổng in này — kiểm tra dây USB/IP máy in "
                + "hoặc chọn máy in khác",
                ct);
        }

        var releaseError = string.IsNullOrWhiteSpace(reason)
            ? "Agent nhả job — máy khác claim"
            : (reason!.Length > 500 ? reason[..500] : reason);

        // Chỉ nhả khi lệnh còn đúng trạng thái / Agent vừa đọc (không giật lệnh vừa in xong / bị hủy / Agent khác nhận).
        var seenStatus = job.Status;
        var seenAgent = job.AgentId;
        var released = await db.PosPrintJobs
            .Where(j => j.Id == jobId && j.Status == seenStatus && j.AgentId == seenAgent)
            .ExecuteUpdateAsync(s => s
                .SetProperty(j => j.Status, PosPrintJobStatus.Queued)
                .SetProperty(j => j.AgentId, (Guid?)null)
                .SetProperty(j => j.ClaimedAt, (DateTime?)null)
                .SetProperty(j => j.StartedAt, (DateTime?)null)
                .SetProperty(j => j.UpdatedAt, now)
                // Soft release (OUTBOUND_SKIP / NOT_LOCAL / …): hoàn AttemptCount —
                // nếu không, A7 claim+nhả rồi A6 claim dễ chạm MAX_ATTEMPTS và bị hủy.
                .SetProperty(j => j.AttemptCount,
                    j => unclaimed ? j.AttemptCount : (j.AttemptCount > 0 ? j.AttemptCount - 1 : 0))
                .SetProperty(j => j.ErrorCode, portRelease ? "RELEASED_PORT" : "RELEASED")
                .SetProperty(j => j.ReleasedByAgentId, agentId)
                .SetProperty(j => j.ReleasedAt, now)
                .SetProperty(j => j.ErrorMessage, releaseError), ct);
        if (released == 0)
            return await FinishedOrNullAsync(jobId, ct);

        job.Status = PosPrintJobStatus.Queued;
        job.AgentId = null;
        job.ClaimedAt = null;
        job.StartedAt = null;
        job.UpdatedAt = now;
        if (!unclaimed && job.AttemptCount > 0) job.AttemptCount -= 1;
        job.ErrorCode = portRelease ? "RELEASED_PORT" : "RELEASED";
        job.ReleasedByAgentId = agentId;
        job.ReleasedAt = now;
        job.ErrorMessage = releaseError;

        // Không đánh Error — chỉ nhả để Agent đúng máy nhận.
        await db.PosStorePrinters
            .Where(p => p.Id == job.PrinterId
                && p.HealthStatus == PosPrinterHealthStatus.Busy)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.HealthStatus, PosPrinterHealthStatus.Online), ct);
        await db.PosStorePrinters
            .Where(p => p.Id == job.PrinterId)
            .ExecuteUpdateAsync(s => s.SetProperty(p => p.LastSeenAt, now), ct);
        var printer = await db.PosStorePrinters.FirstAsync(p => p.Id == job.PrinterId, ct);

        // Báo lại PrintJobNew để Agent khác (A6) claim ngay.
        await BroadcastJobAsync("PrintJobNew", job, printer, ct);
        await BroadcastJobAsync("PrintJobStatusChanged", job, printer, ct);
        logger.LogInformation(
            "Print job {JobId} released by agent {AgentId}: {Reason}",
            jobId, agentId, job.ErrorMessage);
        return job;
    }

    /// <summary>
    /// Nhả vì cổng in không mở được (khác với OUTBOUND_SKIP — máy gửi nhường
    /// cho Agent thật, job đó vẫn có nơi để chạy).
    /// </summary>
    static bool IsPortUnavailableRelease(string? errorCode, string? reason) =>
        (errorCode != null && errorCode.Contains("NOT_LOCAL", StringComparison.OrdinalIgnoreCase))
        || (reason != null && reason.Contains("NOT_LOCAL", StringComparison.OrdinalIgnoreCase));

    /// <summary>
    /// Còn Agent nào khác (ngoài <paramref name="excludeAgentId"/>) đang heartbeat
    /// và nhận máy in này không.
    /// </summary>
    async Task<bool> HasOtherLiveAgentForPrinterAsync(
        Guid storeId, Guid printerId, Guid excludeAgentId, DateTime now, CancellationToken ct)
    {
        var since = now.Subtract(AgentOfflineThreshold);
        var agents = await db.PosPrintAgents.AsNoTracking()
            .Where(a => a.StoreId == storeId && a.Deleted == null && a.Id != excludeAgentId
                && a.LastHeartbeatAt != null && a.LastHeartbeatAt >= since)
            .Select(a => a.AssignedPrinterIdsJson)
            .ToListAsync(ct);
        foreach (var json in agents)
        {
            if (string.IsNullOrWhiteSpace(json)) continue;
            try
            {
                var ids = JsonSerializer.Deserialize<List<Guid>>(json!);
                if (ids != null && ids.Contains(printerId)) return true;
            }
            catch { /* JSON hỏng → coi như agent đó không nhận máy in này */ }
        }
        return false;
    }

    public async Task RegisterAgentHeartbeatAsync(
        Guid storeId, string deviceId, string? deviceName, string? employeeName,
        string? userId, IEnumerable<Guid> printerIds, string? appVersion,
        IEnumerable<Guid>? onlinePrinterIds = null, CancellationToken ct = default)
    {
        var now = DateTime.UtcNow;
        var requested = printerIds.Distinct().ToList();
        // Null = Agent cu (Win) chưa gửi onlinePrinterIds → KHÔNG stamp Online (tránh ghi đè Offline từ probe).
        // Có list (kể cả rỗng) = Agent mới đã probe → cập nhật Online/Offline theo probe.
        var healthKnown = onlinePrinterIds != null;
        var onlineSet = healthKnown
            ? onlinePrinterIds!.Distinct().ToHashSet()
            : new HashSet<Guid>();
        // Đọc 1 lần rồi chỉ ghi máy in nào ĐỔI trạng thái (hoặc LastSeenAt cũ quá 60s). Trước đây mỗi nhịp
        // tim (12s / Agent) ghi lại mọi máy in dù không đổi gì — nhiều cửa hàng là hàng trăm lệnh ghi / giây.
        var rows = await db.PosStorePrinters.AsNoTracking()
            .Where(p => requested.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .Select(p => new { p.Id, p.HealthStatus, p.LastSeenAt, p.LastErrorMessage, p.RequiresAgent })
            .ToListAsync(ct);
        var rowById = rows.ToDictionary(r => r.Id);
        var seenRefreshBefore = now.Subtract(PrinterSeenRefresh);
        var aliveIds = new List<Guid>();
        foreach (var pid in requested)
        {
            if (!rowById.TryGetValue(pid, out var row)) continue;
            aliveIds.Add(pid);
            var isOnline = healthKnown && onlineSet.Contains(pid);
            if (isOnline)
            {
                if (row.HealthStatus == PosPrinterHealthStatus.Online && row.LastErrorMessage == null
                    && row.RequiresAgent && row.LastSeenAt != null && row.LastSeenAt >= seenRefreshBefore)
                    continue;
                await db.PosStorePrinters
                    .Where(p => p.Id == pid)
                    .ExecuteUpdateAsync(s => s
                        .SetProperty(p => p.HealthStatus, PosPrinterHealthStatus.Online)
                        .SetProperty(p => p.LastSeenAt, now)
                        .SetProperty(p => p.LastErrorMessage, (string?)null)
                        .SetProperty(p => p.RequiresAgent, true)
                        .SetProperty(p => p.UpdatedAt, now), ct);
            }
            else if (!row.RequiresAgent)
            {
                await db.PosStorePrinters
                    .Where(p => p.Id == pid)
                    .ExecuteUpdateAsync(s => s
                        .SetProperty(p => p.RequiresAgent, true)
                        .SetProperty(p => p.UpdatedAt, now), ct);
            }
        }
        if (aliveIds.Count == 0)
            throw new InvalidOperationException(
                "Không có máy in hợp lệ để gắn Agent (đã xóa hoặc sai cửa hàng)");

        // Truncate to DB column limits — AppVersion varchar(32) từng làm SaveChanges
        // ném 22001 rồi client vẫn claim bằng agentId cũ → agentOnlineForPrinter=0.
        static string? TrimOrNull(string? v, int max)
        {
            if (string.IsNullOrWhiteSpace(v)) return null;
            var t = v.Trim();
            return t.Length <= max ? t : t[..max];
        }

        var safeDeviceName = TrimOrNull(deviceName, 200);
        var safeEmployeeName = TrimOrNull(employeeName, 200);
        var safeUserId = TrimOrNull(userId, 450);
        var safeAppVersion = TrimOrNull(appVersion, 32);
        var printersJson = JsonSerializer.Serialize(aliveIds);

        var agent = await db.PosPrintAgents
            .FirstOrDefaultAsync(a => a.StoreId == storeId && a.DeviceId == deviceId && a.Deleted == null, ct);

        var agentWritten = true;
        if (agent == null)
        {
            agent = new PosPrintAgent
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                DeviceId = deviceId,
                IsActive = true,
                CreatedAt = now,
                CreatedBy = safeUserId,
                DeviceName = safeDeviceName,
                EmployeeName = safeEmployeeName,
                UserId = safeUserId,
                AssignedPrinterIdsJson = printersJson,
                IsOnline = true,
                LastHeartbeatAt = now,
                AppVersion = safeAppVersion,
                UpdatedAt = now,
            };
            db.PosPrintAgents.Add(agent);
            await db.SaveChangesAsync(ct);
        }
        else if (!HeartbeatChanged(agent, safeDeviceName, safeEmployeeName, safeUserId, printersJson,
                     safeAppVersion, now))
        {
            // Không đổi gì và vừa ghi < 30s: bỏ qua ghi DB + phát SignalR (ngưỡng coi là mất Agent là 90s).
            // Máy in đổi trạng thái vẫn được ghi (trên / dưới).
            agentWritten = false;
        }
        else
        {
            // ExecuteUpdate tránh change-tracker / interceptor làm heartbeat «OK» nhưng DB không đổi.
            var n = await db.PosPrintAgents
                .Where(a => a.Id == agent.Id)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(a => a.DeviceName, safeDeviceName)
                    .SetProperty(a => a.EmployeeName, safeEmployeeName)
                    .SetProperty(a => a.UserId, safeUserId)
                    .SetProperty(a => a.AssignedPrinterIdsJson, printersJson)
                    .SetProperty(a => a.IsOnline, true)
                    .SetProperty(a => a.LastHeartbeatAt, now)
                    .SetProperty(a => a.AppVersion, safeAppVersion)
                    .SetProperty(a => a.UpdatedAt, now), ct);
            if (n == 0)
                throw new InvalidOperationException("Không cập nhật được Print Agent heartbeat");
            agent.DeviceName = safeDeviceName;
            agent.EmployeeName = safeEmployeeName;
            agent.UserId = safeUserId;
            agent.AssignedPrinterIdsJson = printersJson;
            agent.IsOnline = true;
            agent.LastHeartbeatAt = now;
            agent.AppVersion = safeAppVersion;
        }

        // Chỉ demote khi Agent đã gửi onlinePrinterIds (probe). Null = Agent cũ → bỏ qua.
        if (healthKnown)
        {
            foreach (var pid in aliveIds.Where(id => !onlineSet.Contains(id)))
            {
                var row = rowById[pid];
                if (row.HealthStatus == PosPrinterHealthStatus.Offline
                    && row.LastErrorMessage == AgentPortLostMessage
                    && row.LastSeenAt != null && row.LastSeenAt >= seenRefreshBefore)
                    continue;
                var coveredElsewhere = await HasOtherLiveAgentForPrinterAsync(
                    storeId, pid, agent.Id, now, ct);
                if (coveredElsewhere) continue;
                await db.PosStorePrinters
                    .Where(p => p.Id == pid && p.StoreId == storeId && p.Deleted == null)
                    .ExecuteUpdateAsync(s => s
                        .SetProperty(p => p.HealthStatus, PosPrinterHealthStatus.Offline)
                        .SetProperty(p => p.LastSeenAt, now)
                        .SetProperty(p => p.LastErrorMessage, AgentPortLostMessage)
                        .SetProperty(p => p.RequiresAgent, true)
                        .SetProperty(p => p.UpdatedAt, now), ct);
            }
        }

        if (!agentWritten) return;

        // Mark stale agents offline
        var staleBefore = now.Subtract(AgentOfflineThreshold);
        await db.PosPrintAgents
            .Where(a => a.StoreId == storeId && a.Deleted == null && a.IsOnline
                && a.Id != agent.Id
                && (a.LastHeartbeatAt == null || a.LastHeartbeatAt < staleBefore))
            .ExecuteUpdateAsync(s => s
                .SetProperty(a => a.IsOnline, false)
                .SetProperty(a => a.UpdatedAt, now), ct);

        await hubContext.Clients.Group(StoreGroup(storeId)).SendAsync("PrinterAgentHeartbeat", new
        {
            agentId = agent.Id,
            deviceId = agent.DeviceId,
            deviceName = agent.DeviceName,
            employeeName = agent.EmployeeName,
            userId = agent.UserId,
            isOnline = true,
            printerIds = aliveIds,
            at = now,
        }, ct);
    }

    const string AgentPortLostMessage = "Mất kết nối trên máy Agent";

    /// <summary>Ghi máy in lại dù không đổi trạng thái sau chừng này (LastSeenAt — dọn máy in cũ dựa vào).</summary>
    static readonly TimeSpan PrinterSeenRefresh = TimeSpan.FromSeconds(60);

    /// <summary>Heartbeat chỉ ghi Agent khi đổi thông tin hoặc lần ghi trước đã quá chừng này.</summary>
    static readonly TimeSpan AgentHeartbeatWriteEvery = TimeSpan.FromSeconds(30);

    internal static bool HeartbeatChanged(PosPrintAgent agent, string? deviceName, string? employeeName,
        string? userId, string printersJson, string? appVersion, DateTime utcNow)
    {
        if (!agent.IsOnline || agent.LastHeartbeatAt is not { } hb) return true;
        if (agent.DeviceName != deviceName || agent.EmployeeName != employeeName || agent.UserId != userId
            || agent.AssignedPrinterIdsJson != printersJson || agent.AppVersion != appVersion)
            return true;
        // Cột timestamp không múi giờ: giá trị đọc ra có thể mang Kind sai — lấy tuổi nhỏ nhất như chỗ khác.
        var age = Math.Min(Math.Abs((utcNow - DateTime.SpecifyKind(hb, DateTimeKind.Utc)).TotalSeconds),
            Math.Abs((utcNow - hb).TotalSeconds));
        return age >= AgentHeartbeatWriteEvery.TotalSeconds;
    }

    public async Task MarkAgentOfflineAsync(
        Guid storeId, string deviceId, bool forceStop = true, CancellationToken ct = default)
    {
        var agent = await db.PosPrintAgents
            .FirstOrDefaultAsync(a => a.StoreId == storeId && a.DeviceId == deviceId && a.Deleted == null, ct);
        if (agent == null) return;

        // ExecuteUpdate: DbContext chạy NoTracking toàn cục nên gán rồi SaveChanges
        // không ghi gì — Agent tắt máy vẫn «online», job cứ gửi vào máy đã tắt.
        // GIỮ danh sách máy in (chip) của Agent: đăng xuất / đổi ca / đóng app chỉ là TẠM vắng.
        // Trước đây xóa trắng chip + LastHeartbeatAt=null → máy in của thiết bị bị coi là «không ai
        // phục vụ»: phiếu bếp bị đổi sang quầy khác, và lượt dọn «máy mồ côi» (In thử ở Mẫu in) xóa luôn
        // máy in chia sẻ cùng vai trò + món đã gán. GUID máy đã xóa trong chip đã được lọc ở chỗ dùng.
        // Lùi nhịp tim về quá khứ (không để null): mọi kiểm tra «còn sống» (90 s / 3 / 10 phút) thấy offline,
        // còn cửa sổ «Agent còn phục vụ» (14 ngày) vẫn giữ máy in đó cho thiết bị khi quay lại.
        var offlineAt = DateTime.UtcNow - OfflineHeartbeatBackdate;
        await db.PosPrintAgents
            .Where(a => a.Id == agent.Id)
            .ExecuteUpdateAsync(s => s
                .SetProperty(a => a.IsOnline, false)
                .SetProperty(a => a.LastHeartbeatAt, (DateTime?)offlineAt)
                .SetProperty(a => a.UpdatedAt, DateTime.UtcNow), ct);

        // Lệnh Agent này đã nhận nhưng CHƯA bắt đầu in → trả về hàng chờ ngay cho máy khác
        // (trước đây kẹt «Đã nhận» ~90 giây tới lượt thu hồi). Lệnh đang in dở giữ nguyên — tránh in trùng.
        var heldIds = await db.PosPrintJobs.AsNoTracking()
            .Where(j => j.AgentId == agent.Id && j.Deleted == null && j.Status == PosPrintJobStatus.Claimed)
            .Select(j => j.Id)
            .ToListAsync(ct);
        if (heldIds.Count > 0)
        {
            var nowRq = DateTime.UtcNow;
            await db.PosPrintJobs
                .Where(j => heldIds.Contains(j.Id) && j.Status == PosPrintJobStatus.Claimed && j.AgentId == agent.Id)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(j => j.Status, PosPrintJobStatus.Queued)
                    .SetProperty(j => j.AgentId, (Guid?)null)
                    .SetProperty(j => j.ClaimedAt, (DateTime?)null)
                    .SetProperty(j => j.ErrorCode, "AGENT_OFFLINE")
                    // Lệnh Claimed chưa in — Agent tắt chủ động thì không tính là một lần in.
                    .SetProperty(j => j.AttemptCount, j => j.AttemptCount > 0 ? j.AttemptCount - 1 : 0)
                    .SetProperty(j => j.ErrorMessage, "Máy Agent tắt — trả lệnh về hàng chờ")
                    .SetProperty(j => j.UpdatedAt, nowRq), ct);
            foreach (var jid in heldIds)
            {
                try
                {
                    var j = await db.PosPrintJobs.AsNoTracking().FirstAsync(x => x.Id == jid, ct);
                    var pr = await db.PosStorePrinters.AsNoTracking().FirstOrDefaultAsync(p => p.Id == j.PrinterId, ct);
                    if (pr != null) await BroadcastJobAsync("PrintJobStatusChanged", j, pr, ct);
                }
                catch (Exception ex)
                {
                    logger.LogWarning(ex, "Broadcast requeue after agent offline failed for job {JobId}", jid);
                }
            }
        }

        await hubContext.Clients.Group(StoreGroup(storeId)).SendAsync("PrinterAgentHeartbeat", new
        {
            agentId = agent.Id,
            deviceId = agent.DeviceId,
            deviceName = agent.DeviceName,
            employeeName = agent.EmployeeName,
            userId = agent.UserId,
            isOnline = false,
            // Chỉ true khi máy khác bấm «Tắt Agent». Self-offline (hết chip / tắt local)
            // mà forceStop thì A6 tự nhận SignalR → báo nhầm «tắt từ máy khác».
            forceStop,
            printerIds = Array.Empty<Guid>(),
            at = DateTime.UtcNow,
        }, ct);
    }

    public async Task<PosPrintJob?> RetryJobAsync(
        Guid storeId, Guid jobId, Guid? printerId, string? by, CancellationToken ct = default)
    {
        var job = await db.PosPrintJobs.AsNoTracking()
            .FirstOrDefaultAsync(j => j.Id == jobId && j.StoreId == storeId && j.Deleted == null, ct);
        if (job == null) return null;
        // Đang in thật → không giật lại (tránh ra 2 tờ). Đã in xong vẫn cho «In lại» (in thêm bản).
        if (job.Status == PosPrintJobStatus.Printing)
            throw new InvalidOperationException("Lệnh đang in — đợi máy in xong rồi mới in lại");
        if (string.IsNullOrEmpty(job.Payload))
            throw new InvalidOperationException("Lệnh in đã cũ, nội dung đã được dọn — in lại từ đơn hàng / phiếu gốc");
        // Agent còn sống vừa nhận lệnh (< 90s) → nó đang in; xếp lại lúc này = gỡ Agent rồi in thêm lần nữa (2 tờ).
        if (job.Status == PosPrintJobStatus.Claimed && job.AgentId is Guid holder && job.ClaimedAt is DateTime claimedAt
            && (DateTime.UtcNow - DateTime.SpecifyKind(claimedAt, DateTimeKind.Utc)).TotalSeconds < RetryClaimedGraceSeconds)
        {
            var aliveSince = DateTime.UtcNow.Subtract(AgentOfflineThreshold);
            var agentAlive = await db.PosPrintAgents.AsNoTracking().AnyAsync(a => a.Id == holder && a.Deleted == null
                && a.IsOnline && a.LastHeartbeatAt != null && a.LastHeartbeatAt >= aliveSince, ct);
            if (agentAlive)
                throw new InvalidOperationException("Máy in vừa nhận lệnh này và đang in — đợi khoảng 1 phút rồi mới in lại");
        }
        var targetId = printerId ?? job.PrinterId;
        var printer = await db.PosStorePrinters.AsNoTracking()
            .FirstOrDefaultAsync(p => p.Id == targetId && p.StoreId == storeId && p.Deleted == null && p.IsActive, ct)
            ?? throw new InvalidOperationException("Máy in không còn hoạt động — chọn máy in khác");
        if (targetId != job.PrinterId)
        {
            // Chuyển máy: tem (ly / mã vạch) chỉ sang máy in tem, phiếu thường không sang máy tem
            // (trước đây chuyển tem sang Sunmi → lỗi UNSUPPORTED_ON_SUNMI).
            var labelDoc = job.DocumentType is PosPrintDocumentType.KitchenLabel or PosPrintDocumentType.BarcodeLabel
                or PosPrintDocumentType.ScaleLabel or PosPrintDocumentType.SpecLabel;
            var labelPrinter = string.Equals(printer.PrinterBrand, "label", StringComparison.OrdinalIgnoreCase);
            if (labelDoc && !labelPrinter)
                throw new InvalidOperationException($"«{printer.Name}» không phải máy in tem — chọn máy in tem");
            if (!labelDoc && labelPrinter)
                throw new InvalidOperationException($"«{printer.Name}» là máy in tem — chọn máy in phiếu / hóa đơn");
            // ESC/POS đã dựng sẵn theo khổ giấy máy cũ (hóa đơn K80 = 576 điểm): chuyển nguyên lệnh sang máy
            // khác khổ (K58) thì máy mới cắt mất nửa phải / in lỗi. Phiếu JSON (bếp, đơn) Agent tự dựng theo máy → chuyển được.
            if (job.PayloadFormat == PosPrintPayloadFormat.EscPosBase64)
            {
                var old = await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking()
                    .Where(p => p.Id == job.PrinterId)
                    .Select(p => p.PaperSize)
                    .FirstOrDefaultAsync(ct);
                static string Paper(string? s) => string.IsNullOrWhiteSpace(s) ? "K80" : s.Trim().ToUpperInvariant();
                if (old != null && Paper(old) != Paper(printer.PaperSize))
                    throw new InvalidOperationException(
                        $"«{printer.Name}» khổ {Paper(printer.PaperSize)}, lệnh cũ dựng cho khổ {Paper(old)} — " +
                        "không chuyển nguyên lệnh được, in lại từ đơn / phiếu gốc để dựng đúng khổ");
            }
        }
        var now = DateTime.UtcNow;
        await db.PosPrintJobs
            .Where(j => j.Id == jobId && j.Status != PosPrintJobStatus.Printing)
            .ExecuteUpdateAsync(s => s
                .SetProperty(j => j.Status, PosPrintJobStatus.Queued)
                .SetProperty(j => j.PrinterId, printer.Id)
                .SetProperty(j => j.AgentId, (Guid?)null)
                .SetProperty(j => j.ClaimedAt, (DateTime?)null)
                .SetProperty(j => j.StartedAt, (DateTime?)null)
                .SetProperty(j => j.CompletedAt, (DateTime?)null)
                .SetProperty(j => j.ErrorCode, (string?)null)
                .SetProperty(j => j.ErrorMessage, (string?)null)
                .SetProperty(j => j.AttemptCount, 0)
                .SetProperty(j => j.ExpiresAt, now.Add(JobTtl))
                .SetProperty(j => j.UpdatedAt, now)
                .SetProperty(j => j.UpdatedBy, by), ct);
        var fresh = await db.PosPrintJobs.AsNoTracking().FirstAsync(j => j.Id == jobId, ct);
        await ReapplyKitchenLinesAsync(fresh, ct);
        try { await BroadcastJobAsync("PrintJobNew", fresh, printer, ct); }
        catch (Exception ex) { logger.LogWarning(ex, "Broadcast retry failed for job {JobId}", jobId); }
        return fresh;
    }

    /// <summary>Lệnh Agent còn sống vừa nhận dưới chừng này giây → không cho «In lại» (đang in thật).</summary>
    public const int RetryClaimedGraceSeconds = 90;

    public async Task<PosPrintJob?> CancelJobAsync(Guid storeId, Guid jobId, string? by, CancellationToken ct = default)
    {
        var now = DateTime.UtcNow;
        // Lệnh còn nằm chờ (chưa Agent nào nhận) → chắc chắn chưa ra giấy: phiếu bếp server gửi (QR / online)
        // phải trả món về «chưa báo bếp», không thì thu ngân «Hủy tất cả» khi Agent tắt là bếp không bao giờ làm món.
        var queuedCancelled = await db.PosPrintJobs
            .Where(j => j.Id == jobId && j.StoreId == storeId && j.Deleted == null
                && j.Status == PosPrintJobStatus.Queued && j.AgentId == null && j.StartedAt == null)
            .ExecuteUpdateAsync(s => s
                .SetProperty(j => j.Status, PosPrintJobStatus.Cancelled)
                .SetProperty(j => j.ErrorCode, "USER_CANCELLED")
                .SetProperty(j => j.ErrorMessage, "Đã hủy trên hàng đợi in")
                .SetProperty(j => j.CompletedAt, now)
                .SetProperty(j => j.UpdatedAt, now)
                .SetProperty(j => j.UpdatedBy, by), ct);
        if (queuedCancelled > 0)
            await RevertUnprintedKitchenJobsAsync([jobId], ct, force: true);
        var n = queuedCancelled > 0 ? queuedCancelled : await db.PosPrintJobs
            .Where(j => j.Id == jobId && j.StoreId == storeId && j.Deleted == null
                && j.Status != PosPrintJobStatus.Completed && j.Status != PosPrintJobStatus.Printing)
            .ExecuteUpdateAsync(s => s
                .SetProperty(j => j.Status, PosPrintJobStatus.Cancelled)
                .SetProperty(j => j.ErrorCode, "USER_CANCELLED")
                .SetProperty(j => j.ErrorMessage, "Đã hủy trên hàng đợi in")
                .SetProperty(j => j.CompletedAt, now)
                .SetProperty(j => j.UpdatedAt, now)
                .SetProperty(j => j.UpdatedBy, by), ct);
        var job = await db.PosPrintJobs.AsNoTracking().FirstOrDefaultAsync(j => j.Id == jobId && j.StoreId == storeId, ct);
        if (job == null) return null;
        if (n == 0 && job.Status != PosPrintJobStatus.Cancelled)
            throw new InvalidOperationException(job.Status == PosPrintJobStatus.Printing
                ? "Lệnh đang in — không hủy được" : "Lệnh đã in xong");
        var printer = await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking().FirstOrDefaultAsync(p => p.Id == job.PrinterId, ct);
        if (printer != null)
        {
            try { await BroadcastJobAsync("PrintJobStatusChanged", job, printer, ct); }
            catch (Exception ex) { logger.LogWarning(ex, "Broadcast cancel failed for job {JobId}", jobId); }
        }
        return job;
    }

    public async Task SetPrinterHealthAsync(Guid printerId, PosPrinterHealthStatus status, string? errorMessage, CancellationToken ct = default)
    {
        var printer = await db.PosStorePrinters.FirstOrDefaultAsync(p => p.Id == printerId && p.Deleted == null, ct);
        if (printer == null) return;

        var now = DateTime.UtcNow;
        // Agent báo sức khỏe ~5 giây / máy: trạng thái không đổi thì chỉ ghi «thấy lần cuối», không phát
        // SignalR cho cả cửa hàng (trước đây ~20 sự kiện / phút / máy dù không có gì thay đổi).
        var changed = printer.HealthStatus != status ||
                      !string.Equals(printer.LastErrorMessage ?? "", errorMessage ?? "", StringComparison.Ordinal);
        await db.PosStorePrinters
            .Where(p => p.Id == printerId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.HealthStatus, status)
                .SetProperty(p => p.LastSeenAt, now)
                .SetProperty(p => p.LastErrorMessage, errorMessage)
                .SetProperty(p => p.UpdatedAt, now), ct);
        printer.HealthStatus = status;
        printer.LastSeenAt = now;
        printer.LastErrorMessage = errorMessage;
        if (!changed) return;

        await hubContext.Clients.Group(StoreGroup(printer.StoreId)).SendAsync("PrinterStatusChanged", new
        {
            printerId = printer.Id,
            printerName = printer.Name,
            healthStatus = status.ToString(),
            errorMessage,
            at = printer.LastSeenAt,
        }, ct);
    }

    async Task UpsertRouteAsync(Guid storeId, Guid printerId, PosPrintDocumentType documentType, CancellationToken ct)
    {
        // Unique (StoreId, DocumentType, PrinterId) gồm cả bản soft-delete.
        // Unshare → reshare revive cùng PrinterId: nếu INSERT lại sẽ 23505
        // → client «Không tạo máy in Agent / đã xảy ra lỗi hệ thống».
        var samePrinter = await db.PosPrinterDocumentRoutes
            .IgnoreQueryFilters()
            .AsTracking()
            .FirstOrDefaultAsync(
                r => r.StoreId == storeId
                     && r.PrinterId == printerId
                     && r.DocumentType == documentType,
                ct);
        if (samePrinter != null)
        {
            if (samePrinter.Deleted != null || !samePrinter.IsActive)
            {
                samePrinter.Deleted = null;
                samePrinter.DeletedBy = null;
                samePrinter.IsActive = true;
                samePrinter.DefaultCopies = samePrinter.DefaultCopies <= 0 ? 1 : samePrinter.DefaultCopies;
                samePrinter.UpdatedAt = DateTime.UtcNow;
            }
            return;
        }

        // Đã có route sống cho loại chứng từ (máy khác) → không ép gán thêm.
        var liveOther = await db.PosPrinterDocumentRoutes
            .AsNoTracking()
            .AnyAsync(
                r => r.StoreId == storeId
                     && r.DocumentType == documentType
                     && r.Deleted == null,
                ct);
        if (liveOther) return;

        db.PosPrinterDocumentRoutes.Add(new PosPrinterDocumentRoute
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            PrinterId = printerId,
            DocumentType = documentType,
            DefaultCopies = 1,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
        });
    }

    public async Task<PosPrintJob> RecordLocalPrintAsync(LocalPrintRecord record, CancellationToken ct = default)
    {
        var printer = await db.PosStorePrinters.AsNoTracking()
            .FirstOrDefaultAsync(p => p.Id == record.PrinterId && p.StoreId == record.StoreId && p.Deleted == null, ct)
            ?? throw new InvalidOperationException("Không tìm thấy máy in");

        var clientRequestId = PosIdempotency.Normalize(record.ClientRequestId);
        if (clientRequestId != null &&
            await db.PosPrintJobs.AsNoTracking().FirstOrDefaultAsync(j =>
                j.StoreId == record.StoreId && j.ClientRequestId == clientRequestId && j.Deleted == null, ct) is { } same)
        {
            return same;
        }

        Guid? agentId = null;
        if (record.AgentId is Guid aid &&
            await db.PosPrintAgents.AsNoTracking().AnyAsync(a => a.Id == aid && a.StoreId == record.StoreId && a.Deleted == null, ct))
        {
            agentId = aid;
        }

        var now = DateTime.UtcNow;
        // Rút gọn đúng cách như lệnh qua hàng đợi: «In lại phiếu treo» tìm lần in này theo mã đã rút gọn.
        var refNo = string.IsNullOrWhiteSpace(record.ReferenceNo) ? null : FitReferenceNo(record.ReferenceNo);
        var job = new PosPrintJob
        {
            Id = Guid.NewGuid(),
            StoreId = record.StoreId,
            PrinterId = printer.Id,
            BranchId = printer.BranchId ?? record.BranchId,
            AgentId = agentId,
            DocumentType = record.DocumentType,
            ReferenceNo = refNo,
            ReferenceId = record.ReferenceId,
            PayloadFormat = record.PayloadFormat,
            // Phiếu đã ra giấy — không lưu nội dung; «In lại» lệnh này sẽ báo in lại từ đơn gốc.
            Payload = string.Empty,
            Copies = Math.Clamp(record.Copies, 1, 10),
            Status = PosPrintJobStatus.Completed,
            RequestedByUserId = record.RequestedByUserId,
            RequestedByName = record.RequestedByName,
            ClaimedAt = now,
            StartedAt = now,
            CompletedAt = now,
            AttemptCount = 1,
            ExpiresAt = now.Add(JobTtl),
            IsActive = true,
            CreatedAt = now,
            CreatedBy = record.RequestedByUserId,
            ClientRequestId = clientRequestId,
        };
        db.PosPrintJobs.Add(job);
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateException ex) when (clientRequestId != null
            && PosIdempotency.IsUniqueViolation(ex, PosIdempotency.PrintJobIndex))
        {
            db.Entry(job).State = EntityState.Detached;
            return await db.PosPrintJobs.AsNoTracking().FirstAsync(j =>
                j.StoreId == record.StoreId && j.ClientRequestId == clientRequestId && j.Deleted == null, ct);
        }
        db.Entry(job).State = EntityState.Detached;

        try { await BroadcastJobAsync("PrintJobStatusChanged", job, printer, ct); }
        catch (Exception ex) { logger.LogDebug(ex, "Broadcast local print {JobId}", job.Id); }
        return job;
    }

    async Task BroadcastJobAsync(string eventName, PosPrintJob job, PosStorePrinter printer, CancellationToken ct)
    {
        var payload = new
        {
            jobId = job.Id,
            printerId = printer.Id,
            printerName = printer.Name,
            documentType = job.DocumentType.ToString(),
            referenceNo = job.ReferenceNo,
            status = job.Status.ToString(),
            errorCode = job.ErrorCode,
            errorMessage = job.ErrorMessage,
            requestedByName = job.RequestedByName,
            createdAt = job.CreatedAt,
            completedAt = job.CompletedAt,
        };

        if (eventName == "PrintJobNew")
        {
            var jobNew = new
            {
                payload.jobId,
                payload.printerId,
                payload.documentType,
                payload.referenceNo,
                copies = job.Copies,
                payloadFormat = job.PayloadFormat.ToString(),
            };
            // Agent group (chính) + store group (fallback nếu JoinPrintAgentGroup trễ/reconnect).
            await hubContext.Clients.Group(AgentGroup(job.StoreId)).SendAsync(eventName, jobNew, ct);
            await hubContext.Clients.Group(StoreGroup(job.StoreId)).SendAsync(eventName, jobNew, ct);
            return;
        }

        await hubContext.Clients.Group(StoreGroup(job.StoreId)).SendAsync(eventName, payload, ct);
    }

    /// <summary>
    /// Lần dọn hàng đợi gần nhất theo cửa hàng. Mỗi Agent poll 3s/lần nên chuỗi
    /// cửa hàng đông thiết bị bắn hàng chục lượt dọn mỗi giây — toàn bộ là
    /// ExecuteUpdate ghi DB. Ngưỡng dọn nhỏ nhất là 90s nên dọn mỗi 15s là thừa
    /// nhanh, mà tải DB giảm theo số Agent.
    /// </summary>
    static readonly System.Collections.Concurrent.ConcurrentDictionary<Guid, DateTime>
        _lastReclaimAt = new();

    static readonly TimeSpan ReclaimThrottle = TimeSpan.FromSeconds(15);

    /// <summary>Test: bỏ giới hạn 15 giây để lượt dọn chạy ngay.</summary>
    internal static void ResetReclaimThrottle(Guid storeId) => _lastReclaimAt.TryRemove(storeId, out _);

    /// <summary>
    /// Nhận job với khóa theo máy in (pg_advisory_xact_lock): mỗi máy in chỉ có 1 job đang
    /// nhận / đang in trên MỘT Agent. Hai Agent cùng gán 1 máy in LAN trước đây in đồng thời
    /// vào cổng 9100 → phiếu sau lỗi / lẫn. Chính Agent đó tự xếp hàng job của nó.
    /// </summary>
    async Task<bool> TryClaimSerializedAsync(Guid jobId, Guid printerId, Guid agentId, DateTime now, CancellationToken ct)
    {
        var ownTx = db.Database.CurrentTransaction == null;
        var tx = ownTx ? await db.Database.BeginTransactionAsync(ct) : null;
        try
        {
            var g = printerId.ToByteArray();
            var key = BitConverter.ToInt64(g, 0) ^ BitConverter.ToInt64(g, 8);
            await db.Database.ExecuteSqlRawAsync("SELECT pg_advisory_xact_lock({0})", [key], ct);

            // Chỉ chặn khi Agent đang giữ máy in còn sống — Agent chết giữa chừng thì máy in
            // không bị khóa tới lúc dọn treo (90s); job của nó vẫn do nhánh dọn treo xử lý.
            var liveSince = now.Subtract(AgentOfflineThreshold);
            var busyElsewhere = await db.PosPrintJobs.AsNoTracking()
                .AnyAsync(o => o.PrinterId == printerId && o.Deleted == null
                    && (o.Status == PosPrintJobStatus.Claimed || o.Status == PosPrintJobStatus.Printing)
                    && o.AgentId != null && o.AgentId != agentId
                    && db.PosPrintAgents.Any(a => a.Id == o.AgentId && a.Deleted == null
                        && a.LastHeartbeatAt != null && a.LastHeartbeatAt >= liveSince), ct);
            if (busyElsewhere)
            {
                if (tx != null) await tx.RollbackAsync(ct);
                return false;
            }

            // Chỉ claim khi vẫn Queued — tránh 2 agent in trùng một job.
            // Hết lượt thử → không nhận nữa; lượt dọn hủy MAX_ATTEMPTS khi lệnh còn chờ.
            var claimed = await db.PosPrintJobs
                .Where(j => j.Id == jobId && j.Status == PosPrintJobStatus.Queued
                    && j.AttemptCount < MaxPrintAttemptsBeforeCancel)
                .ExecuteUpdateAsync(setters => setters
                    .SetProperty(j => j.Status, PosPrintJobStatus.Claimed)
                    .SetProperty(j => j.AgentId, agentId)
                    .SetProperty(j => j.ClaimedAt, now)
                    .SetProperty(j => j.UpdatedAt, now)
                    .SetProperty(j => j.AttemptCount, j => j.AttemptCount + 1), ct);
            if (tx != null) await tx.CommitAsync(ct);
            return claimed > 0;
        }
        catch
        {
            if (tx != null) await tx.RollbackAsync(CancellationToken.None);
            throw;
        }
        finally
        {
            if (tx != null) await tx.DisposeAsync();
        }
    }

    public Task SweepStuckJobsAsync(Guid storeId, CancellationToken ct = default) =>
        ReclaimStuckJobsAsync(storeId, DateTime.UtcNow, ct);

    static string HashPayload(string payload) =>
        Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(payload ?? "")));

    async Task ReclaimStuckJobsAsync(Guid storeId, DateTime now, CancellationToken ct)
    {
        if (_lastReclaimAt.TryGetValue(storeId, out var last)
            && now - last < ReclaimThrottle)
            return;
        _lastReclaimAt[storeId] = now;

        // Lệnh mồ côi: máy in đã xóa / ngừng dùng, hoặc quá hạn mà chưa ai in → hủy (khỏi hiện phiếu treo mãi).
        var orphanPrinterIds = await db.PosStorePrinters.IgnoreQueryFilters().AsNoTracking()
            .Where(p => p.StoreId == storeId && (p.Deleted != null || !p.IsActive))
            .Select(p => p.Id)
            .ToListAsync(ct);
        var orphanJobIds = await db.PosPrintJobs.AsNoTracking()
            .Where(j => j.StoreId == storeId && j.Deleted == null && j.Status == PosPrintJobStatus.Queued
                && (orphanPrinterIds.Contains(j.PrinterId) || j.ExpiresAt <= now))
            .Select(j => j.Id)
            .ToListAsync(ct);
        if (orphanJobIds.Count > 0) await db.PosPrintJobs
            .Where(j => orphanJobIds.Contains(j.Id) && j.Status == PosPrintJobStatus.Queued)
            .ExecuteUpdateAsync(s => s
                .SetProperty(j => j.Status, PosPrintJobStatus.Cancelled)
                .SetProperty(j => j.ErrorCode, j => j.ExpiresAt <= now ? "EXPIRED" : "PRINTER_DELETED")
                .SetProperty(j => j.ErrorMessage, j => j.ExpiresAt <= now ? "Quá hạn chưa có máy in nhận" : "Máy in đã bị xóa / ngừng dùng")
                .SetProperty(j => j.CompletedAt, now)
                .SetProperty(j => j.UpdatedAt, (DateTime?)now), ct);

        // Đã thử quá nhiều lần → hủy thay vì Queued lại (chống in trùng liên tục).
        // CHỈ lệnh đang chờ (Queued): lệnh Claimed/Printing là lần nhận hiện tại — có thể
        // đang ra giấy thật. Trước đây hủy luôn lệnh đó (MAX_ATTEMPTS) → «in xong» báo sau bị
        // từ chối, máy gửi thấy hủy và in lại ra 2 phiếu. Lệnh nhận lâu đã có nhánh STUCK_* bên dưới.
        // Báo cả lệnh mồ côi vừa hủy cho máy gửi (trước đây máy gửi vẫn tưởng phiếu đang chờ tới khi tự hỏi lại).
        var cancelledIds = new List<Guid>(orphanJobIds);
        var overAttemptIds = await db.PosPrintJobs.AsNoTracking()
            .Where(j => j.StoreId == storeId && j.Deleted == null
                && j.Status == PosPrintJobStatus.Queued
                && j.AttemptCount >= MaxPrintAttemptsBeforeCancel)
            .Select(j => j.Id)
            .ToListAsync(ct);
        var overAttempt = overAttemptIds.Count == 0 ? 0 : await db.PosPrintJobs
            .Where(j => overAttemptIds.Contains(j.Id)
                && j.Status == PosPrintJobStatus.Queued
                && j.AttemptCount >= MaxPrintAttemptsBeforeCancel)
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(j => j.Status, PosPrintJobStatus.Cancelled)
                .SetProperty(j => j.ErrorCode, "MAX_ATTEMPTS")
                .SetProperty(j => j.ErrorMessage,
                    $"Đã claim {MaxPrintAttemptsBeforeCancel}+ lần — hủy để tránh in trùng")
                .SetProperty(j => j.CompletedAt, now)
                .SetProperty(j => j.UpdatedAt, (DateTime?)now), ct);
        if (overAttempt > 0) cancelledIds.AddRange(overAttemptIds);
        if (overAttempt > 0)
            logger.LogWarning(
                "Cancelled {Count} over-attempt print job(s) in store {StoreId}",
                overAttempt, storeId);

        // Tem/label + phiếu bếp/hủy: Claimed lâu (chưa MarkPrinting) → requeue
        // thay vì STUCK_NO_REQUEUE (web→A6: hủy xong Busy treo, không ra giấy).
        var softRequeueTypes = new[]
        {
            PosPrintDocumentType.KitchenLabel,
            PosPrintDocumentType.BarcodeLabel,
            PosPrintDocumentType.ScaleLabel,
            PosPrintDocumentType.SpecLabel,
            PosPrintDocumentType.KitchenSlip,
            PosPrintDocumentType.KitchenVoid,
        };
        var softClaimedBefore = now.Subtract(TimeSpan.FromSeconds(90));
        // Chỉ nhả job của Agent đã tắt/mất mạng. Agent còn sống mà claim lâu là
        // đang xếp hàng sau phiếu khác trên cùng máy in (bếp đông) — cướp job
        // của nó thì máy thứ hai in ra phiếu y hệt, bếp làm món hai lần.
        var liveAgentIds = await db.PosPrintAgents.AsNoTracking()
            .Where(a => a.StoreId == storeId && a.Deleted == null
                && a.IsOnline && a.LastHeartbeatAt != null
                && a.LastHeartbeatAt >= now.Subtract(AgentOfflineThreshold))
            .Select(a => a.Id)
            .ToListAsync(ct);
        var softRequeued = await db.PosPrintJobs
            .Where(j => j.StoreId == storeId && j.Deleted == null
                && j.Status == PosPrintJobStatus.Claimed
                && softRequeueTypes.Contains(j.DocumentType)
                && j.ClaimedAt != null
                && j.ClaimedAt < softClaimedBefore
                && (j.AgentId == null || !liveAgentIds.Contains(j.AgentId.Value))
                && j.AttemptCount < MaxPrintAttemptsBeforeCancel)
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(j => j.Status, PosPrintJobStatus.Queued)
                .SetProperty(j => j.AgentId, (Guid?)null)
                .SetProperty(j => j.ClaimedAt, (DateTime?)null)
                .SetProperty(j => j.ErrorCode, "SOFT_REQUEUE")
                // Nhớ Agent đã giữ lệnh — chỉ nó được báo «in xong» muộn (CanAcceptComplete).
                .SetProperty(j => j.ReleasedByAgentId, j => j.AgentId)
                // Agent chưa MarkPrinting (chưa in) — lần nhận này không tính là một lần in.
                .SetProperty(j => j.AttemptCount, j => j.AttemptCount > 0 ? j.AttemptCount - 1 : 0)
                .SetProperty(j => j.ErrorMessage,
                    "Claim quá lâu chưa in — xếp lại hàng đợi")
                .SetProperty(j => j.UpdatedAt, (DateTime?)now), ct);
        if (softRequeued > 0)
            logger.LogWarning(
                "Requeued {Count} stuck kitchen/label job(s) in store {StoreId}",
                softRequeued, storeId);

        // Job đã Claimed/Printing quá lâu: Agent gần như đã in giấy rồi nhưng
        // không /complete. Reclaim → Queued gây in chồng (hóa đơn / kho).
        // Tem/bếp Claimed đã soft-requeue ở trên. Hủy các loại còn lại + Printing.
        var claimedBefore = now.Subtract(StuckClaimReclaimAfter);
        var printingBefore = now.Subtract(StuckPrintingReclaimAfter);
        var stuckIds = await db.PosPrintJobs.AsNoTracking()
            .Where(j => j.StoreId == storeId && j.Deleted == null
                && (j.Status == PosPrintJobStatus.Claimed
                    || j.Status == PosPrintJobStatus.Printing)
                // Bếp/tem Claimed được nhường cho nhánh soft-requeue ở trên, nhưng
                // chỉ trong 180s. Quá mốc đó mà Agent còn giữ job nghĩa là nó treo:
                // hủy để máy gửi thấy lỗi và in lại, thay vì Claimed vĩnh viễn.
                && !(j.Status == PosPrintJobStatus.Claimed
                     && softRequeueTypes.Contains(j.DocumentType)
                     && j.ClaimedAt >= printingBefore)
                && j.ClaimedAt != null
                && ((j.Status == PosPrintJobStatus.Claimed && j.ClaimedAt < claimedBefore)
                    || (j.Status == PosPrintJobStatus.Printing && j.ClaimedAt < printingBefore)))
            .Select(j => j.Id)
            .ToListAsync(ct);
        // Tách 2 trường hợp (trước đây chung STUCK_NO_REQUEUE, máy bán coi là «chưa in» → in lại ra 2 phiếu):
        // • Claimed: Agent chỉ in sau khi server xác nhận «đang in» → chắc chắn chưa ra giấy.
        // • Printing: Agent đã bắt đầu in rồi mất liên lạc → CÓ THỂ đã ra giấy.
        var stuckCancelled = stuckIds.Count == 0 ? 0 : await db.PosPrintJobs
            .Where(j => stuckIds.Contains(j.Id) && j.Status == PosPrintJobStatus.Claimed)
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(j => j.Status, PosPrintJobStatus.Cancelled)
                .SetProperty(j => j.ErrorCode, StuckClaimed)
                .SetProperty(j => j.ErrorMessage,
                    "Agent nhận lệnh nhưng chưa bắt đầu in (mất kết nối?) — phiếu CHƯA in, in lại được")
                .SetProperty(j => j.CompletedAt, now)
                .SetProperty(j => j.UpdatedAt, (DateTime?)now), ct);
        stuckCancelled += stuckIds.Count == 0 ? 0 : await db.PosPrintJobs
            .Where(j => stuckIds.Contains(j.Id) && j.Status == PosPrintJobStatus.Printing)
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(j => j.Status, PosPrintJobStatus.Cancelled)
                .SetProperty(j => j.ErrorCode, StuckPrinting)
                .SetProperty(j => j.ErrorMessage,
                    "Có thể ĐÃ IN — Agent đang in thì mất liên lạc, không báo xong. Kiểm tra máy in / bếp trước khi in lại")
                .SetProperty(j => j.CompletedAt, now)
                .SetProperty(j => j.UpdatedAt, (DateTime?)now), ct);
        if (stuckCancelled > 0) cancelledIds.AddRange(stuckIds);
        if (stuckCancelled > 0)
            logger.LogWarning(
                "Cancelled {Count} stuck print job(s) (no requeue) in store {StoreId}",
                stuckCancelled, storeId);

        // Hủy job Queued quá lâu — tránh Agent xả cả loạt hàng đợi cũ khi vừa mở máy lại.
        // Mốc «vào hàng đợi» = lần gửi gần nhất: tạo mới hoặc In lại / Chuyển máy (RetryJobAsync đặt lại
        // ExpiresAt = lúc đó + JobTtl). Trước đây chỉ xét CreatedAt → lệnh cũ vừa bấm In lại bị hủy ngay
        // (STALE_QUEUED) trước khi Agent kịp nhận.
        var staleQueuedBefore = now.Subtract(StaleQueuedCancelAfter);
        var requeuedAfter = staleQueuedBefore.Add(JobTtl);
        var staleIds = await db.PosPrintJobs.AsNoTracking()
            .Where(j => j.StoreId == storeId && j.Deleted == null
                && j.Status == PosPrintJobStatus.Queued
                && j.CreatedAt < staleQueuedBefore
                && j.ExpiresAt < requeuedAfter)
            .Select(j => j.Id)
            .ToListAsync(ct);
        var cancelled = staleIds.Count == 0 ? 0 : await db.PosPrintJobs
            .Where(j => staleIds.Contains(j.Id) && j.Status == PosPrintJobStatus.Queued)
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(j => j.Status, PosPrintJobStatus.Cancelled)
                .SetProperty(j => j.ErrorCode, "STALE_QUEUED")
                .SetProperty(j => j.ErrorMessage,
                    $"Job quá hạn hàng đợi (>{StaleQueuedCancelAfter.TotalMinutes:0} phút) — không có Agent online")
                .SetProperty(j => j.CompletedAt, now)
                .SetProperty(j => j.UpdatedAt, (DateTime?)now), ct);
        if (cancelled > 0) cancelledIds.AddRange(staleIds);
        if (cancelled > 0)
            logger.LogWarning("Cancelled {Count} stale queued print job(s) in store {StoreId}", cancelled, storeId);

        await BroadcastCancelledAsync(cancelledIds, ct);
        await RevertUnprintedKitchenJobsAsync(cancelledIds, ct);

        // Claim set Busy nhưng STUCK/MAX_ATTEMPTS không clear → máy in «treo» trên UI
        // và hàng đợi trông như chết dù Agent vẫn poll.
        await ClearOrphanBusyPrintersAsync(storeId, now, ct);
    }

    public const string StuckClaimed = "STUCK_CLAIMED";
    public const string StuckPrinting = "STUCK_PRINTING";

    /// <summary>Mã hủy mà chắc chắn chưa ra giấy (lệnh chưa ai in / Agent chưa bắt đầu in).</summary>
    /// MAX_ATTEMPTS chỉ còn áp cho lệnh đang chờ (Queued) — mọi lần nhận trước đều trả về hàng
    /// chờ khi CHƯA in (nhả / SOFT_REQUEUE / AGENT_OFFLINE), nên chắc chắn chưa ra giấy.
    static readonly HashSet<string> NotPrintedCancelCodes = ["STALE_QUEUED", StuckClaimed, "EXPIRED", "PRINTER_DELETED", "MAX_ATTEMPTS"];

    /// <summary>
    /// Lệnh kết thúc mà chắc chắn chưa ra giấy: hủy với mã trong <see cref="NotPrintedCancelCodes"/>, hoặc Agent báo
    /// lỗi (trừ PRINT_TIMEOUT — có thể đã in). Người dùng tự hủy (USER_CANCELLED) / STUCK_PRINTING không thuộc nhóm này.
    /// </summary>
    internal static bool IsSurelyUnprinted(PosPrintJobStatus status, string? errorCode) =>
        (status == PosPrintJobStatus.Cancelled && errorCode != null && NotPrintedCancelCodes.Contains(errorCode))
        || (status == PosPrintJobStatus.Failed && errorCode != "PRINT_TIMEOUT");

    sealed record KitchenLineJson(Guid l, decimal q, string? k = null);

    public static string SerializeKitchenLines(IEnumerable<KitchenLineRef> rows) =>
        JsonSerializer.Serialize(rows.Select(r => new KitchenLineJson(r.LineId, r.Qty, r.Key)));

    static List<KitchenLineRef> ParseKitchenLines(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        try
        {
            return (JsonSerializer.Deserialize<List<KitchenLineJson>>(json) ?? [])
                .Where(x => x.l != Guid.Empty && x.q > 0)
                .Select(x => new KitchenLineRef(x.l, x.q, x.k))
                .ToList();
        }
        catch (JsonException)
        {
            return [];
        }
    }

    /// <summary>Lệnh bếp server tự gửi vừa hủy / lỗi mà chắc chắn chưa in → trả món về «chưa báo bếp».
    /// Lỗi khi in (trừ PRINT_TIMEOUT — có thể đã in) coi là chưa ra giấy, giống cách máy bán xử lý lệnh Failed.</summary>
    public Task RevertUnprintedKitchenAsync(IReadOnlyCollection<Guid> jobIds, CancellationToken ct = default) =>
        RevertUnprintedKitchenJobsAsync(jobIds, ct);

    async Task RevertUnprintedKitchenJobsAsync(IReadOnlyCollection<Guid> jobIds, CancellationToken ct, bool force = false)
    {
        if (jobIds.Count == 0) return;
        var ids = jobIds.Distinct().ToList();
        var jobs = await db.PosPrintJobs.AsNoTracking()
            .Where(j => ids.Contains(j.Id) && j.KitchenLinesJson != null && !j.KitchenLinesReverted)
            .ToListAsync(ct);
        var kdsActive = new Dictionary<Guid, bool>();
        foreach (var j in jobs)
        {
            if ((!force && !IsSurelyUnprinted(j.Status, j.ErrorCode)) || j.ReferenceId is not Guid orderId) continue;
            // Quán dùng màn bếp: món vẫn nằm trên KDS, không trả về «chưa báo bếp» — chỉ cảnh báo phiếu giấy lỗi.
            // KHÔNG giành cờ KitchenLinesReverted: «In lại» sau đó không được cộng «đã báo bếp» lần nữa.
            if (!kdsActive.TryGetValue(j.StoreId, out var onKds))
                kdsActive[j.StoreId] = onKds = await PosKdsActivity.IsActiveAsync(db, j.StoreId, ct);
            if (onKds)
            {
                await NotifyUnprintedKeptOnKdsAsync(j.StoreId, orderId, j.ReferenceNo, ct);
                continue;
            }
            // Giành cờ: 2 lượt dọn chạy song song không trả món hai lần.
            var won = await db.PosPrintJobs
                .Where(x => x.Id == j.Id && !x.KitchenLinesReverted)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.KitchenLinesReverted, true), ct);
            if (won == 0) continue;
            try
            {
                await RevertKitchenLinesAsync(j.StoreId, orderId, ParseKitchenLines(j.KitchenLinesJson), j.ReferenceNo, ct);
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "Revert kitchen lines failed for print job {JobId}", j.Id);
            }
        }
    }

    public async Task RevertKitchenLinesAsync(Guid storeId, Guid orderId, IReadOnlyCollection<KitchenLineRef> rows,
        string? referenceNo, CancellationToken ct = default)
    {
        if (rows.Count == 0) return;
        // Quán có màn bếp (KDS) đang dùng: món đã lên màn bếp — trả về «chưa báo bếp» là món biến khỏi KDS chỉ vì
        // máy in giấy lỗi / chưa gán máy in. Giữ món, chỉ cảnh báo phiếu giấy (nếu quán có máy in bếp).
        if (await PosKdsActivity.IsActiveAsync(db, storeId, ct))
        {
            await NotifyUnprintedKeptOnKdsAsync(storeId, orderId, referenceNo, ct);
            return;
        }
        var now = DateTime.UtcNow;
        // Khóa hàng đơn: lưu nháp máy bán (xóa-tạo lại dòng) không chen giữa lúc đọc và lúc trả món.
        await using var tx = db.Database.CurrentTransaction == null && Controllers.PosFloorOpGuard.IsPostgres(db)
            ? await db.Database.BeginTransactionAsync(ct)
            : null;
        await Controllers.PosFloorOpGuard.LockOrderRowsAsync(db, [orderId]);
        var order = await db.PosSaleOrders.AsTracking()
            .FirstOrDefaultAsync(o => o.Id == orderId && o.StoreId == storeId && o.Deleted == null, ct);
        var touched = order?.Status == PosSaleOrderStatus.Draft
            ? await ShiftKitchenSentAsync(storeId, orderId, rows, revert: true, now, ct)
            : 0;
        if (touched == 0)
        {
            // Đơn đã thanh toán / đã hủy / món đã bị xóa — không còn gì để báo lại.
            if (tx != null) await tx.RollbackAsync(ct);
            logger.LogWarning("Kitchen ticket {Ref} not printed — no line left to revert on order {OrderId}",
                referenceNo, orderId);
            // Đơn ĐÃ THANH TOÁN (đơn online trả bằng chuyển khoản, đơn tại quầy): món không trả về «chưa báo» được,
            // nhưng bếp vẫn chưa có phiếu. Trước đây chỉ ghi log → khách đã trả tiền mà không ai biết bếp chưa nhận.
            if (order?.Status == PosSaleOrderStatus.Completed)
            {
                string? paidTable = null;
                if (order.ServiceResourceId is Guid paidRid)
                    paidTable = await db.PosServiceResources.AsNoTracking()
                        .Where(r => r.Id == paidRid).Select(r => r.Name).FirstOrDefaultAsync(ct);
                var paidLabel = paidTable
                    ?? (string.IsNullOrWhiteSpace(order.CustomerName) ? order.OrderNo : $"{order.OrderNo} · {order.CustomerName}");
                PosFloorRealtimeHelper.Notify(hubContext, storeId, "kitchenUnprinted",
                    orderId: orderId,
                    resourceId: order.ServiceResourceId,
                    tableName: paidTable,
                    orderNo: order.OrderNo,
                    message: $"Phiếu bếp của đơn ĐÃ THANH TOÁN {paidLabel} chưa in được — bếp chưa nhận phiếu. "
                        + "Kiểm tra máy in bếp rồi in lại trong danh sách lệnh in.");
            }
            return;
        }
        // Đổi phiên bản đơn → máy đang mở bàn tải lại, thấy món «chưa báo bếp».
        if (order != null) Controllers.PosDraftLockHelper.BumpVersionOnly(order, now);
        await db.SaveChangesAsync(ct);
        if (tx != null) await tx.CommitAsync(ct);

        string? table = null;
        if (order?.ServiceResourceId is Guid rid)
            table = await db.PosServiceResources.AsNoTracking()
                .Where(r => r.Id == rid).Select(r => r.Name).FirstOrDefaultAsync(ct);
        var label = table ?? (string.IsNullOrWhiteSpace(order?.CustomerName) ? null : order!.CustomerName);
        PosFloorRealtimeHelper.Notify(hubContext, storeId, "kitchenUnprinted",
            orderId: orderId,
            resourceId: order?.ServiceResourceId,
            tableName: table,
            orderNo: order?.OrderNo,
            message: $"Phiếu bếp {(label ?? order?.OrderNo ?? referenceNo ?? "")} chưa in được — "
                + $"{touched} món đã trả về «chưa báo bếp», báo bếp lại.");
        logger.LogWarning("Kitchen ticket {Ref} not printed — reverted {Count} line(s) of order {OrderId}",
            referenceNo, touched, orderId);
    }

    /// <summary>
    /// Phiếu bếp chưa in được nhưng quán dùng KDS: món giữ nguyên trên màn bếp. Báo các máy bán để kiểm tra máy in
    /// bếp — trừ khi quán không có máy in phiếu bếp nào (chỉ dùng màn bếp: món chưa gán máy in là bình thường).
    /// </summary>
    async Task NotifyUnprintedKeptOnKdsAsync(Guid storeId, Guid orderId, string? referenceNo, CancellationToken ct)
    {
        var hasKitchenPrinter = await db.PosPrinterDocumentRoutes.AsNoTracking()
            .AnyAsync(r => r.StoreId == storeId && r.Deleted == null && r.IsActive
                && r.DocumentType == PosPrintDocumentType.KitchenSlip
                && r.Printer != null && r.Printer.Deleted == null && r.Printer.IsActive, ct);
        logger.LogWarning("Kitchen ticket {Ref} not printed — store {StoreId} uses KDS, items kept on the kitchen screen",
            referenceNo, storeId);
        if (!hasKitchenPrinter) return;
        var order = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.Id == orderId && o.StoreId == storeId)
            .Select(o => new { o.OrderNo, o.ServiceResourceId, o.CustomerName })
            .FirstOrDefaultAsync(ct);
        string? table = null;
        if (order?.ServiceResourceId is Guid rid)
            table = await db.PosServiceResources.AsNoTracking()
                .Where(r => r.Id == rid).Select(r => r.Name).FirstOrDefaultAsync(ct);
        var label = table
            ?? (string.IsNullOrWhiteSpace(order?.CustomerName) ? null : order!.CustomerName)
            ?? order?.OrderNo ?? referenceNo ?? "";
        PosFloorRealtimeHelper.Notify(hubContext, storeId, "kitchenUnprinted",
            orderId: orderId,
            resourceId: order?.ServiceResourceId,
            tableName: table,
            orderNo: order?.OrderNo,
            message: $"Phiếu bếp {label} chưa in được — món vẫn hiện trên màn bếp (KDS). "
                + "Kiểm tra máy in bếp nếu bếp cần phiếu giấy.");
    }

    /// <summary>
    /// Trừ (revert) / cộng lại số «đã báo bếp» cho các món của phiếu. Tìm dòng theo id trước; lưu nháp đã
    /// xóa-tạo lại dòng (id mới) thì tìm theo nhóm món trong đơn — trước đây tìm theo id không thấy, im lặng
    /// bỏ qua, món vẫn «đã báo» mà bếp chưa nhận. Trả về số dòng đã đổi.
    /// </summary>
    async Task<int> ShiftKitchenSentAsync(Guid storeId, Guid orderId, IReadOnlyCollection<KitchenLineRef> rows,
        bool revert, DateTime now, CancellationToken ct)
    {
        var ids = rows.Select(r => r.LineId).Distinct().ToList();
        var lines = await db.PosSaleOrderLines.AsTracking()
            .Where(l => l.StoreId == storeId && l.Deleted == null
                && (l.SaleOrderId == orderId || ids.Contains(l.Id)))
            .ToListAsync(ct);
        var touched = new HashSet<Guid>();
        var reSent = new List<PosSaleOrderLine>();
        foreach (var r in rows)
        {
            var left = r.Qty;
            var byId = lines.Where(l => l.Id == r.LineId);
            var byKey = r.Key == null
                ? Enumerable.Empty<PosSaleOrderLine>()
                : lines.Where(l => l.Id != r.LineId && l.SaleOrderId == orderId
                        && Controllers.PosSalesController.KitchenMergeKey(l) == r.Key)
                    // Trả lại: ưu tiên dòng phiên mới nhất (lệnh in hỏng là lượt báo gần nhất), không lấy nhầm phiên cũ.
                    .OrderByDescending(l => revert ? l.KitchenRound : 0)
                    .ThenByDescending(l => revert ? l.KitchenSentQty : l.Qty - l.KitchenSentQty);
            foreach (var line in byId.Concat(byKey))
            {
                if (left <= 0) break;
                var room = revert ? line.KitchenSentQty : line.Qty - line.KitchenSentQty;
                var take = Math.Min(left, room);
                if (take <= 0) continue;
                left -= take;
                touched.Add(line.Id);
                if (revert)
                {
                    PosKitchenKdsHelper.TakeSent(line, take);
                    // In hỏng trả món về «chưa báo»: bỏ luôn số phiên, lần báo lại được gán phiên mới.
                    if (line.KitchenSentQty <= 0)
                    {
                        line.KitchenSentAt = null;
                        line.KitchenRound = 0;
                    }
                }
                else
                {
                    line.KitchenSentQty += take;
                    line.KitchenSentAt ??= now;
                    PosKitchenKdsHelper.OnSent(line, line.KitchenSentQty - take);
                    reSent.Add(line);
                }
                line.UpdatedAt = now;
            }
        }
        if (reSent.Count > 0)
            PosKitchenKdsHelper.StampRound(lines.Where(l => l.SaleOrderId == orderId), reSent);
        return touched.Count;
    }

    /// <summary>In lại / báo in xong muộn lệnh đã trả món → đánh dấu «đã báo bếp» lại.</summary>
    async Task ReapplyKitchenLinesAsync(PosPrintJob job, CancellationToken ct)
    {
        if (!job.KitchenLinesReverted || job.KitchenLinesJson == null || job.ReferenceId is not Guid orderId) return;
        var won = await db.PosPrintJobs
            .Where(x => x.Id == job.Id && x.KitchenLinesReverted)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.KitchenLinesReverted, false), ct);
        if (won == 0) return;
        job.KitchenLinesReverted = false;
        var rows = ParseKitchenLines(job.KitchenLinesJson);
        var now = DateTime.UtcNow;
        await using var tx = db.Database.CurrentTransaction == null && Controllers.PosFloorOpGuard.IsPostgres(db)
            ? await db.Database.BeginTransactionAsync(ct)
            : null;
        await Controllers.PosFloorOpGuard.LockOrderRowsAsync(db, [orderId]);
        await ShiftKitchenSentAsync(job.StoreId, orderId, rows, revert: false, now, ct);
        var order = await db.PosSaleOrders.AsTracking().FirstOrDefaultAsync(o => o.Id == orderId, ct);
        if (order != null) Controllers.PosDraftLockHelper.BumpVersionOnly(order, now);
        await db.SaveChangesAsync(ct);
        if (tx != null) await tx.CommitAsync(ct);
        PosFloorRealtimeHelper.Notify(hubContext, job.StoreId, "kitchenSend", orderId: orderId,
            resourceId: order?.ServiceResourceId);
    }

    async Task ClearOrphanBusyPrintersAsync(Guid storeId, DateTime now, CancellationToken ct)
    {
        var busyIds = await db.PosStorePrinters
            .Where(p => p.StoreId == storeId && p.Deleted == null
                && p.HealthStatus == PosPrinterHealthStatus.Busy)
            .Select(p => p.Id)
            .ToListAsync(ct);
        if (busyIds.Count == 0) return;

        var activePrinterIds = await db.PosPrintJobs
            .Where(j => j.StoreId == storeId && j.Deleted == null
                && (j.Status == PosPrintJobStatus.Claimed
                    || j.Status == PosPrintJobStatus.Printing)
                && busyIds.Contains(j.PrinterId))
            .Select(j => j.PrinterId)
            .Distinct()
            .ToListAsync(ct);

        var orphanIds = busyIds.Except(activePrinterIds).ToList();
        if (orphanIds.Count == 0) return;

        var cleared = await db.PosStorePrinters
            .Where(p => orphanIds.Contains(p.Id))
            .ExecuteUpdateAsync(s => s
                .SetProperty(p => p.HealthStatus, PosPrinterHealthStatus.Online)
                .SetProperty(p => p.LastErrorMessage, (string?)null)
                .SetProperty(p => p.UpdatedAt, now), ct);
        if (cleared > 0)
            logger.LogWarning(
                "Cleared Busy on {Count} orphan printer(s) in store {StoreId}",
                cleared, storeId);
    }

    static List<Guid> ParsePrinterIds(string json)
    {
        try
        {
            return JsonSerializer.Deserialize<List<Guid>>(json) ?? [];
        }
        catch
        {
            return [];
        }
    }

    public static string StoreGroup(Guid storeId) => $"store_{storeId}";
    public static string AgentGroup(Guid storeId) => $"store_{storeId}_print_agents";
}
