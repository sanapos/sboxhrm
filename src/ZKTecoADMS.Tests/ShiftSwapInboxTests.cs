using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Queries.ShiftSwaps.GetShiftSwaps;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Repositories;

namespace ZKTecoADMS.Tests;

/// <summary>Hàng «Đổi ca chờ duyệt» chỉ gồm phiếu người xem duyệt được: quản lý cả hai người trong phiếu.</summary>
public class ShiftSwapInboxTests
{
    static readonly Guid Store = Guid.NewGuid(), Manager = Guid.NewGuid();
    static readonly Guid Shift = Guid.NewGuid();
    static readonly Guid A1 = Guid.NewGuid(), A2 = Guid.NewGuid(), B1 = Guid.NewGuid();

    sealed class NoTenant : ITenantProvider
    {
        public Guid? StoreId => null;
        public bool IsSuperAccess => true;
    }

    static async Task<GetShiftSwapsHandler> HandlerAsync(Guid sameBranch, Guid crossBranch)
    {
        var db = new ZKTecoDbContext(new DbContextOptionsBuilder<ZKTecoDbContext>()
            .UseInMemoryDatabase(Guid.NewGuid().ToString()).Options);
        ApplicationUser U(Guid id, string name) => new() { Id = id, StoreId = Store, UserName = name, Email = name + "@x.test", FirstName = name, LastName = "" };
        db.Users.AddRange(U(A1, "a1"), U(A2, "a2"), U(B1, "b1"));
        db.ShiftTemplates.Add(new ShiftTemplate
        {
            Id = Shift, StoreId = Store, ManagerId = Manager, Name = "Ca sáng", IsActive = true,
            StartTime = new TimeSpan(8, 0, 0), EndTime = new TimeSpan(12, 0, 0),
        });
        ShiftSwapRequest S(Guid id, Guid from, Guid to) => new()
        {
            Id = id, StoreId = Store, RequesterUserId = from, TargetUserId = to, RequesterShiftId = Shift, TargetShiftId = Shift, IsActive = true, Status = ShiftSwapStatus.TargetAccepted,
            RequesterDate = DateTime.UtcNow.Date.AddDays(3), TargetDate = DateTime.UtcNow.Date.AddDays(3), Reason = "x",
        };
        db.ShiftSwapRequests.AddRange(S(sameBranch, A1, A2), S(crossBranch, A1, B1));
        await db.SaveChangesAsync();
        return new GetShiftSwapsHandler(new EfRepository<ShiftSwapRequest>(db, NullLogger<EfRepository<ShiftSwapRequest>>.Instance, new NoTenant()),
            NullLogger<GetShiftSwapsHandler>.Instance);
    }

    static async Task<List<Guid>> IdsAsync(GetShiftSwapsHandler h, IReadOnlyCollection<Guid>? visible, bool approvable)
    {
        var r = await h.Handle(new GetShiftSwapsQuery(Store, Manager, true, new PaginationRequest { PageNumber = 1, PageSize = 50 },
            ShiftSwapStatus.TargetAccepted, VisibleUserIds: visible, ApprovableOnly: approvable), default);
        Assert.True(r.IsSuccess, r.Message);
        return r.Data!.Items.Select(i => i.Id).ToList();
    }

    [Fact]
    public async Task Manager_of_one_side_does_not_get_swaps_the_approve_button_would_refuse()
    {
        Guid same = Guid.NewGuid(), cross = Guid.NewGuid();
        var h = await HandlerAsync(same, cross);
        Assert.Equal([same], await IdsAsync(h, [A1, A2], approvable: true));
        // Danh sách theo dõi (không phải hàng chờ duyệt) vẫn thấy cả hai.
        Assert.Equal(2, (await IdsAsync(h, [A1, A2], approvable: false)).Count);
        // Chủ cửa hàng: thấy và duyệt được cả hai.
        Assert.Equal(2, (await IdsAsync(h, null, approvable: true)).Count);
    }
}
