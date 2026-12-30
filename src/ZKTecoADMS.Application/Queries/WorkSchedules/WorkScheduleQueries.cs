using System.Linq.Expressions;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.WorkSchedules;
using ZKTecoADMS.Application.DTOs.Commons;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Queries.WorkSchedules;

// Get All Work Schedules Query (for Admin/Manager)
public record GetWorkSchedulesQuery(
    Guid StoreId,
    int Page = 1,
    int PageSize = 50,
    Guid? EmployeeUserId = null,
    DateTime? FromDate = null,
    DateTime? ToDate = null,
    Guid? ShiftId = null,
    bool? IsDayOff = null,
    HashSet<Guid>? AllowedEmployeeIds = null) : IQuery<AppResponse<PagedResult<WorkScheduleDto>>>;

public class GetWorkSchedulesHandler(
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<Employee> employeeRepository,
    ILogger<GetWorkSchedulesHandler> logger
) : IQueryHandler<GetWorkSchedulesQuery, AppResponse<PagedResult<WorkScheduleDto>>>
{
    public async Task<AppResponse<PagedResult<WorkScheduleDto>>> Handle(GetWorkSchedulesQuery request, CancellationToken cancellationToken)
    {
        try
        {
            Guid? filterEmployeeId = null;
            if (request.EmployeeUserId.HasValue)
            {
                var employee = await employeeRepository.GetSingleAsync(
                    filter: e => (e.ApplicationUserId == request.EmployeeUserId.Value || e.Id == request.EmployeeUserId.Value)
                                 && e.StoreId == request.StoreId,
                    cancellationToken: cancellationToken);
                if (employee == null)
                {
                    return AppResponse<PagedResult<WorkScheduleDto>>.Success(
                        new PagedResult<WorkScheduleDto>([], 0, request.Page, request.PageSize));
                }
                filterEmployeeId = employee.Id;
            }

            // Phạm vi xem (null = cả cửa hàng): WorkSchedule.EmployeeUserId thực là Employee.Id.
            var scoped = request.AllowedEmployeeIds != null;
            var allowedEmployees = request.AllowedEmployeeIds ?? new HashSet<Guid>();

            Expression<Func<WorkSchedule, bool>> filter = w => w.StoreId == request.StoreId
                && (!scoped || allowedEmployees.Contains(w.EmployeeUserId));

            if (filterEmployeeId.HasValue || request.ShiftId.HasValue ||
                request.FromDate.HasValue || request.ToDate.HasValue || request.IsDayOff.HasValue)
            {
                var empId = filterEmployeeId;
                filter = w =>
                    w.StoreId == request.StoreId &&
                    (!scoped || allowedEmployees.Contains(w.EmployeeUserId)) &&
                    (!empId.HasValue || w.EmployeeUserId == empId.Value) &&
                    (!request.ShiftId.HasValue || w.ShiftId == request.ShiftId.Value) &&
                    (!request.FromDate.HasValue || w.Date >= request.FromDate.Value) &&
                    (!request.ToDate.HasValue || w.Date <= request.ToDate.Value) &&
                    (!request.IsDayOff.HasValue || w.IsDayOff == request.IsDayOff.Value);
            }

            var totalCount = await workScheduleRepository.CountAsync(filter, cancellationToken);

            var items = await workScheduleRepository.GetAllWithIncludeAsync(
                filter: filter,
                orderBy: q => q.OrderByDescending(w => w.Date),
                includes: q => q.Include(w => w.Employee).Include(w => w.Shift),
                skip: (request.Page - 1) * request.PageSize,
                take: request.PageSize,
                cancellationToken: cancellationToken);

            var result = new PagedResult<WorkScheduleDto>(
                items.Adapt<List<WorkScheduleDto>>(),
                totalCount,
                request.Page,
                request.PageSize);

            return AppResponse<PagedResult<WorkScheduleDto>>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetWorkSchedules failed for {EmployeeUserId}, store {StoreId}", request.EmployeeUserId, request.StoreId);
            return AppResponse<PagedResult<WorkScheduleDto>>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được lịch làm việc. Thử lại sau ít phút."));
        }
    }
}

