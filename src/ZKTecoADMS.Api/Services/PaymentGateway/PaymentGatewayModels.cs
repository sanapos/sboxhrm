using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

/// <summary>Kết quả parse webhook từ cổng thanh toán.</summary>
public sealed record PaymentWebhookPayload(
    bool IsSuccess,
    string? TransactionCode,
    string? ExternalOrderId,
    string? ClientId,
    string? VaAccountNumber,
    string? TransferContent,
    decimal? Amount,
    DateTime? TransactionAt,
    string? RawJson,
    string? ErrorMessage,
    // Giao dịch tiền ra (Tingee type=debit) — không phải khoản thu, không được khớp đơn.
    bool IsDebit = false);

public sealed record WebhookProcessResult(
    string ResponseCode,
    string Message,
    bool AlreadyProcessed,
    Guid? StoreId,
    Guid? TransferIntentId,
    string? OrderNo,
    decimal? Amount);

public sealed record NotificationCreditBalanceDto(
    int RemainingCount,
    int TotalGranted,
    int TotalConsumed);

public sealed record TransferPaymentIntentDto(
    Guid Id,
    Guid? SaleOrderId,
    string ExternalOrderId,
    string? OrderNo,
    decimal AmountExpected,
    string Provider,
    string Status,
    string? ProviderTransactionCode,
    string? TransferContent,
    DateTime? ConfirmedAt,
    DateTime? CompletedAt,
    DateTime ExpiresAt,
    string? TableName,
    DateTime CreatedAt,
    // Báo cáo đối soát: số tiền THỰC nhận (bóc từ webhook — AmountExpected là số cần thu của đơn, lệch khi
    // thiếu / thừa tiền), trạng thái + cách thu của đơn gắn với lệnh (null = không gắn đơn / đơn đã xóa).
    decimal? AmountReceived = null,
    string? OrderStatus = null,
    string? OrderPaymentMethod = null,
    // Dòng do webhook tự tạo vì tiền về không có lệnh chờ nào (khác lệnh POS tạo trước rồi chưa gắn đơn).
    bool Standalone = false,
    // «Đã xử lý» trên báo cáo đối soát (TransferReview — nhúng trong TransferContent, đã bóc ra khỏi nội dung).
    DateTime? ReviewedAt = null,
    string? ReviewedBy = null,
    string? ReviewNote = null,
    // App không được tự chốt đơn theo lệnh này (thiếu tiền / chuyển trùng / hết lượt / loa chưa xác thực).
    bool NeedsCashier = false);

public sealed record PaymentGatewaySettingDto(
    string DefaultTransferProvider,
    bool TingeeEnabled,
    string? TingeeClientId,
    bool HasTingeeSecretKey,
    string? TingeeVaAccountNumber,
    string? TingeeMerchantId,
    string? TingeeShopId,
    bool HasTingeeWebhookSecret,
    bool PlatformTingeeConfigured,
    // Thứ tự ưu tiên tài khoản nhận chuyển khoản (TransferPriorityOrder); null = cửa hàng chưa sắp xếp.
    IReadOnlyList<string>? TransferOrder = null);

public sealed record PlatformCreditBalanceDto(
    int RemainingCount,
    int TotalPurchased,
    int TotalAllocated,
    decimal LastCostPerCredit);

public sealed record PlatformCreditLedgerDto(
    Guid Id,
    int Delta,
    int BalanceAfter,
    string Source,
    Guid? StoreId,
    string? StoreName,
    string? Note,
    DateTime CreatedAt);

public sealed record PlatformTingeeSettingDto(
    bool TingeeEnabled,
    string? TingeeClientId,
    bool HasTingeeSecretKey,
    bool HasTingeeWebhookSecret,
    string ApiEnvironment,
    string? ApiBaseUrlOverride,
    string? DefaultVaAccountNumber,
    string WebhookUrl,
    // Ngân hàng (mã VietQR / BIN) + tên chủ tài khoản của VA SBOX nhận tiền mua gói — để cửa hàng quét QR trả SBOX.
    string? CreditBankCode = null,
    string? CreditAccountName = null);

public sealed record NotificationCreditPackageDto(
    Guid Id,
    string Name,
    int CreditCount,
    decimal Price,
    string? Description,
    bool IsActive,
    bool IsPublic,
    int SortOrder);

public sealed record NotificationCreditPurchaseDto(
    Guid Id,
    Guid? PackageId,
    string PackageName,
    int CreditCount,
    decimal AmountPaid,
    string Status,
    string? ExternalPaymentRef,
    DateTime? PaidAt,
    string? Note,
    DateTime CreatedAt,
    // Tài khoản SBOX nhận tiền (QR) — KHÔNG phải tài khoản cửa hàng.
    string? PayBankCode = null,
    string? PayAccountNumber = null,
    string? PayAccountName = null);

public sealed record NotificationCreditPurchaseAdminDto(
    Guid Id,
    Guid StoreId,
    string? StoreName,
    Guid? PackageId,
    string PackageName,
    int CreditCount,
    decimal AmountPaid,
    string Status,
    string? ExternalPaymentRef,
    DateTime? PaidAt,
    string? Note,
    DateTime CreatedAt);

public sealed record NotificationCreditLedgerDto(
    Guid Id,
    int Delta,
    int BalanceAfter,
    string Source,
    string? ProviderTransactionCode,
    string? Note,
    DateTime CreatedAt);

public sealed record NotificationCreditLedgerAdminDto(
    Guid Id,
    Guid StoreId,
    string? StoreName,
    int Delta,
    int BalanceAfter,
    string Source,
    string? ProviderTransactionCode,
    string? Note,
    DateTime CreatedAt);

public sealed record CreditPurchasesAdminReportDto(
    decimal TotalAmountPaid,
    decimal TotalAmountPending,
    int TotalCreditsPaid,
    int TotalCreditsPending,
    List<NotificationCreditPurchaseAdminDto> Items);
