using System.Text.RegularExpressions;

namespace ZKTecoADMS.Tests;

/// <param name="Text">Dòng mã nguồn có chỗ sai.</param>
public sealed record Finding(string File, int Line, string Text, string Why);

/// <summary>Đọc mã C#, tìm khối <c>catch (Exception ex)</c> đưa chữ của lỗi gốc ra ngoài nhật ký. Dùng ở <see cref="CatchAllMessageTests"/>.</summary>
static class CatchAllScanner
{
    const RegexOptions Fast = RegexOptions.Compiled | RegexOptions.CultureInvariant;
    static readonly Regex CatchAll = new(@"\bcatch\s*\(\s*(?:global::)?(?:System\.)?Exception\s+(\w+)\s*\)", Fast);
    static readonly Regex When = new(@"\G\s*when\s*\(", Fast);
    static readonly Regex TextFromError = new(@"\bstring\??\s+\w+\s*\([^()]*\bException\??\s+(\w+)[^()]*\)\s*(=>|\{)", Fast);
    static readonly Regex LogCall = new(@"\.\s*Log(?:Error|Warning|Information|Debug|Critical|Trace)?\s*$", Fast);
    static readonly Regex Helper = new(@"\bUserErrorText\.(?:For|WithPartnerReply)\(\s*$", Fast);
    static readonly Regex HelperText = new(@"\G\s*,\s*""((?:[^""\\]|\\.)*)""\s*\)", Fast);
    // «ex is A or B»: chỉ hỏi loại lỗi. «ex is A a» đặt tên mới cho lỗi thì đọc được a.Message nên không tính.
    static readonly Regex TypeTest = new(@"\G\s+is\s+(?:not\s+)?[\w.]+(?:\s*\{[^{}]*\})?(?:\s+or\s+[\w.]+(?:\s*\{[^{}]*\})?)*\s*[)?&|;,:]", Fast);
    static readonly Regex ThrowNew = new(@"\bthrow\s+new\s+[\w.]+\([^;{}]*,\s*$", Fast);
    static readonly Regex Jargon = new("exception|error|server|inner|null|://", Fast | RegexOptions.IgnoreCase);
    // pos_sell_screen.dart thấy các chữ này trong câu máy chủ thì coi là hai máy cùng sửa một đơn.
    static readonly Regex AppReads = new("xung đột|trùng mã|đồng thời|serialization|đã tồn tại", Fast | RegexOptions.IgnoreCase);
    const string Accents = "àáảãạăằắẳẵặâầấẩẫậđèéẻẽẹêềếểễệìíỉĩịòóỏõọôồốổỗộơờớởỡợùúủũụưừứửữựỳýỷỹỵ";

    /// <summary>Trả số khối bắt lỗi chung đã xét.</summary>
    public static int Scan(string file, string source, List<Finding> findings)
    {
        var code = CodeOnly(source);
        var blocks = 0;
        void Add(int at, string why)
        {
            var from = source.LastIndexOf('\n', Math.Max(at - 1, 0)) + 1;
            var to = source.IndexOf('\n', at);
            findings.Add(new(file, source.AsSpan(0, at).Count('\n') + 1, source[from..(to < 0 ? source.Length : to)].Trim(), why));
        }

        foreach (Match c in CatchAll.Matches(code))
        {
            blocks++;
            var at = c.Index + c.Length;
            if (When.Match(code, at) is { Success: true } w) at = Close(code, w.Index + w.Length - 1) + 1;
            var open = code.IndexOf('{', at);
            var body = code[open..(Close(code, open) + 1)];
            var logged = false;
            var usesHelper = -1;
            foreach (Match use in UsesOf(c.Groups[1].Value, body))
            {
                var (before, after) = (body[..use.Index], use.Index + use.Length);
                if (InsideLogCall(body, use.Index)) logged = true;
                else if (Helper.IsMatch(before))
                {
                    usesHelper = open + use.Index;
                    if (BadSentence(HelperText.Match(source, open + after)) is { } why) Add(usesHelper, why);
                }
                else if (!TypeTest.IsMatch(body, after) && !(ThrowNew.IsMatch(before) && body[after] == ')'))
                    Add(open + use.Index, "chữ của lỗi gốc có thể ra tới màn hình");
            }
            if (usesHelper >= 0 && !logged) Add(usesHelper, "chưa ghi lỗi thật vào nhật ký");
        }

        // Hàm đổi lỗi thành chữ cho khối bắt lỗi dùng.
        foreach (Match f in TextFromError.Matches(code))
        {
            var last = f.Index + f.Length - 1;
            var end = code[last] == '{' ? Close(code, last) : code.IndexOf(';', last);
            var name = Regex.Escape(f.Groups[1].Value);
            foreach (Match use in Regex.Matches(code[last..end], $@"(?<![\w.]){name}\s*\??\.\s*(?:InnerException\s*[?!]?\.\s*)*(?:Message|ToString|StackTrace)\b"))
                Add(last + use.Index, "hàm này trả chữ của lỗi gốc");
        }
        return blocks;
    }

    static MatchCollection UsesOf(string name, string body) => Regex.Matches(body, $@"(?<![\w.]){Regex.Escape(name)}(?!\w)");

