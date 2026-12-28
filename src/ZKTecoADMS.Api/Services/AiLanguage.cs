namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Ngôn ngữ giao diện của người dùng (vi / en / ko / ja / zh) → ngôn ngữ trợ lý trả lời, chép lời, đọc.
/// Dữ liệu cửa hàng (tên hàng, tên người, nhóm hàng…) giữ nguyên như đã nhập.
/// </summary>
public static class AiLanguage
{
    public const string Vietnamese = "vi";

    static readonly Dictionary<string, (string Vi, string Native)> Names = new()
    {
        ["vi"] = ("tiếng Việt", "Tiếng Việt"),
        ["en"] = ("tiếng Anh", "English"),
        ["ko"] = ("tiếng Hàn", "한국어"),
        ["ja"] = ("tiếng Nhật", "日本語"),
        ["zh"] = ("tiếng Trung giản thể", "简体中文"),
    };

    /// <summary>Mã chuẩn; lạ / trống → tiếng Việt. Nhận cả "en-US", "zh_CN".</summary>
    public static string Normalize(string? code)
    {
        var c = (code ?? "").Trim().ToLowerInvariant();
        if (c.Length > 2) c = c[..2];
        return Names.ContainsKey(c) ? c : Vietnamese;
    }

    public static bool IsVietnamese(string? code) => Normalize(code) == Vietnamese;

    /// <summary>Tên ngôn ngữ viết bằng tiếng Việt (dùng trong chỉ dẫn cho AI) + tên bản địa.</summary>
    public static string Describe(string? code)
    {
        var n = Names[Normalize(code)];
        return n.Vi == n.Native ? n.Vi : $"{n.Vi} ({n.Native})";
    }

    /// <summary>Lời báo AI đang bận bằng ngôn ngữ giao diện (null = tiếng Việt, nơi gọi có câu báo rõ hơn).</summary>
    public static string? Busy(string? code) => Normalize(code) switch
    {
        "en" => "The AI service is busy right now, so nothing was created or changed. Please try again in about a minute.",
        "ko" => "지금 AI 서비스가 혼잡합니다. 생성되거나 변경된 내용은 없습니다. 1분쯤 뒤에 다시 시도해 주세요.",
        "ja" => "現在AIサービスが混み合っています。作成・変更は行われていません。1分ほどしてからもう一度お試しください。",
        "zh" => "AI 服务当前繁忙，未创建或修改任何内容。请大约一分钟后再试。",
        _ => null,
    };

    /// <summary>
    /// Nhắc lại ngôn ngữ ở CUỐI lời dặn, viết bằng chính ngôn ngữ đó: lời dặn dài toàn tiếng Việt nên model nhẹ hay quên quy tắc
    /// nêu ở đầu và trả lời tiếng Việt cho người dùng giao diện tiếng Anh.
    /// </summary>
    public static string FinalReminder(string? code) => Normalize(code) switch
    {
        "en" => "\n\nFINAL RULE: write the ENTIRE answer in English, including headings and suggestions. Keep only names of products, people and menus as they are.",
        "ko" => "\n\n최종 규칙: 제목과 제안을 포함해 답변 전체를 한국어로 작성하세요. 상품명, 사람 이름, 메뉴 이름만 원문 그대로 두세요.",
        "ja" => "\n\n最終ルール：見出しや提案も含め、回答はすべて日本語で書いてください。商品名・人名・メニュー名だけは原文のままにします。",
        "zh" => "\n\n最终规则：整个回答（包括标题和建议）必须使用简体中文。仅商品名、人名和菜单名保持原文。",
        _ => "",
    };

    /// <summary>Quy tắc ngôn ngữ trả lời cho system prompt.</summary>
    public static string AnswerRule(string? code) => IsVietnamese(code)
        // Giao diện tiếng Việt mà người dùng gõ cả câu bằng tiếng Anh («What were the best selling items?») → trả lời tiếng Anh.
        ? "Trả lời bằng tiếng Việt; riêng khi người dùng viết cả câu bằng ngôn ngữ khác (vd tiếng Anh) thì trả lời bằng đúng ngôn ngữ đó, "
          + "nhưng giữ NGUYÊN tên hàng, tên người, tên menu tiếng Việt có dấu như trong dữ liệu."
        : $"Người dùng dùng giao diện {Describe(code)}: LUÔN trả lời bằng {Describe(code)} (kể cả khi dữ liệu / hướng dẫn bên dưới "
          + "viết tiếng Việt). Giữ NGUYÊN tên riêng, tên hàng, tên nhân viên, tên menu / màn hình như trong dữ liệu; số tiền ghi kèm «đ» (VND).";
}
