using System.Text;
using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Trợ lý học riêng từng cửa hàng, ba nguồn:
///  1. Người có quyền dạy thẳng («ts là trà sữa», «nhớ giúp khách sỉ giảm 10%») hoặc nhập ở Thiết lập › Trợ lý AI;
///  2. Tự học khi người dùng bấm Xác nhận một phiếu mà họ gọi món bằng tên khác tên trong danh mục;
///  3. Người dùng chấm câu trả lời đúng / chưa đúng — câu tương tự lần sau được nhắc nên xem báo cáo nào.
/// Đây là dữ liệu nạp vào lời dặn, không phải huấn luyện lại mô hình: sửa / xóa một dòng là có hiệu lực ngay.
/// </summary>
public static partial class AiStoreLearning
{
    public const string Alias = "alias", Fact = "fact", Active = "active", PendingStatus = "pending";
    /// <summary>Mỗi cửa hàng tối đa bấy nhiêu điều (chỉ phần liên quan nhất vào lời dặn).</summary>
    public const int MaxPerStore = 500;
    const int MaxAliasInPrompt = 60, MaxFactChars = 2500;

    public sealed record Memory(Guid Id, string Kind, string Phrase, string Key, string Meaning, Guid? TargetId, int UseCount);

    /// <param name="Reports">Mã các báo cáo đã dùng để trả lời.</param>
    public sealed record Rated(string Question, string Key, bool Good, string[] Reports);

    public sealed record Knowledge(List<Memory> Memories, List<Rated> Answers)
    {
        public static readonly Knowledge Empty = new([], []);
    }

    /// <summary>Tên gọi người dùng vừa dùng cho một mặt hàng — lưu khi họ bấm Xác nhận phiếu.</summary>
    public sealed record Learn(string Phrase, Guid ProductId, string ProductName);

    /// <summary>Khóa so tên gọi: bỏ dấu, chữ thường, bỏ dấu câu và khoảng trắng thừa — «Nâu  đá!» = «nau da».</summary>
    public static string KeyOf(string? text) => Cut(WordsOf(text), 200);

    internal static string WordsOf(string? text) => string.Join(' ', WordRe().Matches(VnSearch.FoldText(text)).Select(m => m.Value));

    static string CacheKey(Guid storeId) => "ai-learn:" + storeId;

    /// <summary>Có thay đổi → câu hỏi kế tiếp thấy ngay (cả từ vựng giọng nói).</summary>
    public static void Forget(IMemoryCache cache, Guid storeId)
    {
        cache.Remove(CacheKey(storeId));
        cache.Remove("ai-vocab:" + storeId);
        NewAnswers(cache, storeId);
    }

    static string StampKey(Guid storeId) => "ai-learn-stamp:" + storeId;

    /// <summary>Dấu của những điều trợ lý đang biết — nằm trong khóa câu trả lời lưu tạm, nên vừa dạy / sửa hồ sơ là không trả câu cũ nữa.</summary>
    public static string Stamp(IMemoryCache cache, Guid storeId) => cache.TryGetValue(StampKey(storeId), out string? s) && s != null ? s : "0";

    /// <summary>Bỏ mọi câu trả lời đang lưu tạm của cửa hàng. Giữ lâu hơn thời gian lưu câu trả lời (3 phút) là đủ.</summary>
    public static void NewAnswers(IMemoryCache cache, Guid storeId) =>
        cache.Set(StampKey(storeId), Guid.NewGuid().ToString("N")[..8],
            new MemoryCacheEntryOptions { AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(15), Size = 1 });

