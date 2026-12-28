using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Services;

internal static class PosKitchenKdsHelper
{
    public const string None = "none";
    public const string Queued = "queued";
    public const string Cooking = "cooking";
    public const string Ready = "ready";
    public const string Done = "done";
    public const string Voided = "voided";

    /// <summary>Số phần chưa mang ra: còn phải làm + đã làm xong đang chờ mang ra.</summary>
    public static decimal OpenQty(PosSaleOrderLine line) =>
        Math.Max(0, line.KitchenSentQty - line.KitchenDoneQty);

    /// <summary>Số phần bếp đã làm xong của dòng món, gồm cả phần đã mang ra.</summary>
    public static decimal CookedQty(PosSaleOrderLine line) =>
        CookedQty(line.KitchenPrepStatus, line.KitchenSentQty, line.KitchenDoneQty, line.KitchenCookedQty);

    public static decimal CookedQty(string? status, decimal sent, decimal done, decimal cooked)
    {
        sent = Math.Max(0, sent);
        // «Làm xong» / «Đã ra» là mọi phần đã báo — kể cả dòng có từ trước khi thêm cột KitchenCookedQty (cột = 0).
        if (Normalize(status) is Ready or Done) return sent;
        done = Math.Clamp(done, 0, sent);
        cooked = Math.Clamp(cooked, done, sent);
        // Trạng thái nói còn phải làm mà số đã làm xong phủ hết: bản máy chủ cũ vừa gọi lại món (không biết cột này).
        return cooked >= sent ? done : cooked;
    }

    /// <summary>Số phần bếp còn phải làm.</summary>
    public static decimal CookQty(PosSaleOrderLine line) =>
        Math.Max(0, line.KitchenSentQty) - CookedQty(line);

    static bool IsCooking(PosSaleOrderLine line) => Normalize(line.KitchenPrepStatus) == Cooking;

    /// <summary>
    /// Ghi số phần đã làm xong / đã mang ra rồi suy trạng thái cả dòng: mang ra hết → «Đã ra»; làm hết → «Làm xong» (chờ
    /// mang ra); còn phần phải làm → «Đang làm» nếu [cooking], không thì chờ làm.
    /// </summary>
    static void SetProgress(PosSaleOrderLine line, decimal cooked, decimal done, bool cooking)
    {
        var sent = Math.Max(0, line.KitchenSentQty);
        done = Math.Clamp(done, 0, sent);
        cooked = Math.Clamp(cooked, done, sent);
        line.KitchenDoneQty = done;
        line.KitchenCookedQty = cooked;
        line.KitchenPrepStatus = sent <= 0 ? None
            : done >= sent ? Done
            : cooked >= sent ? Ready
            : cooking ? Cooking : Queued;
    }

    /// <summary>
    /// Vừa báo bếp thêm (KitchenSentQty đã tăng). Phần mới gọi vào hàng chờ của bếp kể cả khi phần trước đã làm xong, đang
    /// chờ mang ra — trước đây dòng món giữ nguyên «chờ mang ra»: trạm bếp không thấy phần gọi thêm, màn Ra món bấm «Đã
    /// mang ra» thì đóng luôn phần chưa ai làm.
    /// </summary>
    /// <param name="sentBefore">Số đã báo trước lượt này.</param>
    public static void OnSent(PosSaleOrderLine line, decimal sentBefore)
    {
        var cooked = CookedQty(line.KitchenPrepStatus, sentBefore, line.KitchenDoneQty, line.KitchenCookedQty);
        // Phần mới gọi chưa làm — mốc «bếp xong» của lượt trước không còn đúng cho vé đang mở.
        line.KitchenDoneAt = null;
        SetProgress(line, cooked, line.KitchenDoneQty, IsCooking(line));
    }

    /// <summary>
    /// Bớt [qty] phần khỏi số đã báo bếp (in hỏng trả món về «chưa báo», tách món sang bill khác). Phần đã làm xong / đã
    /// mang ra ở lại dòng, trừ [cookedOut] / [doneOut] đi theo phần bị bớt.
    /// </summary>
    public static void TakeSent(PosSaleOrderLine line, decimal qty, decimal cookedOut = 0, decimal doneOut = 0)
    {
        var cooked = CookedQty(line); // tính theo số cũ
        var cooking = IsCooking(line);
        line.KitchenSentQty = Math.Max(0, line.KitchenSentQty - qty);
        SetProgress(line, cooked - cookedOut, line.KitchenDoneQty - doneOut, cooking);
    }

