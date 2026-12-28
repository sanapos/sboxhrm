using ZKTecoADMS.Application.Helpers;
using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/settings/[controller]")]
public class HolidaysController(IRepository<Holiday> repository) : AuthenticatedControllerBase
{
    // Mọi nhân viên được xem ngày lễ: màn chấm công / tổng hợp công của chính NV phải tính ngày lễ
    // giống quản lý. Thêm / sửa / xóa vẫn cần quyền module Holiday.
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    public async Task<ActionResult<AppResponse<List<HolidayDto>>>> GetHolidays([FromQuery] int? year = null)
    {
        var targetYear = year ?? VnTimeHelper.NowVnWall().Year;
        var storeId = RequiredStoreId;
        
        // Ngày lễ của năm + ngày lễ «lặp hằng năm» tạo ở năm trước (quy đổi sang năm đang xem).
        var holidays = await repository.GetAllAsync(
            filter: h => h.StoreId == storeId && (h.Date.Year == targetYear || (h.IsRecurring && h.Date.Year < targetYear)),
            orderBy: q => q.OrderBy(h => h.Date));

        return Ok(AppResponse<List<HolidayDto>>.Success(ForYear(holidays, targetYear)));
    }

    /// <summary>
    /// Danh sách ngày lễ của [year]: bản ghi đúng năm + bản ghi lặp hằng năm của năm trước (đổi sang [year]).
    /// Bỏ bản lặp nếu năm đó đã có ngày lễ cùng ngày; 29/02 lặp chỉ hiện ở năm nhuận.
    /// </summary>
    public static List<HolidayDto> ForYear(IEnumerable<Holiday> holidays, int year)
    {
        var list = holidays.ToList();
        var exact = list.Where(h => h.Date.Year == year).ToList();
        var taken = exact.Select(h => (h.Date.Month, h.Date.Day)).ToHashSet();
        var result = exact.Select(h => ToDto(h, h.Date, false)).ToList();
        foreach (var h in list.Where(h => h.IsRecurring && h.Date.Year < year).OrderByDescending(h => h.Date.Year))
        {
            if (h.Date.Month == 2 && h.Date.Day == 29 && !DateTime.IsLeapYear(year)) continue;
            if (!taken.Add((h.Date.Month, h.Date.Day))) continue;
            result.Add(ToDto(h, new DateTime(year, h.Date.Month, h.Date.Day, h.Date.Hour, h.Date.Minute, 0, h.Date.Kind), true));
        }
        return result.OrderBy(d => d.Date).ToList();
    }

