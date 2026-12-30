using ZKTecoADMS.Application.DTOs.Transactions;
using ZKTecoADMS.Application.Helpers;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Transactions;

// Create Payment Transaction Command
public record CreatePaymentTransactionCommand(
    Guid? EmployeeUserId,
    Guid? EmployeeId,
    string Type,
    int? ForMonth,
    int? ForYear,
    DateTime TransactionDate,
    decimal Amount,
    string? Description,
    string? PaymentMethod,
    string? Note,
    Guid? AdvanceRequestId,
    Guid? PayslipId,
    Guid? PerformedById) : ICommand<AppResponse<PaymentTransactionDto>>;

public class CreatePaymentTransactionHandler(
    IRepository<PaymentTransaction> transactionRepository,
    IRepository<Employee> employeeRepository,
    ILogger<CreatePaymentTransactionHandler> logger
) : ICommandHandler<CreatePaymentTransactionCommand, AppResponse<PaymentTransactionDto>>
{
    public async Task<AppResponse<PaymentTransactionDto>> Handle(CreatePaymentTransactionCommand request, CancellationToken cancellationToken)
    {
        try
        {
            // Determine EmployeeId: use EmployeeId directly, or fall back to EmployeeUserId as EmployeeId
            var employeeId = request.EmployeeId ?? request.EmployeeUserId;
            if (!employeeId.HasValue || employeeId == Guid.Empty)
            {
                return AppResponse<PaymentTransactionDto>.Error("Employee not found");
            }

            // Verify employee exists
            var employee = await employeeRepository.GetByIdAsync(employeeId.Value, cancellationToken: cancellationToken);
            if (employee == null)
            {
                return AppResponse<PaymentTransactionDto>.Error("Employee not found");
            }

            var transaction = new PaymentTransaction
            {
                EmployeeId = employeeId,
                EmployeeUserId = employee.ApplicationUserId.HasValue && employee.ApplicationUserId != Guid.Empty 
                    ? employee.ApplicationUserId : null,
                Type = request.Type,
                ForMonth = request.ForMonth ?? request.TransactionDate.Month,
                ForYear = request.ForYear ?? request.TransactionDate.Year,
                TransactionDate = request.TransactionDate,
                Amount = request.Amount,
                Description = request.Description,
                PaymentMethod = request.PaymentMethod,
                Note = request.Note,
                AdvanceRequestId = request.AdvanceRequestId,
                PayslipId = request.PayslipId,
                PerformedById = request.PerformedById,
                Status = "Pending"
            };

            var created = await transactionRepository.AddAsync(transaction, cancellationToken);
            var result = await transactionRepository.GetByIdAsync(
                created.Id, 
                [nameof(PaymentTransaction.Employee), nameof(PaymentTransaction.EmployeeUser)], 
                cancellationToken: cancellationToken);

            return AppResponse<PaymentTransactionDto>.Success(result!.Adapt<PaymentTransactionDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CreatePaymentTransaction failed for {EmployeeId}", request.EmployeeId);
            return AppResponse<PaymentTransactionDto>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu xong phiếu thưởng/phạt. Tải lại danh sách, chưa thấy phiếu thì lập lại."));
        }
    }
}

// Update Transaction Status Command
public record UpdateTransactionStatusCommand(
    Guid Id,
    string Status,
    Guid? PerformedById) : ICommand<AppResponse<PaymentTransactionDto>>;

public class UpdateTransactionStatusHandler(
    IRepository<PaymentTransaction> transactionRepository,
    ILogger<UpdateTransactionStatusHandler> logger
) : ICommandHandler<UpdateTransactionStatusCommand, AppResponse<PaymentTransactionDto>>
{
    public async Task<AppResponse<PaymentTransactionDto>> Handle(UpdateTransactionStatusCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var transaction = await transactionRepository.GetByIdAsync(
                request.Id, 
                [nameof(PaymentTransaction.Employee), nameof(PaymentTransaction.EmployeeUser)], 
                cancellationToken: cancellationToken);
            if (transaction == null)
            {
                return AppResponse<PaymentTransactionDto>.Error("Transaction not found");
            }

            var previousStatus = transaction.Status;
            transaction.Status = request.Status;
            transaction.PerformedById = request.PerformedById;

            await transactionRepository.UpdateAsync(transaction, cancellationToken);

            return AppResponse<PaymentTransactionDto>.Success(transaction.Adapt<PaymentTransactionDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "UpdateTransactionStatus failed for {Id}", request.Id);
            return AppResponse<PaymentTransactionDto>.Error(UserErrorText.For(ex, "Máy chủ chưa đổi được trạng thái phiếu thưởng/phạt. Tải lại danh sách rồi thử lại."));
        }
    }
}

