using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Departments.DeleteDepartment;

public class DeleteDepartmentHandler(
    IRepository<Department> departmentRepository,
    IRepository<Employee> employeeRepository,
    ISystemNotificationService notificationService,
    ILogger<DeleteDepartmentHandler> logger
) : ICommandHandler<DeleteDepartmentCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(DeleteDepartmentCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var department = await departmentRepository.GetSingleAsync(
                filter: d => d.Id == request.Id && d.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            if (department == null)
            {
                return AppResponse<bool>.Error("Phòng ban không tồn tại");
            }

            // Check if there are child departments
            var hasChildren = await departmentRepository.ExistsAsync(
                filter: d => d.ParentDepartmentId == request.Id,
                cancellationToken: cancellationToken);

            if (hasChildren)
            {
                return AppResponse<bool>.Error("Không thể xóa phòng ban có phòng ban con. Vui lòng xóa các phòng ban con trước.");
            }

            // Check if there are employees in this department
            // Gồm cả nhân viên cũ chỉ lưu tên phòng ban dạng chữ.
            var deptName = department.Name;
            var hasEmployees = await employeeRepository.ExistsAsync(
                filter: e => e.DepartmentId == request.Id
                    || (e.StoreId == request.StoreId && e.DepartmentId == null && e.Department == deptName),
                cancellationToken: cancellationToken);

            if (hasEmployees)
            {
                return AppResponse<bool>.Error("Không thể xóa phòng ban có nhân viên. Vui lòng chuyển nhân viên sang phòng ban khác trước.");
            }

            var deptCode = department.Code;
            await departmentRepository.DeleteAsync(department, cancellationToken);

            try
            {
                await notificationService.CreateAndSendAsync(
                    targetUserId: null,
                    type: NotificationType.Warning,
                    // «Đã xóa phòng ban» / «Kế toán (KT)»
                    title: "Đã xóa phòng ban",
                    message: $"{deptName} ({deptCode})",
                    relatedEntityType: "Department",
                    categoryCode: "department",
                    storeId: request.StoreId);
            }
            catch { }

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "DeleteDepartment failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa xóa được phòng ban. Thử lại sau ít phút."));
        }
    }
}
