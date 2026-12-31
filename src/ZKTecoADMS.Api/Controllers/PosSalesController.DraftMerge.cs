using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosSalesController
{
    /// <summary>Một dòng trong bản giỏ máy bán nhận từ server lần đồng bộ gần nhất (nền để gộp 3 chiều).</summary>
    /// <param name="KitchenSentQty">Số đã báo bếp máy thấy lúc đồng bộ (null = app cũ không gửi).</param>
    /// <param name="DiscountPercent">Mức giảm % của dòng lúc đồng bộ; 0 = không giảm theo % (null = app cũ không gửi).</param>
    public record BaseLineDto(
        Guid? Id, Guid ProductId, Guid? VariantId, string? ToppingsJson, string? LineNote, decimal Qty,
        decimal? KitchenSentQty = null, string? KitchenSentContent = null, Guid? UnitId = null,
        decimal? DiscountPercent = null);

    public record DraftMergeResult(List<SaleLineDto> Lines, int MergedKeys);

    public const string StaleCartBeforePayMessage =
        "Món trên bàn vừa thay đổi ở máy khác — kiểm tra lại giỏ trước khi thanh toán";

    /// <summary>
    /// Gộp 3 chiều giỏ máy bán với đơn trên server, theo nhóm món (SP + biến thể + topping + ghi chú):
    /// B = giỏ lúc máy đồng bộ gần nhất, C = giỏ máy gửi lên, S = đơn hiện trên server.
    /// S == B (không ai khác sửa) hoặc S == C (lần lưu trước của chính máy này đã vào, chỉ mất phản hồi)
    /// → lấy C như cũ. Còn lại → S + (C − B): giữ phần máy khác / báo bếp vừa thêm, cộng phần máy này
    /// đổi. Trước đây luôn lấy C → máy cầm giỏ cũ lưu đè làm mất món máy khác vừa gọi.
    /// baseLines null (app cũ) → không gộp.
    /// </summary>
    public static DraftMergeResult MergeDraftLines(
        List<SaleLineDto> client, List<BaseLineDto>? baseLines, IReadOnlyList<PosSaleOrderLine> server)
    {
        if (baseLines == null) return new(client, 0);

        // Khóa gồm ĐƠN VỊ TÍNH: trước đây máy A có 1 thùng, máy B thêm 1 lon → gộp thành 2 thùng (cộng số lượng
        // khác đơn vị). Dòng nền có Id lấy đơn vị của dòng server; app cũ không gửi đơn vị → nhóm «không đơn vị».
        static string Key(Guid productId, Guid? variantId, string? toppingsJson, string? lineNote, Guid? unitId) =>
            KitchenMergeKey(productId, variantId, toppingsJson, lineNote) + "|u:" + (unitId?.ToString("N") ?? "");

        // Cùng một món có dòng đang giảm 10%, có dòng không giảm → đếm riêng từng mức, để món máy khác (khách quét QR) gọi thêm
        // không nhập vào dòng đang giảm. App cũ không gửi % thì chỉ đếm theo món; món tính giờ cũng vậy — tách thành hai dòng là
        // tính tiền phòng hai lần.
        var rated = client.TrueForAll(l => l.DiscountPercent != null) && baseLines.TrueForAll(l => l.DiscountPercent != null);
        var timed = client.Where(l => l.ServiceStartedAt != null).Select(l => l.ProductId)
            .Concat(server.Where(l => l.ServiceStartedAt != null).Select(l => l.ProductId))
            .ToHashSet();
        decimal RateOf(Guid productId, decimal? percent) =>
            rated && !timed.Contains(productId) ? PosOrderDiscountHelper.Rate(percent ?? 0) ?? 0 : 0;

        // So theo số đã lưu: máy bán nhớ 0,1 thành 0,09999999999999998 thì không phải là máy khác vừa sửa — trước đây món đã xóa
        // bị thêm lại với số lượng 1e-17 (ghi xuống thành dòng số 0) hoặc bị báo oan lúc thu tiền.
        var counts = new Dictionary<string, Dictionary<decimal, (decimal B, decimal C, decimal S)>>();
        void Count(string key, decimal rate, decimal b = 0, decimal c = 0, decimal s = 0)
        {
            if (!counts.TryGetValue(key, out var rates)) counts[key] = rates = [];
            var q = rates.GetValueOrDefault(rate);
            rates[rate] = (q.B + b, q.C + c, q.S + s);
        }
        foreach (var l in server)
            Count(Key(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.UnitId), RateOf(l.ProductId, l.DiscountPercent), s: l.Qty);
        foreach (var l in client)
            Count(Key(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.UnitId), RateOf(l.ProductId, l.DiscountPercent), c: PosQtyRules.Stored(l.Qty));
        var serverById = server.ToDictionary(l => l.Id);
        foreach (var l in baseLines)
        {
            // Ưu tiên khóa của dòng trên server (cùng Id) — chuỗi topping máy gửi lại có thể lệch định dạng.
            var key = l.Id is Guid id && serverById.TryGetValue(id, out var row)
                ? Key(row.ProductId, row.VariantId, row.ToppingsJson, row.LineNote, row.UnitId)
                : Key(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.UnitId);
            Count(key, RateOf(l.ProductId, l.DiscountPercent), b: PosQtyRules.Stored(l.Qty));
        }

        var result = client.ToList();
        var merged = 0;
        foreach (var (key, rates) in counts)
        {
            if (rates.Values.All(q => q.S == q.B) || rates.Values.All(q => q.S == q.C)) continue;
            var cq = rates.Values.Sum(q => q.C);
            var delta = Math.Max(0, cq + rates.Values.Sum(q => q.S - q.B)) - cq;
            if (delta == 0) continue;
            merged++;
            // Máy khác thêm / bớt ở mức giảm nào thì đổi dòng mức đó; mức đó máy này không còn (vừa đổi mức) thì bớt ở dòng khác.
            foreach (var (rate, q) in rates)
                delta -= Change(key, rate, Math.Clamp(q.S - q.B, Math.Min(delta, 0), Math.Max(delta, 0)));
            Change(key, null, delta);
        }
        return new(result, merged);

        // Thêm / bớt số lượng một món trong giỏ đang gộp, ở mức giảm rate (null = mức nào cũng được). Trả về phần đã đổi được.
        decimal Change(string key, decimal? rate, decimal change)
        {
            if (change == 0) return 0;
            var delta = change;
            var idx = Enumerable.Range(0, result.Count)
                .Where(i => result[i] is var l && Key(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.UnitId) == key
                    && (rate == null || RateOf(l.ProductId, l.DiscountPercent) == rate))
                .ToList();
            var rows = server
                .Where(l => Key(l.ProductId, l.VariantId, l.ToppingsJson, l.LineNote, l.UnitId) == key
                    && (rate == null || RateOf(l.ProductId, l.DiscountPercent) == rate))
                .ToList();
            // Phần máy khác gọi thêm chỉ cộng vào dòng CHƯA báo bếp của máy này. Cộng vào dòng đã báo (phiên 1)
            // thì món gọi thêm ở phiên 2 bị gộp vào phiên 1 — chép dòng server riêng, giữ phiên của nó.
            var unsentIdx = idx.Where(i => (result[i].KitchenSentQty ?? 0) <= 0).ToList();
            if (delta > 0 && unsentIdx.Count > 0)
            {
                var last = unsentIdx[^1];
                result[last] = WithQty(result[last], result[last].Qty + delta);
                delta = 0;
            }
            else if (delta > 0 && idx.Count > 0)
            {
                // Dòng server có phiên máy này chưa có là phần máy khác vừa thêm — lấy trước.
                var clientRounds = idx.Select(i => result[i].KitchenRound ?? 0).ToHashSet();
                foreach (var row in rows
                             .OrderBy(l => clientRounds.Contains(l.KitchenRound))
                             .ThenByDescending(l => l.KitchenRound))
                {
                    if (delta <= 0) break;
                    var take = Math.Min(delta, row.Qty);
                    delta -= take;
                    // Phần lấy ra coi là phần chưa báo trước — không nhận nhầm «đã báo» cho món máy khác vừa thêm.
                    var sent = Math.Max(0, take - Math.Max(0, row.Qty - row.KitchenSentQty));
                    result.Add(LineDtoFromRow(row, take) with
                    {
                        KitchenSentQty = sent,
                        KitchenRound = sent > 0 ? row.KitchenRound : 0,
                        KitchenSentContent = sent > 0 ? row.KitchenSentContent : null,
                    });
                }
                if (delta > 0)
                {
                    var last = idx[^1];
                    result[last] = WithQty(result[last], result[last].Qty + delta);
                    delta = 0;
                }
            }
            else if (delta > 0)
            {
                // Máy này chưa có món đó → chép dòng server (giữ giá, đã báo bếp, nhân viên…).
                foreach (var row in rows)
                {
                    if (delta <= 0) break;
                    var take = Math.Min(delta, row.Qty);
                    delta -= take;
                    result.Add(LineDtoFromRow(row, take));
                }
            }
            else if (delta < 0)
            {
                for (var j = idx.Count - 1; j >= 0 && delta < 0; j--)
                {
                    var i = idx[j];
                    var take = Math.Min(-delta, result[i].Qty);
                    delta += take;
                    result[i] = WithQty(result[i], result[i].Qty - take);
                }
                result.RemoveAll(l => l.Qty <= 0);
            }
            return change - delta;
        }
    }

    /// <summary>
    /// Giỏ máy bán gửi, đã bỏ phần dư số thực và các dòng về 0 (món vừa bớt hết). Dịch vụ tính giờ đang 0 giờ vẫn giữ dòng.
    /// </summary>
    async Task<List<SaleLineDto>> CleanQtyAsync(Guid storeId, List<SaleLineDto>? lines)
    {
        var clean = (lines ?? []).ConvertAll(l => l with { Qty = PosQtyRules.Clean(l.Qty) });
        var empty = clean.Where(l => l.Qty == 0).Select(l => l.ProductId).ToList();
        if (empty.Count == 0) return clean;
        var timed = await PosSaleStockHelper.TimedServiceIdsAsync(dbContext, storeId, empty);
        clean.RemoveAll(l => l.Qty == 0 && !timed.Contains(l.ProductId));
        return clean;
    }

    /// <summary>Đổi số lượng một dòng máy bán gửi: dòng giảm theo % thì tiền giảm đổi theo.</summary>
    static SaleLineDto WithQty(SaleLineDto line, decimal qty)
    {
        if (line.DiscountPercent is not > 0 || line.UnitPrice is not { } price) return line with { Qty = qty };
        var each = price + ToppingExtraPerUnit(line.ToppingsJson);
        return line with
        {
            Qty = qty,
            DiscountAmount = PosLineDiscountHelper.On(line.DiscountPercent, line.DiscountAmount, each * line.Qty, each * qty),
        };
    }

    /// <summary>Món có trong kết quả gộp nhiều hơn giỏ máy gửi (máy khác vừa thêm) — «Tên x2; Tên2 x1».</summary>
    internal static string DescribeRemoteExtras(
        List<SaleLineDto> client, List<SaleLineDto> merged, IReadOnlyList<PosSaleOrderLine> server)
    {
        static (Guid, Guid?, Guid?) K(Guid p, Guid? v, Guid? u) => (p, v, u);
        var c = client.GroupBy(l => K(l.ProductId, l.VariantId, l.UnitId)).ToDictionary(g => g.Key, g => g.Sum(x => x.Qty));
        var parts = new List<string>();
        foreach (var g in merged.GroupBy(l => K(l.ProductId, l.VariantId, l.UnitId)))
        {
            var extra = g.Sum(x => x.Qty) - c.GetValueOrDefault(g.Key);
            if (extra <= 0) continue;
            var name = server.FirstOrDefault(r => r.ProductId == g.Key.Item1 && r.VariantId == g.Key.Item2)?.ProductName
                ?? "Món";
            parts.Add($"{name} x{extra:0.##}");
        }
        var text = string.Join("; ", parts);
        return text.Length > 300 ? text[..300] + "…" : text;
    }

    static SaleLineDto LineDtoFromRow(PosSaleOrderLine row, decimal qty) => new(
        row.ProductId, qty, row.UnitId, row.UnitPrice, row.VariantId,
        DiscountAmount: row.Qty > 0 ? Math.Round(row.DiscountAmount * qty / row.Qty, 0) : 0,
        LineNote: row.LineNote,
        DurationMinutes: row.DurationMinutes,
        BillableMinutes: row.BillableMinutes,
        ServiceStartedAt: row.ServiceStartedAt,
        ServiceEndedAt: row.ServiceEndedAt,
        AssignedEmployeeId: row.AssignedEmployeeId,
        KitchenSentQty: Math.Min(row.KitchenSentQty, qty),
        ToppingsJson: row.ToppingsJson,
        StaffAssignments: PosStaffCommissionHelper.ParseAssignments(row.StaffAssignmentsJson) is { Count: > 0 } staff
            ? staff
            : null,
        ServicePausedAt: row.ServicePausedAt,
        ServicePauseMinutes: row.ServicePauseMinutes,
        KitchenRound: row.KitchenRound,
        KitchenSentContent: row.KitchenSentContent,
        DiscountPercent: row.DiscountPercent ?? 0);
}
