using System.IO.Compression;
using System.Text;
using System.Text.RegularExpressions;
using System.Xml.Linq;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Tệp Word do người dùng tải lên có thể chứa liên kết ngoài (ảnh liên kết, mẫu đính kèm, OLE, trường INCLUDEPICTURE /
/// INCLUDETEXT / LINK / DDE…). LibreOffice dựng PDF trên máy chủ sẽ tự tải các địa chỉ đó — kể cả địa chỉ nội bộ máy chủ.
/// Trước khi đưa cho LibreOffice: bỏ quan hệ ngoài (trừ liên kết bấm được) và xóa lệnh của các trường kéo nội dung ngoài.
/// </summary>
public static class DocxExternalContent
{
    static readonly XNamespace RelNs = "http://schemas.openxmlformats.org/package/2006/relationships";

    static readonly Regex FieldToken = new(
        @"<w:fldChar\b[^>]*?w:fldCharType=""(?<t>begin|separate|end)""[^>]*?/?>"
        + @"|<w:instrText\b[^>]*?(?:/>|>(?<i>[^<]*)</w:instrText>)"
        + @"|<w:fldSimple\b[^>]*?w:instr=""(?<s>[^""]*)""",
        RegexOptions.Compiled, TimeSpan.FromSeconds(5));

    static readonly Regex Dangerous = new(
        @"^\s*(INCLUDEPICTURE|INCLUDETEXT|INCLUDE|LINK|DDE|DDEAUTO|IMPORT|EMBED|AUTOTEXTLIST)\b|://|\\\\",
        RegexOptions.IgnoreCase | RegexOptions.Compiled, TimeSpan.FromSeconds(2));

    /// <summary>Trường kéo nội dung ngoài: INCLUDEPICTURE / LINK / DDE … hoặc có địa chỉ mạng / UNC (trừ HYPERLINK — chỉ là liên kết bấm).</summary>
    internal static bool IsDangerousInstruction(string instr) =>
        !instr.TrimStart().StartsWith("HYPERLINK", StringComparison.OrdinalIgnoreCase) && Dangerous.IsMatch(instr);

    /// <summary>Trả bản .docx đã gỡ nội dung ngoài (giữ nguyên nếu không có gì phải gỡ).</summary>
    public static byte[] Strip(byte[] docx)
    {
        DocxTemplateEngine.EnsureSafeArchive(docx);
        using var ms = new MemoryStream();
        ms.Write(docx, 0, docx.Length);
        var changed = false;
        try
        {
            using (var zip = new ZipArchive(ms, ZipArchiveMode.Update, leaveOpen: true))
            {
                foreach (var entry in zip.Entries.ToList())
                {
                    var name = entry.FullName;
                    string? updated = null;
                    if (name.EndsWith(".rels", StringComparison.OrdinalIgnoreCase))
                        updated = StripRels(Read(entry));
                    else if (name.StartsWith("word/", StringComparison.OrdinalIgnoreCase)
                             && name.EndsWith(".xml", StringComparison.OrdinalIgnoreCase))
                        updated = StripFields(Read(entry));
                    if (updated == null) continue;
                    var path = entry.FullName;
                    entry.Delete();
                    var fresh = zip.CreateEntry(path, CompressionLevel.Optimal);
                    using var w = new StreamWriter(fresh.Open(), new UTF8Encoding(false));
                    w.Write(updated);
                    changed = true;
                }
            }
        }
        catch (InvalidDataException)
        {
            throw new InvalidOperationException("Tệp Word bị hỏng — không đọc được.");
        }
        return changed ? ms.ToArray() : docx;
    }

    static string Read(ZipArchiveEntry entry)
    {
        using var r = new StreamReader(entry.Open(), Encoding.UTF8);
        return r.ReadToEnd();
    }

    /// <summary>Bỏ quan hệ TargetMode="External" trừ hyperlink (LibreOffice không tự mở liên kết bấm được).</summary>
    internal static string? StripRels(string xml)
    {
        if (!xml.Contains("External", StringComparison.OrdinalIgnoreCase)) return null;
        XDocument doc;
        try { doc = XDocument.Parse(xml); }
        catch (System.Xml.XmlException) { return null; }
        var bad = doc.Root?.Elements(RelNs + "Relationship")
            .Where(r => string.Equals((string?)r.Attribute("TargetMode"), "External", StringComparison.OrdinalIgnoreCase)
                && !((string?)r.Attribute("Type") ?? "").EndsWith("/hyperlink", StringComparison.OrdinalIgnoreCase))
            .ToList() ?? [];
        if (bad.Count == 0) return null;
        bad.ForEach(r => r.Remove());
        return doc.Declaration + doc.ToString(SaveOptions.DisableFormatting);
    }

    /// <summary>
    /// Xóa lệnh của trường kéo nội dung ngoài. Lệnh trường có thể bị Word cắt ra nhiều đoạn instrText
    /// («INCLUDE» + «PICTURE») → ghép theo từng trường (begin … separate/end, có lồng nhau) rồi mới xét.
    /// </summary>
    internal static string? StripFields(string xml)
    {
        if (!xml.Contains("w:instr", StringComparison.Ordinal)) return null;
        var blanks = new List<(int Start, int Length)>();
        var stack = new Stack<(StringBuilder Text, List<(int, int)> Parts, bool InInstr)>();

        void Evaluate((StringBuilder Text, List<(int, int)> Parts, bool InInstr) f)
        {
            if (IsDangerousInstruction(f.Text.ToString())) blanks.AddRange(f.Parts);
        }

        foreach (Match m in FieldToken.Matches(xml))
        {
            if (m.Groups["t"].Success)
            {
                switch (m.Groups["t"].Value)
                {
                    case "begin":
                        stack.Push((new StringBuilder(), [], true));
                        break;
                    case "separate" when stack.Count > 0:
                        var top = stack.Pop();
                        if (top.InInstr) Evaluate(top);
                        stack.Push((top.Text, top.Parts, false));
                        break;
                    case "end" when stack.Count > 0:
                        var done = stack.Pop();
                        if (done.InInstr) Evaluate(done);
                        break;
                }
            }
            else if (m.Groups["s"].Success)
            {
                var g = m.Groups["s"];
                if (IsDangerousInstruction(System.Net.WebUtility.HtmlDecode(g.Value))) blanks.Add((g.Index, g.Length));
            }
            else if (m.Groups["i"].Success && stack.Count > 0 && stack.Peek().InInstr)
            {
                var g = m.Groups["i"];
                var f = stack.Peek();
                f.Text.Append(System.Net.WebUtility.HtmlDecode(g.Value));
                f.Parts.Add((g.Index, g.Length));
            }
        }
        // Trường chưa đóng (tệp cắt dở) vẫn xét.
        foreach (var f in stack) if (f.InInstr) Evaluate(f);
        if (blanks.Count == 0) return null;

        var sb = new StringBuilder(xml.Length);
        var pos = 0;
        foreach (var (start, len) in blanks.Distinct().OrderBy(b => b.Start))
        {
            if (start < pos) continue;
            sb.Append(xml, pos, start - pos);
            pos = start + len;
        }
        sb.Append(xml, pos, xml.Length - pos);
        return sb.ToString();
    }
}
