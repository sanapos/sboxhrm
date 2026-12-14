using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Infrastructure.Configurations;

public class PosDevicePairingConfiguration : IEntityTypeConfiguration<PosDevicePairing>
{
    public void Configure(EntityTypeBuilder<PosDevicePairing> builder)
    {
        builder.ToTable("PosDevicePairings");
        builder.HasKey(x => x.Id);
        builder.Property(x => x.Code).IsRequired().HasMaxLength(8);
        builder.Property(x => x.TokenHash).IsRequired().HasMaxLength(64);
        builder.Property(x => x.Role).IsRequired().HasMaxLength(20);
        builder.Property(x => x.UsedDeviceKey).HasMaxLength(80);
        builder.Property(x => x.UsedDeviceName).HasMaxLength(200);
        builder.HasIndex(x => x.Code);
        builder.HasIndex(x => x.TokenHash);
        builder.HasIndex(x => new { x.StoreId, x.CreatedAt });
    }
}
