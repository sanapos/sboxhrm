using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Infrastructure.Services.DeviceOperations;

public class DeviceCmdService(IRepository<DeviceCommand> deviceCmdRepository, ILogger<DeviceCmdService> logger) : IDeviceCmdService
{
    public async Task<IEnumerable<DeviceCommand>> GetCreatedCommandsAsync(Guid deviceId)
    {
        logger.LogDebug("[DeviceCmdService] GetCreatedCommandsAsync for DeviceId: {DeviceId}", deviceId);
        
        var commands = await deviceCmdRepository.GetAllAsync(cmd => cmd.DeviceId == deviceId && cmd.Status == CommandStatus.Created);
        var commandList = commands.ToList();
        
        logger.LogDebug("[DeviceCmdService] Found {Count} commands with Status=Created for DeviceId: {DeviceId}", commandList.Count, deviceId);
        
        foreach (var cmd in commandList)
        {
            logger.LogInformation("[DeviceCmdService] Command: Id={Id}, Command={Cmd}, Status={Status}, CommandType={Type}", 
                cmd.Id, cmd.Command, cmd.Status, cmd.CommandType);
        }
        
        return commandList;
    }

    /// <summary>
    /// Get commands with status Created or Sent (not yet completed)
    /// </summary>
    public async Task<IEnumerable<DeviceCommand>> GetPendingCommandsAsync(Guid deviceId)
    {
        return await deviceCmdRepository.GetAllAsync(cmd => 
            cmd.DeviceId == deviceId && 
            (cmd.Status == CommandStatus.Created || cmd.Status == CommandStatus.Sent));
    }

    public async Task<bool> UpdateCommandStatusAsync(Guid commandId, CommandStatus status)
    {
        var command = await deviceCmdRepository.GetByIdAsync(commandId);
        if (command == null)
        {
            return false;
        }
        
        command.Status = status;
        if (status == CommandStatus.Sent)
        {
            command.SentAt = DateTime.Now;
        }
        
        return await deviceCmdRepository.UpdateAsync(command);
    }

    /// <summary>
    /// Lệnh máy vừa báo kết quả: CommandId KHÔNG duy nhất (nhiều nơi sinh id quay vòng ms % 10_000, bảng không dọn) —
    /// trước đây lấy bản đầu tiên bất kỳ, kể cả của máy / cửa hàng khác, ghi đè kết quả lệnh cũ còn lệnh mới kẹt «Sent».
    /// Lọc theo máy + ưu tiên lệnh đang chờ kết quả, mới nhất trước.
    /// </summary>
    private Task<DeviceCommand?> FindReportedAsync(long commandId, Guid? deviceId) =>
        deviceCmdRepository.GetSingleAsync(
            c => c.CommandId == commandId && (deviceId == null || c.DeviceId == deviceId),
            orderBy: q => q
                .OrderBy(c => c.Status == CommandStatus.Sent ? 0 : c.Status == CommandStatus.Created ? 1 : 2)
                .ThenByDescending(c => c.CreatedAt));

    public async Task<bool> UpdateCommandAfterExecutedAsync(ClockCommandResponse response, Guid? deviceId = null)
    {
        var command = await FindReportedAsync(response.CommandId, deviceId);
        if (command == null)
        {
            return false;
        }
        
        command.Status = response.IsSuccess ? CommandStatus.Success : CommandStatus.Failed;
        command.ResponseData = response.CMD;
        command.ErrorMessage = response.Message;
        command.Return = response.Return;
        command.CompletedAt = DateTime.Now;
        
        return await deviceCmdRepository.UpdateAsync(command);
    }

    public async Task<bool> UpdateCommandAcknowledgedAsync(ClockCommandResponse response, Guid? deviceId = null)
    {
        var command = await FindReportedAsync(response.CommandId, deviceId);
        if (command == null)
        {
            return false;
        }

        command.Status = CommandStatus.Sent;
        command.ResponseData = response.CMD;
        command.ErrorMessage = response.Message;
        command.Return = response.Return;
        command.SentAt ??= DateTime.Now;
        return await deviceCmdRepository.UpdateAsync(command);
    }

    public async Task<(DeviceCommandTypes, Guid)> GetCommandTypesAndIdAsync(long commandId, Guid? deviceId = null)
    {
        var command = await FindReportedAsync(commandId, deviceId);
        if (command == null)
        {
            throw new KeyNotFoundException($"Device command with ID {commandId} not found.");
        }
        
        return (command.CommandType, command.ObjectReferenceId);
    }
}