    /// <summary>
    /// Tách [sent] phần đã báo bếp của [from] sang dòng [to] (bill tách, món máy khác gọi thêm): phần đã mang ra, đã làm
    /// xong đi theo trước, trừ khỏi phần còn lại. Trước đây chỉ kẹp về số đã gửi: SL 4, xong 2, tách 2 → bill tách xong 2
    /// VÀ phần còn lại cũng xong 2, bếp bỏ sót 2 phần chưa nấu.
    /// </summary>
    public static void MoveSent(PosSaleOrderLine from, PosSaleOrderLine to, decimal sent)
    {
        var done = Math.Min(sent, Math.Max(0, from.KitchenDoneQty));
        var cooked = Math.Min(sent, CookedQty(from));
        to.KitchenSentQty = sent;
        to.KitchenDoneAt = done >= sent ? from.KitchenDoneAt : null;
        SetProgress(to, cooked, done, IsCooking(from));
        TakeSent(from, sent, cooked, done);
    }

    public readonly record struct KdsRow(decimal Sent, decimal Done, decimal Cooked, string? Status, DateTime? DoneAt)
    {
        public KdsRow(PosSaleOrderLine l)
            : this(l.KitchenSentQty, l.KitchenDoneQty, l.KitchenCookedQty, l.KitchenPrepStatus, l.KitchenDoneAt) { }
    }

    /// <summary>
    /// Tiến độ bếp của nhóm dòng cũ cùng nội dung món, chia lại cho các dòng dựng mới khi máy bán lưu đơn / thanh toán (giỏ
    /// không gửi trạng thái bếp). Giỏ báo thêm phần mới thì phần đó vào hàng chờ của bếp.
    /// </summary>
    public sealed class KdsProgress(IEnumerable<KdsRow> rows)
    {
        readonly List<KdsRow> _rows = rows.ToList();
        decimal? _cookedLeft, _doneLeft;

        /// <summary>Đọc lại cùng nhóm dòng lần sau (bếp có thể vừa bấm thêm) → giữ số lớn hơn.</summary>
        public KdsProgress Merge(KdsProgress later)
        {
            _cookedLeft = Math.Max(CookedLeft, later.CookedLeft);
            _doneLeft = Math.Max(DoneLeft, later.DoneLeft);
            _rows.AddRange(later._rows);
            return this;
        }

        decimal CookedLeft => _cookedLeft ??= _rows.Sum(r => CookedQty(r.Status, r.Sent, r.Done, r.Cooked));
        decimal DoneLeft => _doneLeft ??= _rows.Sum(r => r.Done);

        public void ApplyTo(PosSaleOrderLine line)
        {
            SetProgress(line, CookedLeft, DoneLeft, _rows.Any(r => Normalize(r.Status) == Cooking));
            _cookedLeft = CookedLeft - line.KitchenCookedQty;
            _doneLeft = DoneLeft - line.KitchenDoneQty;
            // Mốc «bếp xong» theo món: thiếu thì vé mất khỏi ngăn «Đã xong» và số liệu thời gian chế biến hôm nay.
            line.KitchenDoneAt = line.KitchenSentQty > 0 && CookQty(line) <= 0 ? _rows.Max(r => r.DoneAt) : null;
        }
    }

    /// <summary>
    /// Gán phiên order (Phiên 1, 2 gọi thêm…) cho các dòng vừa báo bếp lần đầu trong một lượt: phiên lớn nhất của
    /// đơn + 1, chung cho cả lượt. Máy chủ gán ở mọi đường báo (màn bán, sơ đồ bàn, QR, Tingee, online) — trước đây
    /// chỉ màn bán tự đánh số, món QR / sơ đồ ra phiên 0 rồi bị đánh số lại lệch thứ tự.
    /// </summary>
    public static int StampRound(IEnumerable<PosSaleOrderLine> orderLines, IEnumerable<PosSaleOrderLine> sentNow)
    {
        var fresh = sentNow.Where(l => l.KitchenRound <= 0 && l.KitchenSentQty > 0).Distinct().ToList();
        if (fresh.Count == 0) return 0;
        var next = orderLines.Where(l => l.Deleted == null)
            .Select(l => l.KitchenRound).DefaultIfEmpty(0).Max() + 1;
        foreach (var l in fresh) l.KitchenRound = next;
        return next;
    }

