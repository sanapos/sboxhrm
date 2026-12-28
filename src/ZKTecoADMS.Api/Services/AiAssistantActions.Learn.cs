using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Services;

/// <summary>Dạy trợ lý bằng lời («ts là trà sữa») và tự học tên gọi riêng khi người dùng xác nhận phiếu — xem <see cref="AiStoreLearning"/>.</summary>
public sealed partial class AiAssistantActions
{
    static readonly Def[] LearnDefs =
    [
        new("propose_remember", "AIGemini", 'E', false,
            "GHI NHỚ điều người dùng DẠY cho trợ lý, dùng cho cả cửa hàng: tên gọi riêng của một món (kèm product_id từ find_products) "
            + "hoặc quy định / thói quen của cửa hàng. Không ghi mật khẩu, lương, giấy tờ, số liệu đổi hằng ngày.",
            new()
            {
                ["phrase"] = ("STRING", "Tên người ta hay gọi («ts») hoặc chủ đề ngắn («Khách sỉ»)"),
                ["meaning"] = ("STRING", "Hiểu là gì / nội dung cần nhớ, một câu"),
                ["product_id"] = ("STRING", "Id món mà tên gọi này chỉ tới (find_products) — chỉ khi dạy tên gọi của một món"),
            }, ["phrase", "meaning"]),
    ];

    async Task<Pending> RememberProposalAsync(Ctx c, Dictionary<string, object?> a, CancellationToken ct)
    {
        var phrase = S(a, "phrase") ?? throw new ActionError("Thiếu tên gọi / chủ đề cần nhớ.");
        var meaning = S(a, "meaning") ?? throw new ActionError("Thiếu nội dung cần nhớ.");
        if (AiStoreLearning.Sensitive(phrase + " " + meaning))
            throw new ActionError("Không ghi nhớ mật khẩu, giấy tờ, lương của ai — mọi người dùng trợ lý của cửa hàng đều hỏi ra được.");
        var productId = G(a, "product_id");
        var product = productId is Guid pid ? (await ProductsAsync(c, [pid], ct))[pid].Name : null;
        return New(c, "remember", "Ghi nhớ mới",
        [
            new(product != null ? "Khi nghe" : "Về", phrase),
            new("Hiểu là", product ?? meaning),
            new("Dùng cho", "Cả cửa hàng"),
        ], "POST", "/api/ai/assistant/memories", new { phrase, meaning = product ?? meaning, productId, source = "taught" }, "AIGemini");
    }

    /// <summary>
    /// Phiếu có món người dùng gọi bằng tên riêng → ghi kèm vào phiếu, bấm Xác nhận mới nhớ. AI chỉ được nêu tên có thật trong lời người
    /// dùng (hoặc chữ trên đơn vừa đọc) — tên AI tự nghĩ ra bị bỏ.
    /// </summary>
    async Task<Pending> WithLearningAsync(Pending p, Ctx c, Dictionary<string, object?> a, CancellationToken ct)
    {
        if (a.GetValueOrDefault("items") is not JsonElement { ValueKind: JsonValueKind.Array } items) return p;
        var said = " " + AiStoreLearning.WordsOf(c.Said + " " + c.Prompt) + " ";
        var calls = items.EnumerateArray().Where(i => i.ValueKind == JsonValueKind.Object)
            .Select(i => (Name: i.TryGetProperty("said_as", out var s) && s.ValueKind == JsonValueKind.String ? s.GetString()!.Trim() : "",
                Id: i.TryGetProperty("product_id", out var id) && id.ValueKind == JsonValueKind.String && Guid.TryParse(id.GetString(), out var g) ? g : Guid.Empty))
            .Where(x => x.Name.Length > 1 && x.Id != Guid.Empty && AiStoreLearning.KeyOf(x.Name) is { Length: > 1 } k && said.Contains(" " + k + " ", StringComparison.Ordinal))
            .DistinctBy(x => AiStoreLearning.KeyOf(x.Name)).Take(20).ToList();
        if (calls.Count == 0) return p;
        try
        {
            var names = await db.PosProducts.AsNoTracking()
                .Where(x => x.StoreId == c.StoreId && x.Deleted == null)
                .Select(x => new { x.Id, x.Name }).ToListAsync(ct);
            var learn = calls
                .Select(x => (x.Name, Product: names.FirstOrDefault(n => n.Id == x.Id)))
                .Where(x => x.Product != null
                            && AiStoreLearning.WorthLearning(x.Name, x.Product.Name, names.Where(n => n.Id != x.Product.Id).Select(n => n.Name)))
                .Select(x => new AiStoreLearning.Learn(x.Name, x.Product!.Id, x.Product.Name)).ToList();
            if (learn.Count == 0) return p;
            var known = (await AiStoreLearning.LoadAsync(db, cache, c.StoreId, ct)).Memories;
            var fresh = learn.Where(l => AiStoreLearning.ProductExactly(known, l.Phrase) != l.ProductId).ToList();
            // Chỉ báo khi có điều mới; tên đã biết thì chỉ cộng thêm số lần dùng.
            return p with
            {
                Learn = learn,
                Lines = fresh.Count == 0 ? p.Lines : [.. p.Lines, new("Trợ lý sẽ nhớ", string.Join("; ", fresh.Select(l => $"«{l.Phrase}» = {l.ProductName}")))],
            };
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogDebug(ex, "Không xét được tên gọi riêng trong phiếu");
            return p;
        }
    }
}