    public static async Task<Knowledge> LoadAsync(ZKTecoDbContext db, IMemoryCache cache, Guid storeId, CancellationToken ct)
    {
        if (cache.TryGetValue(CacheKey(storeId), out Knowledge? hit) && hit != null) return hit;
        Knowledge k;
        try
        {
            var memories = await db.AiStoreMemories.AsNoTracking()
                .Where(m => m.StoreId == storeId && m.Status == Active)
                .OrderByDescending(m => m.UseCount).ThenByDescending(m => m.UpdatedAt ?? m.CreatedAt)
                .Select(m => new Memory(m.Id, m.Kind, m.Phrase, m.Key, m.Meaning, m.TargetId, m.UseCount))
                .Take(MaxPerStore).ToListAsync(ct);
            var rated = await db.AiAnswerFeedbacks.AsNoTracking()
                .Where(f => f.StoreId == storeId && f.Provider != "sbox" && f.Rating != 0)
                .OrderByDescending(f => f.UpdatedAt ?? f.CreatedAt)
                .Select(f => new { f.Question, f.QuestionKey, f.Rating, f.Reports }).Take(300).ToListAsync(ct);
            k = new Knowledge(memories, rated.Select(f => new Rated(f.Question, f.QuestionKey, f.Rating > 0,
                f.Reports.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))).ToList());
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            // Bảng chưa có (chưa chạy patch) → coi như chưa học gì.
            return Knowledge.Empty;
        }
        cache.Set(CacheKey(storeId), k, new MemoryCacheEntryOptions { AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(10), Size = 1 });
        return k;
    }

    /// <summary>Các mặt hàng mà câu tìm nhắc tới bằng tên gọi riêng — khớp nguyên từ («ts» không trúng «its»).</summary>
    public static HashSet<Guid> ProductsCalled(IEnumerable<Memory> memories, string? text)
    {
        var q = " " + KeyOf(text) + " ";
        return q.Length < 4 ? [] : memories
            .Where(m => m is { Kind: Alias, TargetId: not null } && m.Key.Length > 0 && q.Contains(" " + m.Key + " ", StringComparison.Ordinal))
            .Select(m => m.TargetId!.Value).ToHashSet();
    }

    /// <summary>Mặt hàng có tên gọi riêng trùng hẳn <paramref name="text"/> (đọc đơn từ ảnh: không chắc thì không chọn hộ).</summary>
    public static Guid? ProductExactly(IEnumerable<Memory> memories, string? text)
    {
        var key = KeyOf(text);
        return key.Length == 0 ? null : memories.FirstOrDefault(m => m.Kind == Alias && m.TargetId != null && m.Key == key)?.TargetId;
    }

    // ── Lời dặn ──────────────────────────────────────────────────────────────

    /// <summary>Phần nạp vào lời dặn của AI: điều liên quan tới câu hỏi đứng trước, rồi điều hay dùng nhất. Trống = chưa học gì.</summary>
    public static string PromptBlock(Knowledge k, string question)
    {
        var words = Words(question);
        int Near(Memory m) => Words(m.Phrase).Count(words.Contains);
        var sb = new StringBuilder();
        var aliases = k.Memories.Where(m => m.Kind == Alias).OrderByDescending(Near).ThenByDescending(m => m.UseCount).Take(MaxAliasInPrompt).ToList();
        if (aliases.Count > 0)
            sb.AppendLine("- Tên gọi riêng của món (người nói bên trái, tên trong danh mục bên phải): "
                          + string.Join("; ", aliases.Select(m => $"«{m.Phrase}» = {m.Meaning}")));
        var left = MaxFactChars;
        foreach (var m in k.Memories.Where(m => m.Kind == Fact)
                     .OrderByDescending(m => Near(m) + Words(m.Meaning).Count(words.Contains)).ThenByDescending(m => m.UseCount))
        {
            var line = $"- {m.Phrase}: {m.Meaning}";
            if ((left -= line.Length) < 0) break;
            sb.AppendLine(line);
        }
        foreach (var a in Similar(k.Answers, question))
        {
            var by = a.Reports.Length > 0 ? " khi xem " + string.Join(", ", a.Reports.Select(r => $"báo cáo {r}")) : "";
            sb.AppendLine(a.Good
                ? $"- Câu gần giống «{a.Question}» đã được người dùng chấm ĐÚNG{by}."
                : $"- Câu gần giống «{a.Question}» từng bị chấm SAI{by} — kiểm lại kỳ, cách hiểu câu hỏi, thử báo cáo khác cho đúng ý.");
        }
        return sb.Length == 0 ? "" :
            "=== ĐIỀU CỬA HÀNG ĐÃ DẠY (dùng để hiểu đúng ý; doanh thu, công nợ, tồn kho… vẫn PHẢI lấy từ báo cáo, không lấy số ở đây) ===\n"
            + sb.ToString().TrimEnd();
    }

    /// <summary>Câu đã chấm giống câu đang hỏi (trùng từ 60% số từ), giống nhất trước, tối đa 3.</summary>
    internal static List<Rated> Similar(IEnumerable<Rated> answers, string question)
    {
        var q = Words(question);
        if (q.Count < 2) return [];
        return answers.Select(a => (a, s: Overlap(q, Words(a.Question)))).Where(x => x.s >= 0.6)
            .OrderByDescending(x => x.s).DistinctBy(x => (x.a.Key, x.a.Good)).Take(3).Select(x => x.a).ToList();
    }

    static double Overlap(HashSet<string> a, HashSet<string> b)
    {
        if (a.Count == 0 || b.Count == 0) return 0;
        var both = a.Count(b.Contains);
        return (double)both / (a.Count + b.Count - both);
    }

    static HashSet<string> Words(string? text) =>
        WordRe().Matches(VnSearch.FoldText(text)).Select(m => m.Value).Where(w => w.Length > 1).ToHashSet(StringComparer.Ordinal);

    [GeneratedRegex(@"[\p{L}\p{N}]+")]
    private static partial Regex WordRe();

    // ── Học ──────────────────────────────────────────────────────────────────

    /// <summary>
    /// Tên gọi này có đáng nhớ không. Bỏ: trùng / là một phần tên thật (tìm theo tên đã ra), chỉ toàn số, quá ngắn / dài, và tên khớp với
    /// MẶT HÀNG KHÁC — «cà phê» mà quán có 5 loại cà phê thì lần sau vẫn phải hỏi lại, không được tự gắn vào một loại.
    /// </summary>
    public static bool WorthLearning(string? phrase, string productName, IEnumerable<string> otherNames)
    {
        var key = KeyOf(phrase);
        if (key.Length is < 2 or > 60 || !key.Any(char.IsLetter)) return false;
        if (AiAssistantActions.Score(VnSearch.Fold(productName), key) > 0) return false;
        return !otherNames.Any(n => AiAssistantActions.Score(VnSearch.Fold(n), key) > 0);
    }

    /// <summary>Không ghi nhớ điều nhạy cảm: mọi người dùng trợ lý của cửa hàng đều có thể hỏi ra.</summary>
    public static bool Sensitive(string text)
    {
        var t = " " + VnSearch.FoldText(text) + " ";
        return SensitiveRe().IsMatch(t);
    }

    [GeneratedRegex(@"\b(mat khau|password|ma pin|otp|cccd|cmnd|can cuoc|so the|cvv|api key|sk-ant-|aiza)|\b(luong|thu nhap) (cua|thang)\b|\bluong \S+ (la|=)")]
    private static partial Regex SensitiveRe();

    /// <summary>Lưu các tên gọi vừa được xác nhận. Tên do người dạy / nhập tay không bị lần tự học ghi đè sang món khác.</summary>
    public static async Task LearnAsync(ZKTecoDbContext db, IMemoryCache cache, Guid storeId, Guid userId, IEnumerable<Learn> items,
        ILogger logger, CancellationToken ct)
    {
        var any = false;
        foreach (var i in items.DistinctBy(i => KeyOf(i.Phrase)))
        {
            try
            {
                var (now, key, by) = (DateTime.UtcNow, KeyOf(i.Phrase), userId.ToString());
                await db.Database.ExecuteSqlInterpolatedAsync($"""
                    INSERT INTO "AiStoreMemories" ("Id", "CreatedAt", "CreatedBy", "StoreId", "Kind", "Phrase", "Key", "Meaning", "TargetId", "Source", "Status", "UseCount", "LastUsedAt")
                    VALUES ({Guid.NewGuid()}, {now}, {by}, {storeId}, 'alias', {Cut(i.Phrase.Trim(), 200)}, {key}, {Cut(i.ProductName, 500)}, {i.ProductId}, 'confirmed', 'active', 1, {now})
                    ON CONFLICT ("StoreId", "Kind", "Key") DO UPDATE SET
                        "UseCount" = CASE WHEN "AiStoreMemories"."TargetId" = EXCLUDED."TargetId" THEN "AiStoreMemories"."UseCount" + 1 ELSE 1 END,
                        "TargetId" = EXCLUDED."TargetId", "Meaning" = EXCLUDED."Meaning", "Status" = 'active',
                        "LastUsedAt" = EXCLUDED."LastUsedAt", "UpdatedAt" = EXCLUDED."LastUsedAt", "UpdatedBy" = EXCLUDED."CreatedBy"
                    WHERE "AiStoreMemories"."TargetId" = EXCLUDED."TargetId" OR "AiStoreMemories"."Source" NOT IN ('manual', 'taught')
                    """, ct);
                any = true;
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                // Phiếu đã ghi xong — không học được thì thôi, không báo lỗi cho người dùng.
                logger.LogDebug(ex, "Không ghi được tên gọi vừa học");
            }
        }
        if (any) Forget(cache, storeId);
    }

    public static string Cut(string s, int max) => s.Length > max ? s[..max] : s;
}
