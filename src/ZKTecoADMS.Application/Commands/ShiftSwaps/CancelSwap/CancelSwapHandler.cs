using ScheduleNotifyText = ZKTecoADMS.Application.Commands.WorkSchedules.ScheduleNotifyText;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.ShiftSwaps.CancelSwap;

public class CancelSwapHandler(
    IRepository<ShiftSwapRequest> shiftSwapRepository,
    ISystemNotificationService notificationService,
    ILogger<CancelSwapHandler> logger
) : ICommandHandler<CancelSwapCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(
        CancelSwapCommand request,
        CancellationToken cancellationToken)
    {
        try
        {
            var swapRequest = await shiftSwapRepository.GetSingleAsync(
                filter: r => r.Id == request.SwapRequestId && r.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            if (swapRequest == null)
            {
                return AppResponse<bool>.Error("Yêu cầu đổi ca không tồn tại");
            }

            // Verify the canceller is the requester
            if (swapRequest.RequesterUserId != request.RequesterUserId)
            {
                return AppResponse<bool>.Error("Bạn không có quyền hủy yêu cầu này");
            }

            // Can only cancel pending or target accepted requests
            if (swapRequest.Status != ShiftSwapStatus.Pending && 
                swapRequest.Status != ShiftSwapStatus.TargetAccepted)
            {
                return AppResponse<bool>.Error("Không thể hủy yêu cầu đã được xử lý");
            }

            swapRequest.Status = ShiftSwapStatus.Cancelled;
            swapRequest.UpdatedAt = DateTime.UtcNow;

            await shiftSwapRepository.UpdateAsync(swapRequest, cancellationToken);

            try
            {
                // Người gửi = người xin → «Yêu cầu đổi ca đã hủy» / «Nguyễn Văn An: Bạn giữ Ca Chiều 14/11 như cũ»
                var info = await shiftSwapRepository.GetSingleAsync(
                    r => r.Id == swapRequest.Id,
                    includeProperties: [nameof(ShiftSwapRequest.TargetShift)],
                    cancellationToken: cancellationToken);
                var targetSlot = ScheduleNotifyText.ShiftOnDay(info?.TargetShift, swapRequest.TargetDate);
                await notificationService.CreateAndSendAsync(
                    swapRequest.TargetUserId, NotificationType.Info,
                    "Yêu cầu đổi ca đã hủy",
                    $"Bạn giữ {targetSlot} như cũ",
                    relatedUrl: ScheduleNotifyText.Link(swapRequest.TargetDate), relatedEntityId: swapRequest.Id, relatedEntityType: "ShiftSwap",
                    fromUserId: request.RequesterUserId, categoryCode: "shift", storeId: request.StoreId);
            }
            catch { /* Notification failure should not affect main operation */ }

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CancelSwap failed for {SwapRequestId}, store {StoreId}", request.SwapRequestId, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa hủy được yêu cầu đổi ca. Tải lại danh sách rồi hủy lại nếu vẫn còn."));
        }
    }
}
