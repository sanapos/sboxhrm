using System.ComponentModel.DataAnnotations;
using ZKTecoADMS.Domain.Entities.Base;

namespace ZKTecoADMS.Domain.Entities;

/// <summary>
/// Điều Trợ lý ảo đã học về MỘT cửa hàng: tên gọi riêng của món («ts» = Trà sữa) hoặc một điều cần nhớ (khách sỉ giảm 10%).
/// Nạp vào lời dặn của AI, dùng khi tìm hàng, đọc đơn từ ảnh và nghe giọng nói. Không dùng chung giữa các cửa hàng.
/// </summary>
public class AiStoreMemory : Entity<Guid>
{
    public Guid StoreId { get; set; }

    /// <summary>alias (tên gọi riêng của một mặt hàng) | fact (điều cần nhớ).</summary>
    [MaxLength(10)]
    public string Kind { get; set; } = "fact";

    /// <summary>Tên người ta gọi / chủ đề của điều cần nhớ.</summary>
    [MaxLength(200)]
    public string Phrase { get; set; } = string.Empty;

    /// <summary><see cref="Phrase"/> đã bỏ dấu, chữ thường — mỗi cửa hàng một dòng cho mỗi loại + khóa.</summary>
    [MaxLength(200)]
    public string Key { get; set; } = string.Empty;

    /// <summary>Tên hàng thật (alias) / nội dung cần nhớ (fact).</summary>
    [MaxLength(500)]
    public string Meaning { get; set; } = string.Empty;

    /// <summary>Mặt hàng mà tên gọi này chỉ tới (alias).</summary>
    public Guid? TargetId { get; set; }

    /// <summary>manual (nhập tay) | taught (dạy bằng lời) | confirmed (tự học khi người dùng xác nhận phiếu) | feedback (góp ý câu trả lời sai).</summary>
    [MaxLength(20)]
    public string Source { get; set; } = "manual";

    /// <summary>active (đang dùng) | pending (nhân viên góp ý, chờ người có quyền duyệt).</summary>
    [MaxLength(10)]
    public string Status { get; set; } = "active";

    /// <summary>Số lần người dùng xác nhận lại — dùng nhiều thì đứng trước trong lời dặn.</summary>
    public int UseCount { get; set; }

    public DateTime? LastUsedAt { get; set; }
}

/// <summary>Người dùng chấm một câu trả lời của Trợ lý ảo (đúng / chưa đúng). Mỗi câu trả lời một dòng, chấm lại thì ghi đè.</summary>
public class AiAnswerFeedback : Entity<Guid>
{
    public Guid StoreId { get; set; }

    public Guid UserId { get; set; }

    [MaxLength(1000)]
    public string Question { get; set; } = string.Empty;

    [MaxLength(200)]
    public string QuestionKey { get; set; } = string.Empty;

    public string Answer { get; set; } = string.Empty;

    /// <summary>1 = đúng, -1 = chưa đúng.</summary>
    public int Rating { get; set; }

    /// <summary>Người dùng ghi câu đúng phải là gì.</summary>
    [MaxLength(500)]
    public string? Correction { get; set; }

    /// <summary>claude | gemini | sbox (trả lời từ hướng dẫn, không qua AI).</summary>
    [MaxLength(20)]
    public string Provider { get; set; } = string.Empty;

    /// <summary>Mã các báo cáo đã xem để trả lời, cách nhau dấu phẩy — biết câu đúng dựa vào báo cáo nào.</summary>
    [MaxLength(300)]
    public string Reports { get; set; } = string.Empty;
}