    static HolidayDto ToDto(Holiday h, DateTime date, bool projected) => new()
    {
        Id = h.Id,
        Name = h.Name,
        Date = date,
        Description = h.Description,
        IsRecurring = h.IsRecurring,
        Region = h.Region,
        SalaryRate = h.SalaryRate,
        Category = h.Category,
        EmployeeIds = string.IsNullOrEmpty(h.EmployeeIds) ? null : JsonSerializer.Deserialize<List<string>>(h.EmployeeIds),
        IsProjected = projected,
        OriginYear = projected ? h.Date.Year : null,
    };

    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Holiday", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<HolidayDto>>> GetHoliday(Guid id)
    {
        var storeId = RequiredStoreId;
        
        // Filter by StoreId for multi-tenant data isolation
        var holiday = await repository.GetSingleAsync(
            h => h.Id == id && h.StoreId == storeId);
        if (holiday == null)
        {
            return Ok(AppResponse<HolidayDto>.Error("Holiday not found"));
        }
        
        var dto = new HolidayDto
        {
            Id = holiday.Id,
            Name = holiday.Name,
            Date = holiday.Date,
            Description = holiday.Description,
            IsRecurring = holiday.IsRecurring,
            Region = holiday.Region,
            SalaryRate = holiday.SalaryRate,
            Category = holiday.Category,
            EmployeeIds = string.IsNullOrEmpty(holiday.EmployeeIds) ? null : JsonSerializer.Deserialize<List<string>>(holiday.EmployeeIds)
        };
        
        return Ok(AppResponse<HolidayDto>.Success(dto));
    }

    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Holiday", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<HolidayDto>>> CreateHoliday([FromBody] CreateHolidayRequest request)
    {
        var storeId = RequiredStoreId;
        
        var holiday = new Holiday
        {
            StoreId = storeId,
            Name = request.Name,
            Date = request.Date,
            Description = request.Description,
            IsRecurring = request.IsRecurring,
            IsActive = true,
            Region = request.Region ?? "Vietnam",
            SalaryRate = request.SalaryRate,
            Category = request.Category,
            EmployeeIds = request.EmployeeIds != null && request.EmployeeIds.Count > 0 ? JsonSerializer.Serialize(request.EmployeeIds) : null
        };
        
        await repository.AddAsync(holiday);
        
        var dto = new HolidayDto
        {
            Id = holiday.Id,
            Name = holiday.Name,
            Date = holiday.Date,
            Description = holiday.Description,
            IsRecurring = holiday.IsRecurring,
            Region = holiday.Region,
            SalaryRate = holiday.SalaryRate,
            Category = holiday.Category,
            EmployeeIds = string.IsNullOrEmpty(holiday.EmployeeIds) ? null : JsonSerializer.Deserialize<List<string>>(holiday.EmployeeIds)
        };
        
        return Ok(AppResponse<HolidayDto>.Success(dto));
    }

    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Holiday", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<HolidayDto>>> UpdateHoliday(Guid id, [FromBody] UpdateHolidayRequest request)
    {
        var storeId = RequiredStoreId;
        
        // Filter by StoreId for multi-tenant data isolation
        var holiday = await repository.GetSingleAsync(
            h => h.Id == id && h.StoreId == storeId);
        if (holiday == null)
        {
            return Ok(AppResponse<HolidayDto>.Error("Holiday not found"));
        }
        
        holiday.Name = request.Name;
        holiday.Date = request.Date;
        holiday.Description = request.Description;
        holiday.IsRecurring = request.IsRecurring;
        holiday.Region = request.Region ?? holiday.Region;
        holiday.SalaryRate = request.SalaryRate;
        holiday.Category = request.Category;
        holiday.EmployeeIds = request.EmployeeIds != null && request.EmployeeIds.Count > 0 ? JsonSerializer.Serialize(request.EmployeeIds) : null;
        
        await repository.UpdateAsync(holiday);
        
        var dto = new HolidayDto
        {
            Id = holiday.Id,
            Name = holiday.Name,
            Date = holiday.Date,
            Description = holiday.Description,
            IsRecurring = holiday.IsRecurring,
            Region = holiday.Region,
            SalaryRate = holiday.SalaryRate,
            Category = holiday.Category,
            EmployeeIds = string.IsNullOrEmpty(holiday.EmployeeIds) ? null : JsonSerializer.Deserialize<List<string>>(holiday.EmployeeIds)
        };
        
        return Ok(AppResponse<HolidayDto>.Success(dto));
    }

    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Holiday", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteHoliday(Guid id)
    {
        var storeId = RequiredStoreId;
        
        // Filter by StoreId for multi-tenant data isolation
        var holiday = await repository.GetSingleAsync(
            h => h.Id == id && h.StoreId == storeId);
        if (holiday == null)
        {
            return Ok(AppResponse<bool>.Error("Holiday not found"));
        }
        
        await repository.DeleteAsync(holiday);
        return Ok(AppResponse<bool>.Success(true));
    }
}

public class HolidayDto
{
    /// <summary>Ngày lễ lặp hằng năm tạo ở năm khác, đã quy đổi sang năm đang xem.</summary>
    public bool IsProjected { get; set; }
    public int? OriginYear { get; set; }

    public Guid Id { get; set; }
    public string Name { get; set; } = string.Empty;
    public DateTime Date { get; set; }
    public string? Description { get; set; }
    public bool IsRecurring { get; set; }
    public string? Region { get; set; }
    public double SalaryRate { get; set; } = 3.0;
    public string Category { get; set; } = "Ngày nghỉ chính thức";
    public List<string>? EmployeeIds { get; set; }
}

public class CreateHolidayRequest
{
    public string Name { get; set; } = string.Empty;
    public DateTime Date { get; set; }
    public string? Description { get; set; }
    public bool IsRecurring { get; set; } = true;
    public string? Region { get; set; }
    public double SalaryRate { get; set; } = 3.0;
    public string Category { get; set; } = "Ngày nghỉ chính thức";
    public List<string>? EmployeeIds { get; set; }
}

public class UpdateHolidayRequest
{
    public string Name { get; set; } = string.Empty;
    public DateTime Date { get; set; }
    public string? Description { get; set; }
    public bool IsRecurring { get; set; }
    public string? Region { get; set; }
    public double SalaryRate { get; set; } = 3.0;
    public string Category { get; set; } = "Ngày nghỉ chính thức";
    public List<string>? EmployeeIds { get; set; }
}