    static string? BadSentence(Match m)
    {
        if (!m.Success) return "câu báo lỗi phải viết thẳng trong lời gọi UserErrorText";
        var text = m.Groups[1].Value;
        if (!text.Any(ch => Accents.Contains(char.ToLowerInvariant(ch)))) return "câu báo lỗi chưa phải tiếng Việt";
        if (text.Length > 140) return "câu báo lỗi dài quá 140 chữ, app cắt mất phần cuối";
        if (Jargon.IsMatch(text)) return "câu báo lỗi có chữ kỹ thuật";
        return AppReads.IsMatch(text) ? "app bán hàng hiểu câu này là hai máy cùng sửa một đơn" : null;
    }

    static bool InsideLogCall(string body, int at)
    {
        var depth = 0;
        for (var k = at - 1; k >= 0; k--)
        {
            if (body[k] is ')' or ']') depth++;
            else if (body[k] is '(' or '[' && --depth < 0)
            {
                if (body[k] == '(' && LogCall.IsMatch(body[..k])) return true;
                depth = 0;
            }
            else if (body[k] == ';' && depth == 0) return false;
        }
        return false;
    }

    /// <summary>Vị trí ngoặc đóng của ngoặc mở ở <paramref name="open"/>.</summary>
    static int Close(string code, int open)
    {
        var (o, c) = code[open] == '(' ? ('(', ')') : ('{', '}');
        var depth = 0;
        for (var k = open; k < code.Length; k++)
        {
            if (code[k] == o) depth++;
            else if (code[k] == c && --depth == 0) return k;
        }
        return code.Length - 1;
    }

    /// <summary>Bản dài đúng bằng mã nguồn: chú thích và chữ trong chuỗi thành khoảng trắng, phần {…} của chuỗi nội suy vẫn là mã.</summary>
    public static string CodeOnly(string source) => new Lexer(source).Run();

    sealed class Lexer(string s)
    {
        readonly char[] _out = s.ToCharArray();

        public string Run()
        {
            for (var i = 0; i < s.Length;)
            {
                var next = Skip(i);
                i = next > i ? next : i + 1;
            }
            return new string(_out);
        }

        char At(int k) => k < s.Length ? s[k] : '\0';

        int CountOf(char c, int k)
        {
            var n = 0;
            while (At(k + n) == c) n++;
            return n;
        }

        void Blank(int from, int to)
        {
            for (var k = from; k < Math.Min(to, s.Length); k++)
                if (_out[k] is not ('\r' or '\n')) _out[k] = ' ';
        }

        int BlankTo(int from, int found, int length)
        {
            var to = found < 0 ? s.Length : found + length;
            Blank(from, to);
            return to;
        }

        /// <summary>Vị trí ngay sau chú thích / chuỗi / ký tự bắt đầu ở k; chỗ khác thì trả lại k.</summary>
        int Skip(int k)
        {
            switch (s[k])
            {
                case '/' when At(k + 1) == '/':
                    return BlankTo(k, s.IndexOf('\n', k), 0);
                case '/' when At(k + 1) == '*':
                    return BlankTo(k, s.IndexOf("*/", k + 2, StringComparison.Ordinal), 2);
                case '\'':
                    var end = k + (At(k + 1) == '\\' ? 3 : 2);
                    while (At(end) is not ('\'' or '\n' or '\0')) end++;
                    Blank(k + 1, end);
                    return end + 1;
                case '"' or '$' or '@':
                    var quote = k;
                    while (At(quote) is '$' or '@') quote++;
                    return At(quote) == '"' ? Text(quote, s.AsSpan(k, quote - k).Count('$'), s.AsSpan(k, quote - k).Contains('@')) : k;
                default:
                    return k;
            }
        }

        int Text(int quote, int dollars, bool verbatim)
        {
            var quotes = CountOf('"', quote);
            var raw = quotes >= 3 && !verbatim;
            var k = quote + (raw ? quotes : 1);
            var from = k;
            while (k < s.Length)
            {
                if (s[k] == '"')
                {
                    var n = CountOf('"', k);
                    if (raw ? n >= quotes : !verbatim || n == 1)
                    {
                        Blank(from, k);
                        return k + (raw ? n : 1);
                    }
                    k += raw ? n : 2;
                }
                else if (s[k] == '{' && dollars > 0)
                {
                    var n = CountOf('{', k);
                    if (raw ? n < dollars : n > 1) k += raw ? n : 2;
                    else
                    {
                        k += raw ? n : 1;
                        Blank(from, k - 1);
                        k = from = Hole(k, raw ? dollars : 1);
                    }
                }
                else if (raw || verbatim) k++;
                else if (s[k] == '\n') break; // chuỗi thường không sang dòng
                else k += s[k] == '\\' ? 2 : 1;
            }
            Blank(from, k);
            return k;
        }

        /// <summary>Đọc biểu thức trong {…} như mã, bỏ phần định dạng sau dấu hai chấm; trả vị trí ngay sau ngoặc đóng.</summary>
        int Hole(int k, int braces)
        {
            var depth = 0;
            while (k < s.Length)
            {
                var next = Skip(k);
                if (next > k)
                {
                    k = next;
                    continue;
                }
                if (s[k] is '(' or '[' or '{') depth++;
                else if (s[k] is ')' or ']') depth--;
                else if (s[k] == '}' && depth-- == 0)
                {
                    Blank(k + 1, k + braces);
                    return k + braces;
                }
                else if (s[k] == ':' && depth == 0 && At(k + 1) != ':' && s[k - 1] != ':')
                {
                    k = BlankTo(k, s.IndexOf('}', k), 0);
                    continue;
                }
                k++;
            }
            return k;
        }
    }
}
