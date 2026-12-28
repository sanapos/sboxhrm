using ZKTecoADMS.Domain.Entities.Base;

namespace ZKTecoADMS.Domain.Entities;

public static class DocLineOrder
{
    /// <summary>
    /// Dòng của một chứng từ / đơn theo đúng thứ tự người dùng nhập. Cơ sở dữ liệu trả dòng theo chỗ nằm trên đĩa: lưu phiếu
    /// kiểm một lần là các dòng vừa sửa nhảy chỗ, phiếu nhập mở lại không dò được với hóa đơn giấy của nhà cung cấp.
    /// </summary>
    public static List<T> InEntryOrder<T>(this IEnumerable<T> lines) where T : AuditableEntity<Guid> =>
        lines.OrderBy(l => l.CreatedAt).ThenBy(l => l.Id).ToList();
}