    /// <param name="seenSentQty">
    /// Số đã báo bếp mà màn bếp ĐANG HIỆN lúc bấm (null = app cũ không gửi). Bấm «Xong» chỉ đóng tới số đó: thu
    /// ngân vừa báo thêm (x2 → x3) mà màn bếp chưa kịp tải lại thì phần mới gọi vẫn nằm lại trên màn, không bị
    /// đóng theo — trước đây đóng hết theo số trên máy chủ, phần gọi thêm không ai làm. Món chờ mang ra hiện số phần đã
    /// làm xong → «Đã mang ra» chỉ đóng tới phần đó.
    /// </param>
    /// <param name="keepCookedQty">
    /// Gọi lại món vừa bấm «Làm xong»: số phần đã xong TRƯỚC lần bấm đó — giữ lại ở chỗ chờ mang ra, chỉ phần vừa bấm quay
    /// về bếp. Null (app cũ) = làm lại mọi phần chưa mang ra.
    /// </param>
    /// <param name="cookOnly">
    /// Trạm không dùng bước Ra món bấm xong phần đang làm: phần khác của cùng món đang chờ ở màn Ra món vẫn nằm đó.
    /// </param>
    public static void ApplyStatus(PosSaleOrderLine line, string status, decimal? seenSentQty = null,
        decimal? keepCookedQty = null, bool cookOnly = false)
    {
        status = Normalize(status);
        if (status is not (Queued or Cooking or Ready or Done)) return;
        var sent = line.KitchenSentQty;
        if (sent <= 0)
        {
            SetProgress(line, 0, 0, false);
            return;
        }
        if (status == Done)
        {
            Bump(line, seenSentQty, cookOnly);
            return;
        }
        var cooked = CookedQty(line);
        var done = line.KitchenDoneQty;
        if (status == Ready)
        {
            // Khách gọi thêm trong lúc bếp làm: chỉ phần bếp đã thấy là xong, phần mới ở lại hàng chờ.
            SetProgress(line, Math.Max(cooked, Seen(line, seenSentQty)), done, false);
            return;
        }
        if (keepCookedQty is decimal keep)
        {
            cooked = Math.Clamp(keep, 0, cooked);
            done = Math.Min(done, cooked);
        }
        else if (cooked >= sent)
        {
            // Không còn phần phải làm mà bếp kéo về «Đang làm»: làm lại phần chưa mang ra; đã mang ra hết thì lùi 0,001
            // để vé hiện lại.
            if (done >= sent) done = Math.Max(0, sent - 0.001m);
            cooked = done;
        }
        SetProgress(line, cooked, done, status == Cooking);
    }

    static decimal Seen(PosSaleOrderLine line, decimal? seenSentQty) =>
        seenSentQty is decimal q ? Math.Clamp(q, 0, line.KitchenSentQty) : line.KitchenSentQty;

    /// <summary>Đóng món tới số [seenSentQty] màn bếp đang hiện (null = cả dòng). Xem <see cref="ApplyStatus"/>.</summary>
    public static void Bump(PosSaleOrderLine line, decimal? seenSentQty = null, bool cookOnly = false)
    {
        if (line.KitchenSentQty <= 0) return;
        var cooked = CookedQty(line);
        var seen = Seen(line, seenSentQty);
        if (seen > cooked)
        {
            // Gồm cả phần bếp đang làm. Phần gọi thêm mà màn chưa kịp thấy quay về hàng chờ.
            SetProgress(line, seen, cookOnly ? line.KitchenDoneQty + (seen - cooked) : seen, false);
        }
        else if (!cookOnly)
        {
            // Mang ra phần đã làm xong; phần bếp đang làm giữ nguyên.
            SetProgress(line, cooked, Math.Max(line.KitchenDoneQty, seen), IsCooking(line));
        }
    }

    /// <summary>
    /// Đơn vừa thanh toán. Đơn CÓ BÀN (ăn xong mới trả): đóng vé còn treo như trước, không chờ bếp bấm Xong.
    /// Đơn KHÔNG gắn bàn (bán tại quầy, đơn online — thu tiền trước, làm sau): GIỮ vé trên màn bếp tới khi bếp bấm
    /// Xong; trước đây vé biến mất ngay lúc thu tiền khi bếp chưa làm. Đơn bán lúc mất mạng gửi lên sau thì món
    /// đã giao từ lâu → đóng luôn.
    /// </summary>
    public static void OnOrderPaid(PosSaleOrder order, IEnumerable<PosSaleOrderLine> lines, bool offlineSync = false)
    {
        var hasTable = order.ServiceResourceId != null || order.ResourceSessionId != null;
        if (hasTable || offlineSync || order.OfflineNo != null)
        {
            CloseOpenOnPaid(lines);
            return;
        }
        foreach (var line in lines)
        {
            if (line.Deleted != null || OpenQty(line) <= 0) continue;
            // Dòng vừa tạo kèm «đã báo bếp» còn trạng thái trống → đưa vào hàng chờ của màn bếp.
            if (Normalize(line.KitchenPrepStatus) == None)
                line.KitchenPrepStatus = Queued;
        }
    }