// Get Work Schedule by Id Query
public record GetWorkScheduleByIdQuery(Guid StoreId, Guid Id) : IQuery<AppResponse<WorkScheduleDto>>;

public class GetWorkScheduleByIdHandler(
    IRepository<WorkSchedule> workScheduleRepository,
    ILogger<GetWorkScheduleByIdHandler> logger
) : IQueryHandler<GetWorkScheduleByIdQuery, AppResponse<WorkScheduleDto>>
{
    public async Task<AppResponse<WorkScheduleDto>> Handle(GetWorkScheduleByIdQuery request, CancellationToken cancellationToken)
    {
        try
        {
            var schedule = await workScheduleRepository.GetSingleAsync(
                filter: w => w.Id == request.Id && w.StoreId == request.StoreId,
                includeProperties: ["Employee", "Shift"],
                cancellationToken: cancellationToken);
            
            if (schedule == null)
            {
                return AppResponse<WorkScheduleDto>.Error("Work schedule not found");
            }

            return AppResponse<WorkScheduleDto>.Success(schedule.Adapt<WorkScheduleDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetWorkScheduleById failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<WorkScheduleDto>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được lịch làm việc. Thử lại sau ít phút."));
        }
    }
}

// Get My Work Schedules Query (for Employee)
public record GetMyWorkSchedulesQuery(
    Guid StoreId,
    Guid EmployeeUserId,
    int Page = 1,
    int PageSize = 50,
    DateTime? FromDate = null,
    DateTime? ToDate = null) : IQuery<AppResponse<PagedResult<WorkScheduleDto>>>;

public class GetMyWorkSchedulesHandler(
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<Employee> employeeRepository,
    ILogger<GetMyWorkSchedulesHandler> logger
) : IQueryHandler<GetMyWorkSchedulesQuery, AppResponse<PagedResult<WorkScheduleDto>>>
{
    public async Task<AppResponse<PagedResult<WorkScheduleDto>>> Handle(GetMyWorkSchedulesQuery request, CancellationToken cancellationToken)
    {
        try
        {
            // CurrentUserId is ApplicationUser.Id, but EmployeeUserId column stores Employee.Id
            var employee = await employeeRepository.GetSingleAsync(
                filter: e => (e.ApplicationUserId == request.EmployeeUserId || e.Id == request.EmployeeUserId) && e.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            if (employee == null)
                return AppResponse<PagedResult<WorkScheduleDto>>.Success(new PagedResult<WorkScheduleDto>([], 0, request.Page, request.PageSize));

            var employeeId = employee.Id;
            Expression<Func<WorkSchedule, bool>> filter = w => w.EmployeeUserId == employeeId && w.StoreId == request.StoreId;

            if (request.FromDate.HasValue || request.ToDate.HasValue)
            {
                var fromDate = request.FromDate;
                var toDate = request.ToDate;
                filter = w => w.EmployeeUserId == employeeId &&
                             w.StoreId == request.StoreId &&
                             (!fromDate.HasValue || w.Date >= fromDate.Value) &&
                             (!toDate.HasValue || w.Date <= toDate.Value);
            }

            var totalCount = await workScheduleRepository.CountAsync(filter, cancellationToken);

            var items = await workScheduleRepository.GetAllWithIncludeAsync(
                filter: filter,
                orderBy: q => q.OrderByDescending(w => w.Date),
                includes: q => q.Include(w => w.Employee).Include(w => w.Shift),
                skip: (request.Page - 1) * request.PageSize,
                take: request.PageSize,
                cancellationToken: cancellationToken);

            var result = new PagedResult<WorkScheduleDto>(
                items.Adapt<List<WorkScheduleDto>>(),
                totalCount,
                request.Page,
                request.PageSize);

            return AppResponse<PagedResult<WorkScheduleDto>>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetMyWorkSchedules failed for {EmployeeUserId}, store {StoreId}", request.EmployeeUserId, request.StoreId);
            return AppResponse<PagedResult<WorkScheduleDto>>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được lịch làm việc. Thử lại sau ít phút."));
        }
    }
}

// Get My Schedule Registrations Query (for employees)
public record GetMyScheduleRegistrationsQuery(
    Guid StoreId,
    Guid EmployeeUserId,
    int Page = 1,
    int PageSize = 50,
    DateTime? FromDate = null,
    DateTime? ToDate = null) : IQuery<AppResponse<PagedResult<ScheduleRegistrationDto>>>;

public class GetMyScheduleRegistrationsHandler(
    IRepository<ScheduleRegistration> registrationRepository,
    IRepository<Employee> employeeRepository,
    IRepository<ShiftTemplate> shiftTemplateRepository,
    ILogger<GetMyScheduleRegistrationsHandler> logger
) : IQueryHandler<GetMyScheduleRegistrationsQuery, AppResponse<PagedResult<ScheduleRegistrationDto>>>
{
    public async Task<AppResponse<PagedResult<ScheduleRegistrationDto>>> Handle(GetMyScheduleRegistrationsQuery request, CancellationToken cancellationToken)
    {
        try
        {
            var employee = await employeeRepository.GetSingleAsync(
                filter: e => (e.ApplicationUserId == request.EmployeeUserId || e.Id == request.EmployeeUserId) && e.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            if (employee == null)
                return AppResponse<PagedResult<ScheduleRegistrationDto>>.Success(new PagedResult<ScheduleRegistrationDto>([], 0, request.Page, request.PageSize));

            var employeeId = employee.Id;
            Expression<Func<ScheduleRegistration, bool>> filter = r => r.EmployeeUserId == employeeId && r.StoreId == request.StoreId;

            if (request.FromDate.HasValue || request.ToDate.HasValue)
            {
                var fromDate = request.FromDate;
                var toDate = request.ToDate;
                filter = r => r.EmployeeUserId == employeeId &&
                             r.StoreId == request.StoreId &&
                             (!fromDate.HasValue || r.Date >= fromDate.Value) &&
                             (!toDate.HasValue || r.Date <= toDate.Value);
            }

            var totalCount = await registrationRepository.CountAsync(filter, cancellationToken);

            var items = await registrationRepository.GetAllWithIncludeAsync(
                filter: filter,
                orderBy: q => q.OrderByDescending(r => r.Date),
                includes: q => q.Include(r => r.Employee).Include(r => r.Shift).Include(r => r.ApprovedBy)
                    .Include(r => r.ApprovalRecords),
                skip: (request.Page - 1) * request.PageSize,
                take: request.PageSize,
                cancellationToken: cancellationToken);

            var dtos = items.Adapt<List<ScheduleRegistrationDto>>();
            await ReplaceShiftNames.FillAsync(dtos, shiftTemplateRepository, cancellationToken);
            var result = new PagedResult<ScheduleRegistrationDto>(
                dtos,
                totalCount,
                request.Page,
                request.PageSize);

            return AppResponse<PagedResult<ScheduleRegistrationDto>>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetMyScheduleRegistrations failed for {EmployeeUserId}, store {StoreId}", request.EmployeeUserId, request.StoreId);
            return AppResponse<PagedResult<ScheduleRegistrationDto>>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được danh sách đăng ký lịch. Thử lại sau ít phút."));
        }
    }
}

// Get Schedule Registrations Query
public record GetScheduleRegistrationsQuery(
    Guid StoreId,
    int Page = 1,
    int PageSize = 50,
    Guid? EmployeeUserId = null,
    ScheduleRegistrationStatus? Status = null,
    DateTime? FromDate = null,
    DateTime? ToDate = null,
    Guid? PendingForApproverId = null,
    // Phạm vi xem (null = cả cửa hàng). ScheduleRegistration.EmployeeUserId thực là Employee.Id.
    HashSet<Guid>? AllowedEmployeeIds = null) : IQuery<AppResponse<PagedResult<ScheduleRegistrationDto>>>;

public class GetScheduleRegistrationsHandler(
    IRepository<ScheduleRegistration> registrationRepository,
    IRepository<Employee> employeeRepository,
    IRepository<ShiftTemplate> shiftTemplateRepository,
    ILogger<GetScheduleRegistrationsHandler> logger
) : IQueryHandler<GetScheduleRegistrationsQuery, AppResponse<PagedResult<ScheduleRegistrationDto>>>
{
    public async Task<AppResponse<PagedResult<ScheduleRegistrationDto>>> Handle(GetScheduleRegistrationsQuery request, CancellationToken cancellationToken)
    {
        try
        {
            Guid? filterEmployeeId = null;
            if (request.EmployeeUserId.HasValue)
            {
                var employee = await employeeRepository.GetSingleAsync(
                    filter: e => (e.ApplicationUserId == request.EmployeeUserId.Value || e.Id == request.EmployeeUserId.Value)
                                 && e.StoreId == request.StoreId,
                    cancellationToken: cancellationToken);
                if (employee == null)
                {
                    return AppResponse<PagedResult<ScheduleRegistrationDto>>.Success(
                        new PagedResult<ScheduleRegistrationDto>([], 0, request.Page, request.PageSize));
                }
                filterEmployeeId = employee.Id;
            }

            var regScoped = request.AllowedEmployeeIds != null;
            var regAllowed = request.AllowedEmployeeIds ?? new HashSet<Guid>();
            Expression<Func<ScheduleRegistration, bool>> filter = r => r.StoreId == request.StoreId
                && (!regScoped || regAllowed.Contains(r.EmployeeUserId));

            if (filterEmployeeId.HasValue || request.Status.HasValue ||
                request.FromDate.HasValue || request.ToDate.HasValue ||
                request.PendingForApproverId.HasValue)
            {
                var empId = filterEmployeeId;
                var pendingApproverId = request.PendingForApproverId;
                filter = r =>
                    r.StoreId == request.StoreId &&
                    (!regScoped || regAllowed.Contains(r.EmployeeUserId)) &&
                    (!empId.HasValue || r.EmployeeUserId == empId.Value) &&
                    (!request.Status.HasValue || r.Status == request.Status.Value) &&
                    (!request.FromDate.HasValue || r.Date >= request.FromDate.Value) &&
                    (!request.ToDate.HasValue || r.Date <= request.ToDate.Value) &&
                    (!pendingApproverId.HasValue ||
                        (r.Status == ScheduleRegistrationStatus.Pending &&
                         r.ApprovalRecords.Any(ar =>
                             ar.Status == ApprovalStatus.Pending &&
                             ar.AssignedUserId == pendingApproverId.Value)));
            }

            var totalCount = await registrationRepository.CountAsync(filter, cancellationToken);

            var items = await registrationRepository.GetAllWithIncludeAsync(
                filter: filter,
                orderBy: q => q.OrderByDescending(r => r.Date),
                includes: q => q.Include(r => r.Employee).Include(r => r.Shift).Include(r => r.ApprovedBy)
                    .Include(r => r.ApprovalRecords),
                skip: (request.Page - 1) * request.PageSize,
                take: request.PageSize,
                cancellationToken: cancellationToken);

            var dtos = items.Adapt<List<ScheduleRegistrationDto>>();
            await ReplaceShiftNames.FillAsync(dtos, shiftTemplateRepository, cancellationToken);
            var result = new PagedResult<ScheduleRegistrationDto>(
                dtos,
                totalCount,
                request.Page,
                request.PageSize);

            return AppResponse<PagedResult<ScheduleRegistrationDto>>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetScheduleRegistrations failed for {EmployeeUserId}, store {StoreId}", request.EmployeeUserId, request.StoreId);
            return AppResponse<PagedResult<ScheduleRegistrationDto>>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được danh sách đăng ký lịch. Thử lại sau ít phút."));
        }
    }
}

/// <summary>Phiếu đổi ca: điền tên ca bị thay để màn duyệt ghi «Đổi Ca Sáng → Ca Chiều».</summary>
internal static class ReplaceShiftNames
{
    public static async Task FillAsync(
        List<ScheduleRegistrationDto> dtos, IRepository<ShiftTemplate> shifts, CancellationToken ct)
    {
        var ids = dtos.Where(d => d.ReplaceShiftId.HasValue).Select(d => d.ReplaceShiftId!.Value).Distinct().ToList();
        if (ids.Count == 0) return;
        var names = (await shifts.GetAllAsync(t => ids.Contains(t.Id), cancellationToken: ct))
            .ToDictionary(t => t.Id, t => t.Name);
        foreach (var d in dtos)
            if (d.ReplaceShiftId is Guid id && names.TryGetValue(id, out var n))
                d.ReplaceShiftName = n;
    }
}
