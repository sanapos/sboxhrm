using System.Globalization;
using System.Text;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// «Mã máy in» kiểu KiotViet: tệp hàng hóa ghi KitchenA / BartenderD / … thay cho tên máy in thật. Cửa hàng đặt mã
/// cho máy in thật (hoặc đặt tên máy đúng «Máy in báo bếp A», «Pha chế B», «Tem C» …) là món tự in ra máy đó —
/// đổi máy in không phải gán lại hàng nghìn món.
/// </summary>
public static class PosPrinterSlots
{
    public const string LaneKitchen = "kitchen";
    public const string LaneBar = "bar";
    public const string LaneLabel = "label";

    public record Slot(string Code, string Label, string Lane);

    static readonly string[] Letters = ["A", "B", "C", "D"];

    public static readonly IReadOnlyList<Slot> All =
        Letters.Select(l => new Slot("Kitchen" + l, "Bếp " + l, LaneKitchen))
            .Concat(Letters.Select(l => new Slot("Bartender" + l, "Pha chế " + l, LaneBar)))
            .Concat(Letters.Select(l => new Slot("Stamp" + l, "Tem " + l, LaneLabel)))
            .ToList();

    static readonly Dictionary<string, string> PrefixToKind = new(StringComparer.Ordinal)
    {
        // Bếp
        ["kitchen"] = "Kitchen", ["kitchenprinter"] = "Kitchen", ["bep"] = "Kitchen", ["baobep"] = "Kitchen",
        ["mayinbep"] = "Kitchen", ["mayinbaobep"] = "Kitchen", ["mayinchebien"] = "Kitchen", ["chebien"] = "Kitchen",
        // Pha chế / bar
        ["bartender"] = "Bartender", ["bar"] = "Bartender", ["phache"] = "Bartender", ["mayinphache"] = "Bartender",
        ["mayinbar"] = "Bartender", ["quaybar"] = "Bartender",
        // Tem
        ["stamp"] = "Stamp", ["label"] = "Stamp", ["sticker"] = "Stamp", ["tem"] = "Stamp", ["mayintem"] = "Stamp",
        ["intem"] = "Stamp",
    };

    /// <summary>«KitchenA», «Bếp A», «Máy in báo bếp A», «bartender_d», «Tem C» … → mã chuẩn; không nhận ra → null.</summary>
    public static string? Normalize(string? text)
    {
        var key = Fold(text);
        if (key.Length < 2) return null;
        var letter = char.ToUpperInvariant(key[^1]);
        if (letter is < 'A' or > 'D') return null;
        return PrefixToKind.TryGetValue(key[..^1], out var kind) ? kind + letter : null;
    }

    public static Slot? Find(string? code) =>
        All.FirstOrDefault(s => string.Equals(s.Code, code, StringComparison.OrdinalIgnoreCase));

    public static bool IsLabel(string code) => code.StartsWith("Stamp", StringComparison.OrdinalIgnoreCase);

    /// <summary>Tách ô Excel «KitchenA,BartenderD» / «Bếp A; Tem B» thành các mục (giữ thứ tự, bỏ trùng).</summary>
    public static List<string> SplitCell(string? cell) =>
        (cell ?? "").Split([',', ';', '|', '\n', '/'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Where(x => x.Length > 0)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();

    /// <summary>Danh sách mã chuẩn lưu trên món («KitchenA,StampB»), tối đa 100 ký tự.</summary>
    public static string? Join(IEnumerable<string> codes)
    {
        var list = codes.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        if (list.Count == 0) return null;
        var s = string.Join(",", list);
        while (s.Length > 100 && list.Count > 1)
        {
            list.RemoveAt(list.Count - 1);
            s = string.Join(",", list);
        }
        return s;
    }

    public static List<string> ParseStored(string? stored) =>
        SplitCell(stored).Select(Normalize).OfType<string>().Distinct(StringComparer.OrdinalIgnoreCase).ToList();

    /// <summary>Mã của máy in: mã đặt tường minh, không có thì suy từ tên («Máy in báo bếp A» → KitchenA).</summary>
    public static string? CodeOf(string? slotCode, string? printerName) =>
        Find(slotCode)?.Code ?? Normalize(StripLocal(printerName));

    static string? StripLocal(string? name)
    {
        var n = (name ?? "").Trim();
        if (n.StartsWith("[Nội bộ]", StringComparison.OrdinalIgnoreCase)) n = n["[Nội bộ]".Length..];
        return n;
    }

    static string Fold(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return "";
        var d = text.Trim().Replace('đ', 'd').Replace('Đ', 'D').Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(d.Length);
        foreach (var c in d)
        {
            if (CharUnicodeInfo.GetUnicodeCategory(c) == UnicodeCategory.NonSpacingMark) continue;
            if (char.IsLetterOrDigit(c)) sb.Append(char.ToLowerInvariant(c));
        }
        return sb.ToString();
    }
}
