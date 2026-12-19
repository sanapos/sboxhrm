using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>
/// Câu hỏi cách dùng mà kho hướng dẫn của Trợ lý không trả lời chắc được (không có bài, điểm khớp thấp) hoặc người dùng
/// bấm «Chưa đúng». Gộp theo câu đã bỏ dấu; Super Admin nhờ AI soạn bài từ đây (trợ lý tự học).
/// </summary>
public class AiKnowledgeGap : Entity<Guid>
{
    /// <summary>Cửa hàng hỏi lần gần nhất (chỉ để tham khảo ngành hàng; bài học được dùng chung).</summary>
    public Guid? StoreId { get; set; }

    [MaxLength(500)]
    public string Question { get; set; } = string.Empty;

    /// <summary>Câu đã bỏ dấu, chữ thường, gọn khoảng trắng — khóa gộp câu hỏi trùng.</summary>
    [MaxLength(200)]
    public string NormalizedKey { get; set; } = string.Empty;

    /// <summary>weak (điểm thấp) | none (không có bài) | thumbs_down (người dùng báo chưa đúng).</summary>
    [MaxLength(20)]
    public string Source { get; set; } = "weak";

    [MaxLength(120)]
    public string? TopStepId { get; set; }

    public int TopScore { get; set; }

    public int AskCount { get; set; } = 1;

    public DateTime LastAskedAt { get; set; } = DateTime.UtcNow;

    /// <summary>open | drafted | needs_info | resolved | ignored.</summary>
    [MaxLength(20)]
    public string Status { get; set; } = "open";

    /// <summary>Ghi chú của AI khi tài liệu chưa đủ để soạn bài (chức năng có thể chưa có).</summary>
    public string? Note { get; set; }
}

/// <summary>
/// Bài hướng dẫn trợ lý tự học: AI soạn từ câu hỏi chưa trả lời được (chỉ dựa trên tài liệu SBOX), Super Admin duyệt thì
/// nạp vào kho hướng dẫn lúc chạy — không cần deploy lại.
/// </summary>
public class AiLearnedArticle : Entity<Guid>
{
    /// <summary>Mã bài (learn_…), dùng như StepId trong kho hướng dẫn.</summary>
    [MaxLength(120)]
    public string StepId { get; set; } = string.Empty;

    [MaxLength(200)]
    public string Title { get; set; } = string.Empty;

    public string Summary { get; set; } = string.Empty;

    /// <summary>Các bước (JSON mảng chuỗi).</summary>
    public string BulletsJson { get; set; } = "[]";

    public string Tip { get; set; } = string.Empty;

    public string Keywords { get; set; } = string.Empty;

    /// <summary>Nút mở màn (JSON mảng nav_…).</summary>
    public string ActionTagsJson { get; set; } = "[]";

    /// <summary>Câu hỏi gốc đã sinh ra bài (JSON mảng chuỗi).</summary>
    public string SourceQuestionsJson { get; set; } = "[]";

    /// <summary>Bài trong kho AI đã dựa vào khi soạn (JSON mảng mode/stepId) — để người duyệt đối chiếu.</summary>
    public string SourceStepsJson { get; set; } = "[]";

    /// <summary>draft | approved | rejected.</summary>
    [MaxLength(20)]
    public string Status { get; set; } = "draft";

    [MaxLength(60)]
    public string? Model { get; set; }

    [MaxLength(200)]
    public string? ReviewedBy { get; set; }

    public DateTime? ReviewedAt { get; set; }
}
