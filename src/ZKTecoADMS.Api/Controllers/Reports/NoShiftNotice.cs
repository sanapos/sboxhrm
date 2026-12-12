namespace ZKTecoADMS.Api.Controllers.Reports;

/// <summary>Một NV chưa được gán ca trong thiết lập lương (báo cáo trễ / sớm không tính cho NV này).</summary>
public sealed class NoShiftEmployeeDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
}

/// <summary>Báo cáo có số đi trễ / về sớm trả kèm thông tin NV chưa gán ca.</summary>
public interface INoShiftInfo
{
    /// <summary>Cửa hàng đã tạo mẫu ca (đang dùng) chưa — chưa thì không ai được tính trễ / sớm.</summary>
    bool StoreHasShifts { get; set; }
    /// <summary>Số NV chưa gán ca trong thiết lập lương (không tính trễ / sớm).</summary>
    int NoShiftEmployeeCount { get; set; }
    /// <summary>Danh sách gọn (tối đa <see cref="NoShiftNotice.MaxListed"/> NV).</summary>
    List<NoShiftEmployeeDto> NoShiftEmployees { get; set; }
}

/// <summary>
/// Thông tin «chưa gán ca» trả kèm các báo cáo có số đi trễ / về sớm: trễ / sớm CHỈ tính theo ca gán trong thiết lập
/// lương, NV chưa gán ca (kể cả cửa hàng chưa tạo ca nào) không tính → báo cho khách biết vì sao số trễ / sớm bằng 0.
/// </summary>
public sealed record NoShiftNotice(bool StoreHasShifts, int Count, List<NoShiftEmployeeDto> Employees)
{
    /// <summary>Số NV liệt kê tối đa (đủ cho băng thông báo, không làm nặng phản hồi).</summary>
    public const int MaxListed = 50;

    public static NoShiftNotice None { get; } = new(true, 0, []);

    public static NoShiftNotice Build(bool storeHasShifts, IEnumerable<(Guid Id, string Code, string Name)> noShiftEmployees)
    {
        var all = noShiftEmployees
            .GroupBy(e => e.Id).Select(g => g.First())
            .OrderBy(e => e.Code, StringComparer.OrdinalIgnoreCase)
            .ToList();
        return new NoShiftNotice(storeHasShifts, all.Count, all.Take(MaxListed)
            .Select(e => new NoShiftEmployeeDto { EmployeeId = e.Id, EmployeeCode = e.Code, EmployeeName = e.Name })
            .ToList());
    }

    /// <summary>Từ bộ phân giải ca của báo cáo: NV trong <paramref name="employees"/> chưa gán ca (ngoài NV chấm tự do).</summary>
    public static NoShiftNotice From(ShiftAssignmentResolver resolver, IEnumerable<(Guid Id, string Code, string Name)> employees) =>
        Build(resolver.HasShifts, employees.Where(e => resolver.LacksSalaryShift(e.Id)));

    /// <summary>Ghi vào DTO báo cáo.</summary>
    public void ApplyTo(INoShiftInfo dto)
    {
        dto.StoreHasShifts = StoreHasShifts;
        dto.NoShiftEmployeeCount = Count;
        dto.NoShiftEmployees = Employees;
    }

    /// <summary>Đọc lại từ DTO báo cáo (Excel dựng từ phản hồi API).</summary>
    public static NoShiftNotice Of(INoShiftInfo dto) => new(dto.StoreHasShifts, dto.NoShiftEmployeeCount, dto.NoShiftEmployees);

    /// <summary>
    /// Dòng ghi chú cho Excel / tiêu đề (null khi mọi NV đã gán ca). Cửa hàng chưa tạo ca → hướng dẫn tạo ca;
    /// có ca nhưng vài NV chưa gán → «N nhân viên … : A, B, C… và K người khác».
    /// </summary>
    public string? Message(int maxNames = 5)
    {
        if (Count == 0) return null;
        if (!StoreHasShifts)
            return "Chưa thiết lập ca làm việc nên hệ thống chưa tính đi trễ / về sớm. "
                + "Vào Thiết lập lương để tạo ca và gán ca cho nhân viên.";
        var names = Employees.Take(maxNames)
            .Select(e => string.IsNullOrWhiteSpace(e.EmployeeName) ? e.EmployeeCode : e.EmployeeName)
            .ToList();
        var rest = Count - names.Count;
        var list = string.Join(", ", names) + (rest > 0 ? $"… và {rest} người khác" : "");
        return $"{Count} nhân viên chưa được gán ca trong Thiết lập lương nên không tính đi trễ / về sớm: {list}.";
    }
}
