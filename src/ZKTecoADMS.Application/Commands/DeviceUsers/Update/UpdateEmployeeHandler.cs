using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.DeviceUsers;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Commands.DeviceUsers.Update;

public class UpdateDeviceUserHandler(
    IRepository<DeviceUser> employeeRepository,
    IRepository<DeviceCommand> deviceCmdRepository
    ) : ICommandHandler<UpdateDeviceUserCommand, AppResponse<DeviceUserDto>>
{
    public async Task<AppResponse<DeviceUserDto>> Handle(UpdateDeviceUserCommand request, CancellationToken cancellationToken)
    {
        var employee = await employeeRepository.GetByIdAsync(request.EmployeeId, cancellationToken: cancellationToken);
        if (employee == null)
        {
            return  AppResponse<DeviceUserDto>.Fail("Employee not found");
        }
        // Đổi PIN: kiểm trùng như lúc tạo (trước đây ghi đè người khác đang dùng PIN mới trên máy) và xóa PIN cũ khỏi
        // máy (trước đây PIN cũ + vân tay còn trên máy, lần chấm theo PIN cũ không còn ai nhận).
        var newPin = (request.PIN ?? "").Trim();
        if (string.IsNullOrEmpty(newPin))
            return AppResponse<DeviceUserDto>.Fail("PIN không hợp lệ.");
        var oldPin = employee.Pin;
        if (!string.Equals(oldPin, newPin, StringComparison.Ordinal))
        {
            var taken = await employeeRepository.GetAllAsync(
                u => u.DeviceId == employee.DeviceId && u.Pin == newPin && u.Id != employee.Id,
                cancellationToken: cancellationToken);
            if (taken.Count > 0)
                return AppResponse<DeviceUserDto>.Fail($"PIN {newPin} đã có người dùng khác trên máy.");
            if (!string.IsNullOrWhiteSpace(oldPin))
                await deviceCmdRepository.AddAsync(new DeviceCommand
                {
                    DeviceId = employee.DeviceId,
                    Command = ClockCommandBuilder.BuildDeleteEmployeeCommand(oldPin),
                    Priority = 10,
                    Status = CommandStatus.Created,
                    CommandType = DeviceCommandTypes.DeleteDeviceUser,
                    // Không trỏ bản ghi người dùng: máy báo xóa xong thì strategy xóa bản ghi theo id này — ở đây
                    // chỉ xóa PIN cũ trên máy, bản ghi vẫn giữ (đã đổi sang PIN mới).
                    ObjectReferenceId = Guid.Empty,
                }, cancellationToken);
        }
        employee.Pin = newPin;
        employee.Name = request.Name;
        employee.CardNumber = request.CardNumber;
        employee.Password = request.Password;
        employee.Privilege = request.Privilege;
        employee.IsActive = false;
        
        await employeeRepository.UpdateAsync(employee, cancellationToken);
        
        var cmd = new DeviceCommand
        {
            DeviceId = employee.DeviceId,
            Command = ClockCommandBuilder.BuildAddOrUpdateEmployeeCommand(employee),
            Priority = 10,
            Status = CommandStatus.Created,
            CommandType = DeviceCommandTypes.UpdateDeviceUser,
            ObjectReferenceId = employee.Id,
        };
        await deviceCmdRepository.AddAsync(cmd, cancellationToken);
        
        return AppResponse<DeviceUserDto>.Success(employee.Adapt<DeviceUserDto>());
    }
}