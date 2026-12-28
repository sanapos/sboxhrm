namespace ZKTecoADMS.Application.Interfaces;

/// <summary>
/// Đơn từ của một nhân viên thì ai duyệt, ai cần được báo. Một nơi cho mọi loại đơn (nghỉ phép, tăng ca, sửa công, ứng lương,
/// công tác, lịch làm, đổi ca, chấm công điện thoại): trước đây mỗi loại tự tìm một kiểu nên quản lý bị khóa tài khoản vẫn là
/// người duyệt, nhân viên chưa khai quản lý trực tiếp thì đơn chỉ tới chủ hoặc không tới ai.
/// <para>Thứ tự: quản lý trực tiếp (tài khoản bị khóa → cấp trên của người đó) → trưởng phòng → quản lý chi nhánh → chủ cửa
/// hàng. SuperAdmin không tính (vai trò hệ thống).</para>
/// </summary>
public interface INotificationTargetResolver
{
    /// <summary>
    /// Returns: department managers (2 levels of hierarchy by default) + admins in the store.
    /// Excludes the employee themselves.
    /// </summary>
    /// <param name="employeeApplicationUserId">ApplicationUser.Id of the employee whose chain to resolve. May be null when only admins are wanted.</param>
    /// <param name="storeId">Store scope. Required to include admins.</param>
    /// <param name="hierarchyLevels">How many parent departments to walk up. 0 = only the employee's own dept manager.</param>
    Task<IReadOnlyCollection<Guid>> ResolveManagersAsync(
        Guid? employeeApplicationUserId,
        Guid? storeId,
        int hierarchyLevels = 2,
        CancellationToken cancellationToken = default);

    /// <summary>Các cấp duyệt của một đơn và những người cần báo.</summary>
    async Task<RequestRoute> RouteAsync(RequestRouteQuery query, CancellationToken cancellationToken = default)
    {
        var all = await ResolveManagersAsync(query.EmployeeUserId, query.StoreId, 2, cancellationToken);
        return new RequestRoute(
            Enumerable.Range(1, Math.Max(1, query.Levels))
                .Select(i => new RequestApprovalStep(i, RequestApprovalStep.NameOf(i), null, null)).ToList(),
            all.ToList(), [], all.ToList(), false);
    }

    /// <summary>
    /// Đơn sang cấp tiếp thì báo ai: người được gán; cấp không gán ai hoặc người đó đã bị khóa tài khoản → chủ và giám đốc
    /// (trước đây không ai được báo, đơn nằm chờ).
    /// </summary>
    async Task<List<Guid>> NextApproversAsync(Guid? assignedUserId, RequestRouteQuery query, CancellationToken cancellationToken = default) =>
        assignedUserId is Guid id ? [id] : (await RouteAsync(query, cancellationToken)).Owners.ToList();
}

/// <param name="EmployeeId">Nhân viên của đơn; ưu tiên hơn tài khoản vì đơn tạo hộ mang tài khoản người tạo.</param>
/// <param name="EmployeeUserId">Tài khoản của nhân viên (khi không biết mã nhân viên).</param>
/// <param name="Levels">Số cấp duyệt cửa hàng đặt.</param>
/// <param name="ApproveModules">Chức năng cần quyền Duyệt (một trong các chức năng là đủ); null = không xét.</param>
/// <param name="DepartmentFillsLevels">Trưởng phòng lấp cấp còn thiếu (đơn nghỉ), không chỉ khi chưa có quản lý trực tiếp.</param>
public sealed record RequestRouteQuery(
    Guid StoreId, Guid? EmployeeId, Guid? EmployeeUserId, int Levels = 1, string[]? ApproveModules = null,
    bool DepartmentFillsLevels = false);

/// <summary>Một cấp duyệt. <paramref name="AssignedUserId"/> null = nhiều quản lý cùng phụ trách, ai duyệt cũng được.</summary>
public sealed record RequestApprovalStep(int Order, string Name, Guid? AssignedUserId, string? AssignedUserName)
{
    static readonly string[] Names = ["Quản lý trực tiếp", "Quản lý cấp cao", "Admin", "Cấp 4", "Cấp 5"];
    public static string NameOf(int level) => level <= Names.Length ? Names[level - 1] : $"Cấp {level}";
}

/// <param name="First">Người đang phải xử lý (cấp 1).</param>
/// <param name="Upper">Quản lý cấp trên khác, để biết.</param>
/// <param name="Owners">Chủ cửa hàng và giám đốc.</param>
/// <param name="DirectManager">Cấp 1 là quản lý trực tiếp / trưởng phòng còn hoạt động.</param>
public sealed record RequestRoute(
    IReadOnlyList<RequestApprovalStep> Steps, IReadOnlyList<Guid> First, IReadOnlyList<Guid> Upper, IReadOnlyList<Guid> Owners,
    bool DirectManager)
{
    /// <summary>Đơn quan trọng (nghỉ phép, ứng lương, sửa công, tăng ca, công tác): người duyệt, cấp trên, chủ và giám đốc.</summary>
    public List<Guid> Everyone => First.Concat(Upper).Concat(Owners).Distinct().ToList();

    /// <summary>
    /// Việc nhiều, lặp lại hằng ngày (đăng ký lịch, đổi ca, chấm công điện thoại): chỉ người duyệt; chưa có quản lý trực tiếp
    /// còn hoạt động thì báo thêm chủ và giám đốc.
    /// </summary>
    public List<Guid> Approvers => DirectManager ? First.Distinct().ToList() : First.Concat(Owners).Distinct().ToList();
}
