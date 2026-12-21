using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Hủy / xóa chứng từ kho bằng ExecuteUpdate (PosDocStatusPersistHelper) không đi qua change tracker → bộ chặn ghi theo
/// chi nhánh của BranchStockInterceptor không chạy: tài khoản chỉ được chi nhánh A hủy được phiếu nhập của chi nhánh B
/// bằng id. Gọi hàm này trước khi giành trạng thái.
/// </summary>
internal static class PosBranchDocGuard
{
    /// <summary>
    /// Xem chứng từ theo id: danh sách đã lọc theo chi nhánh được xem nhưng mở theo id thì không — tài khoản chi
    /// nhánh A đọc được phiếu (giá nhập, NCC) của chi nhánh B. Trả true khi KHÔNG được xem.
    /// </summary>
    public static bool ReadDenied(HttpContext http, Guid? docBranchId)
    {
        var ctx = http.BranchContext();
        if (ctx == null || !ctx.StoreUsesBranches || ctx.AllowedBranchIds == null) return false;
        // Cùng quy tắc với ApplyBranchScope: phiếu chưa gán chi nhánh tính là của trụ sở.
        var branchId = docBranchId ?? ctx.HeadquarterBranchId ?? Guid.Empty;
        return !ctx.AllowedBranchIds.Contains(branchId);
    }

    public static async Task<string?> DeniedAsync(
        ZKTecoDbContext db, HttpContext http, Guid storeId, Guid? docBranchId, BranchAction action = BranchAction.Delete)
    {
        var ctx = http.BranchContext();
        if (ctx == null || !ctx.StoreUsesBranches) return null;
        var branchId = docBranchId ?? ctx.HeadquarterBranchId ?? await PosStockLotHelper.ResolveHqAsync(db, storeId);
        if (!ctx.CanAccess(branchId))
            return "Chứng từ thuộc chi nhánh bạn không được xem.";
        if (!ctx.RestrictWrites || ctx.UserId is not Guid userId) return null;
        if (await BranchStockService.CanActOnBranchAsync(db, userId, storeId, branchId, action)) return null;
        return action switch
        {
            BranchAction.Create => "Tài khoản không có quyền Thêm chứng từ ở chi nhánh này (Phân quyền chi nhánh).",
            BranchAction.Edit => "Tài khoản không có quyền Sửa chứng từ ở chi nhánh này (Phân quyền chi nhánh).",
            _ => "Tài khoản không có quyền Xóa / hủy chứng từ ở chi nhánh này (Phân quyền chi nhánh).",
        };
    }
}
