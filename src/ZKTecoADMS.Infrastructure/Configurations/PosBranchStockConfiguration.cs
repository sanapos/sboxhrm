using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Infrastructure.Configurations;

/// <summary>
/// Tồn chi nhánh: mỗi (cửa hàng, chi nhánh, hàng, biến thể) đúng một dòng. Hai chỉ mục duy nhất có điều kiện vì
/// VariantId null (dòng cấp hàng) không so trùng được trong chỉ mục thường. Trên CSDL thật tạo bằng migration
/// 20261212100000_PosStockTransferFixes / scripts/fix_pos_branch_stock_transfer.sql (gộp dòng trùng trước).
/// </summary>
public class PosBranchStockConfiguration : IEntityTypeConfiguration<PosBranchStock>
{
    public void Configure(EntityTypeBuilder<PosBranchStock> builder)
    {
        builder.HasIndex(x => new { x.StoreId, x.BranchId, x.ProductId })
            .IsUnique()
            .HasFilter("\"VariantId\" IS NULL")
            .HasDatabaseName("UX_PosBranchStocks_Product");
        builder.HasIndex(x => new { x.StoreId, x.BranchId, x.ProductId, x.VariantId })
            .IsUnique()
            .HasFilter("\"VariantId\" IS NOT NULL")
            .HasDatabaseName("UX_PosBranchStocks_Variant");
    }
}