// Delete Transaction Command
public record DeletePaymentTransactionCommand(Guid Id) : ICommand<AppResponse<bool>>;

public class DeletePaymentTransactionHandler(
    IRepository<PaymentTransaction> transactionRepository,
    ILogger<DeletePaymentTransactionHandler> logger
) : ICommandHandler<DeletePaymentTransactionCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(DeletePaymentTransactionCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var transaction = await transactionRepository.GetByIdAsync(request.Id, cancellationToken: cancellationToken);
            if (transaction == null)
            {
                return AppResponse<bool>.Error("Transaction not found");
            }

            await transactionRepository.DeleteAsync(transaction, cancellationToken);
            
            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "DeletePaymentTransaction failed for {Id}", request.Id);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa xóa được phiếu thưởng/phạt. Tải lại danh sách rồi xóa lại nếu vẫn còn."));
        }
    }
}

// Update Payment Transaction Command (edit fields)
public record UpdatePaymentTransactionCommand(
    Guid Id,
    string? Type,
    decimal? Amount,
    string? Description,
    string? Note,
    DateTime? TransactionDate,
    int? ForMonth,
    int? ForYear) : ICommand<AppResponse<PaymentTransactionDto>>;

public class UpdatePaymentTransactionHandler(
    IRepository<PaymentTransaction> transactionRepository,
    ILogger<UpdatePaymentTransactionHandler> logger
) : ICommandHandler<UpdatePaymentTransactionCommand, AppResponse<PaymentTransactionDto>>
{
    public async Task<AppResponse<PaymentTransactionDto>> Handle(UpdatePaymentTransactionCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var transaction = await transactionRepository.GetByIdAsync(
                request.Id,
                [nameof(PaymentTransaction.Employee), nameof(PaymentTransaction.EmployeeUser)],
                cancellationToken: cancellationToken);
            if (transaction == null)
            {
                return AppResponse<PaymentTransactionDto>.Error("Transaction not found");
            }

            if (transaction.Status == "Completed")
            {
                return AppResponse<PaymentTransactionDto>.Error("Cannot edit completed transaction. Please unapprove first.");
            }

            if (request.Type != null) transaction.Type = request.Type;
            if (request.Amount.HasValue) transaction.Amount = request.Amount.Value;
            if (request.Description != null) transaction.Description = request.Description;
            if (request.Note != null) transaction.Note = request.Note;
            if (request.TransactionDate.HasValue) transaction.TransactionDate = request.TransactionDate.Value;
            if (request.ForMonth.HasValue) transaction.ForMonth = request.ForMonth.Value;
            if (request.ForYear.HasValue) transaction.ForYear = request.ForYear.Value;

            await transactionRepository.UpdateAsync(transaction, cancellationToken);

            return AppResponse<PaymentTransactionDto>.Success(transaction.Adapt<PaymentTransactionDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "UpdatePaymentTransaction failed for {Id}", request.Id);
            return AppResponse<PaymentTransactionDto>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu được phiếu thưởng/phạt. Thử lại sau ít phút."));
        }
    }
}