    /// <summary>Đóng phiếu KDS còn treo (không chờ bếp bấm Xong).</summary>
    public static void CloseOpenOnPaid(IEnumerable<PosSaleOrderLine> lines)
    {
        foreach (var line in lines)
        {
            if (line.Deleted != null) continue;
            Bump(line);
        }
    }

    /// <summary>
    /// Số phần bếp VỪA làm xong ở lượt bấm này ([cookedBefore] = <see cref="CookedQty(PosSaleOrderLine)"/> trước khi bấm)
    /// — số để báo phục vụ mang ra. Khách gọi thêm 1 khi 2 phần trước đã xong thì là 1, không phải 3.
    /// </summary>
    public static decimal NewlyCookedQty(PosSaleOrderLine line, decimal cookedBefore)
    {
        var added = CookedQty(line) - cookedBefore;
        if (added <= 0) return 0;
        // Món đã xong được mở lại để làm lại (ApplyStatus lùi 0,001 cho vé hiện lại): xong lần nữa là cả món.
        return added < 0.01m ? line.KitchenSentQty : added;
    }

    public static void Recall(PosSaleOrderLine line)
    {
        if (line.KitchenSentQty <= 0) return;
        SetProgress(line, 0, 0, false);
        line.KitchenDoneAt = null;
    }

    /// <summary>
    /// Món đã báo vừa thêm topping / ghi chú: phần đã làm xong mà chưa mang ra quay về bếp làm bổ sung; không còn phần nào
    /// phải làm thì mở lại cả món. Trước đây chỉ mở lại món đã đóng — món đang chờ mang ra không lên trạm bếp, phần bổ sung
    /// không ai làm.
    /// </summary>
    public static void OnAddOn(PosSaleOrderLine line)
    {
        if (CookQty(line) <= 0) Recall(line);
        else SetProgress(line, line.KitchenDoneQty, line.KitchenDoneQty, IsCooking(line));
    }

    /// <summary>
    /// Ghi mốc «bếp làm xong» sau thao tác trên KDS: món vừa sang Làm xong / Ra món mà chưa có mốc thì ghi
    /// [now] (bước Ra món → Đã mang ra giữ mốc lúc bếp làm xong); món quay lại chờ / đang làm thì xóa mốc.
    /// Chỉ gọi từ thao tác của bếp — đóng vé do thanh toán không phải thời gian chế biến.
    /// </summary>
    public static void StampKitchenDone(PosSaleOrderLine line, DateTime now)
    {
        var s = Normalize(line.KitchenPrepStatus);
        if (line.KitchenSentQty > 0 && s is Ready or Done)
            line.KitchenDoneAt ??= now;
        else
            line.KitchenDoneAt = null;
    }

    public const string DineIn = "dine_in";
    public const string Takeaway = "takeaway";
    public const string Delivery = "delivery";
    public const string QrTable = "qr";
    public const string Online = "online";

    /// <summary>
    /// Loại đơn hiện trên vé bếp: giao hàng → «Giao hàng»; đơn online (QR online / kênh có «online») → «Online»;
    /// khách tự gọi bằng QR tại bàn → «QR»; có bàn → «Tại bàn»; còn lại (bán tại quầy) → «Mang về».
    /// </summary>
    public static string OrderType(bool isDelivery, string? channel, bool hasTable)
    {
        var c = (channel ?? "").Trim().ToLowerInvariant();
        if (isDelivery || c.Contains("giao hàng") || c.Contains("delivery")
            || c.Contains("grab") || c.Contains("shopeefood") || c.Contains("be food"))
            return Delivery;
        if (c.Contains("online")) return Online;
        if (c.StartsWith("qr")) return QrTable;
        return hasTable ? DineIn : Takeaway;
    }

    public static string MergeStatus(IEnumerable<string?> statuses, bool hasOpen)
    {
        if (!hasOpen) return Done;
        var set = new HashSet<string>(
            statuses.Select(Normalize).Where(s => s.Length > 0),
            StringComparer.OrdinalIgnoreCase);
        if (set.Contains(Cooking)) return Cooking;
        if (set.Contains(Ready)) return Ready;
        if (set.Contains(Queued)) return Queued;
        return Queued;
    }

    public static string Normalize(string? raw)
    {
        var s = (raw ?? "").Trim().ToLowerInvariant();
        return s switch
        {
            Cooking or "cook" or "doing" => Cooking,
            Ready or "plated" => Ready,
            Done or "bump" or "bumped" => Done,
            Voided or "void" or "cancel" or "cancelled" => Voided,
            Queued or "new" => Queued,
            None or "" => None,
            _ => s,
        };
    }
}
