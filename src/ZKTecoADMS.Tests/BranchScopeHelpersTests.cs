using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Tests;

/// <summary>Phạm vi chi nhánh khi mở / ghi chứng từ theo id và khi xem dữ liệu nhân sự.</summary>
public class BranchScopeHelpersTests
{
    private static readonly Guid Hq = Guid.NewGuid();
    private static readonly Guid A = Guid.NewGuid();
    private static readonly Guid B = Guid.NewGuid();

    private static HttpContext Http(IBranchContext ctx)
    {
        var services = new ServiceCollection().AddSingleton(ctx).BuildServiceProvider();
        return new DefaultHttpContext { RequestServices = services };
    }

    private static IBranchContext Restricted(Guid? filter = null) => new BranchContext
    {
        StoreUsesBranches = true, HeadquarterBranchId = Hq, AllowedBranchIds = [A], FilterBranchId = filter,
    };

    [Fact]
    public void Doc_chung_tu_chi_nhanh_khac_bi_chan()
    {
        var http = Http(Restricted());
        Assert.False(PosBranchDocGuard.ReadDenied(http, A));
        Assert.True(PosBranchDocGuard.ReadDenied(http, B));
        // Chứng từ chưa gắn chi nhánh = trụ sở → ngoài phạm vi của người chỉ được chi nhánh A.
        Assert.True(PosBranchDocGuard.ReadDenied(http, null));
    }

    [Fact]
    public void Chu_cua_hang_doc_moi_chi_nhanh()
    {
        var http = Http(new BranchContext { StoreUsesBranches = true, HeadquarterBranchId = Hq, AllowedBranchIds = null, FilterBranchId = A });
        Assert.False(PosBranchDocGuard.ReadDenied(http, B));
    }

    [Fact]
    public void ApplyAllowedBranches_bo_qua_chi_nhanh_dang_chon()
    {
        var docs = new[]
        {
            new CashTransaction { Id = Guid.NewGuid(), BranchId = A },
            new CashTransaction { Id = Guid.NewGuid(), BranchId = B },
            new CashTransaction { Id = Guid.NewGuid(), BranchId = null },
        }.AsQueryable();

        // Chủ cửa hàng đang chọn chi nhánh A vẫn mở được phiếu chi nhánh B theo id.
        var owner = new BranchContext { StoreUsesBranches = true, HeadquarterBranchId = Hq, AllowedBranchIds = null, FilterBranchId = A };
        Assert.Equal(3, docs.ApplyAllowedBranches(owner).Count());
        Assert.Single(docs.ApplyBranchScope(owner));

        var scoped = docs.ApplyAllowedBranches(Restricted()).ToList();
        Assert.Single(scoped);
        Assert.Equal(A, scoped[0].BranchId);
    }

    [Fact]
    public async Task Xem_nhan_su_khong_mo_rong_ngoai_pham_vi()
    {
        // Không chọn chi nhánh: đúng tập được phép (không truy vấn DB).
        var view = await BranchViewHelper.ViewBranchIdsAsync(Http(Restricted()), null!, Guid.NewGuid());
        Assert.NotNull(view);
        Assert.Equal([A], view!);
    }
}
