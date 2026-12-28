using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Cột «Nhóm topping» của Excel hàng hóa. Dòng món: khách được chọn nhóm topping nào (ghi thẳng tên topping cũng được). Dòng
/// topping: topping đó nằm trong nhóm nào. Trước đây tệp không có cột này nên nhập cả thực đơn xong món vẫn không chọn được
/// topping, phải mở từng món để gắn.
/// </summary>
public static class PosToppingGroupExcel
{
    public const string Header = "Nhóm topping";

    public sealed record Cell(PosProduct Product, string Text, string Where);

    static string Key(string? s) => PosProductNameMatch.ExactKey(s ?? "");

    static bool IsNone(string s) => s.Trim().ToLowerInvariant() is "không" or "khong" or "-";

    /// <summary>Hàng → chữ của ô, dạng «Topping trà sữa; Trân châu» (nhóm trước, topping gắn riêng sau).</summary>
    public static async Task<Dictionary<Guid, string>> TextsAsync(
        ZKTecoDbContext db, Guid storeId, IReadOnlyCollection<Guid>? onlyIds = null)
    {
        var groups = db.PosToppingGroups.AsNoTracking().Where(g => g.StoreId == storeId && g.Deleted == null);
        var links = db.PosProductToppingGroupLinks.AsNoTracking()
            .Where(l => l.StoreId == storeId && l.Deleted == null && l.IsActive && l.Product!.ProductType != PosProductType.Topping);
        var options = db.PosProductToppingOptions.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive && o.ToppingProduct!.Deleted == null
                        && o.Product!.ProductType != PosProductType.Topping);
        var items = db.PosToppingGroupItems.AsNoTracking()
            .Where(i => i.StoreId == storeId && i.Deleted == null && i.IsActive && i.ToppingProduct!.ProductType == PosProductType.Topping);
        if (onlyIds != null)
        {
            links = links.Where(l => onlyIds.Contains(l.ProductId));
            options = options.Where(o => onlyIds.Contains(o.ProductId));
            items = items.Where(i => onlyIds.Contains(i.ToppingProductId));
        }
        var ofProduct = await links.Join(groups, l => l.GroupId, g => g.Id, (l, g) => new { Id = l.ProductId, g.Name, g.SortOrder }).ToListAsync();
        var ofTopping = await items.Join(groups, i => i.GroupId, g => g.Id, (i, g) => new { Id = i.ToppingProductId, g.Name, g.SortOrder }).ToListAsync();
        var direct = await options.Select(o => new { Id = o.ProductId, o.ToppingProduct!.Name, o.SortOrder }).ToListAsync();
        return ofTopping.Select(x => (x.Id, Rank: 0, x.SortOrder, x.Name))
            .Concat(ofProduct.Select(x => (x.Id, Rank: 0, x.SortOrder, x.Name)))
            .Concat(direct.Select(x => (x.Id, Rank: 1, x.SortOrder, x.Name)))
            .GroupBy(x => x.Id)
            .ToDictionary(g => g.Key, g => string.Join("; ", g
                .OrderBy(x => x.Rank).ThenBy(x => x.SortOrder).ThenBy(x => x.Name, StringComparer.OrdinalIgnoreCase)
                .Select(x => x.Name.Trim()).Distinct(StringComparer.OrdinalIgnoreCase)));
    }

    /// <summary>
    /// Áp các ô vào cửa hàng, gọi sau khi hàng đã lưu. Ô ghi danh sách ĐẦY ĐỦ của món (bớt tên là gỡ); «Không» là gỡ hết; ô trống
    /// không đưa vào đây (giữ nguyên). Trả về cảnh báo để người nhập biết ô nào chưa khớp.
    /// </summary>
    public static async Task<List<string>> ApplyAsync(
        ZKTecoDbContext db, Guid storeId, IReadOnlyCollection<Cell> cells, IReadOnlyCollection<PosProduct> newToppings, string? actor)
    {
        var warnings = new List<string>();
        var now = DateTime.UtcNow;
        var current = await TextsAsync(db, storeId, cells.Select(c => c.Product.Id).ToHashSet());
        // Ô y như lúc xuất → không đụng (giữ thứ tự, giá phụ thu riêng). Một hàng nhiều dòng thì lấy dòng cuối.
        var work = cells.Where(c => !string.IsNullOrWhiteSpace(c.Text))
            .GroupBy(c => c.Product.Id).Select(g => g.Last())
            .Where(c => !string.Equals(c.Text.Trim(), current.GetValueOrDefault(c.Product.Id, ""), StringComparison.OrdinalIgnoreCase))
            .ToList();

        var groups = await db.PosToppingGroups.AsTracking()
            .Where(g => g.StoreId == storeId && g.Deleted == null).OrderBy(g => g.SortOrder).ToListAsync();
        var groupByKey = new Dictionary<string, PosToppingGroup>();
        foreach (var g in groups) groupByKey.TryAdd(Key(g.Name), g);

        // Tên có dấu phẩy («Trân châu, thạch») vẫn là một tên nếu đã có đúng tên đó; không thì phẩy cũng là dấu ngăn.
        static List<string> Split(string text, Func<string, bool> known) => text
            .Split([';', '\n', '\r', '|'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .SelectMany(t => t.Contains(',') && !known(t)
                ? t.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
                : [t])
            .Distinct(StringComparer.OrdinalIgnoreCase).ToList();

        // 1) Dòng topping trước: nhóm ghi ở đây mà chưa có thì tạo, để dòng món trong cùng tệp gắn được ngay.
        var toppingCells = work.Where(c => c.Product.ProductType == PosProductType.Topping).ToList();
        if (toppingCells.Count > 0)
        {
            var items = await db.PosToppingGroupItems.AsTracking()
                .Where(i => i.StoreId == storeId && i.Deleted == null).ToListAsync();
            var nextSort = items.GroupBy(i => i.GroupId).ToDictionary(g => g.Key, g => g.Max(i => i.SortOrder) + 1);
            foreach (var c in toppingCells)
            {
                var want = new HashSet<Guid>();
                foreach (var name in IsNone(c.Text) ? [] : Split(c.Text, t => groupByKey.ContainsKey(Key(t))))
                {
                    if (!groupByKey.TryGetValue(Key(name), out var g))
                    {
                        g = new PosToppingGroup
                        {
                            Id = Guid.NewGuid(), StoreId = storeId, Name = name.Length > 200 ? name[..200] : name,
                            SortOrder = groups.Count, IsActive = true, CreatedBy = actor,
                        };
                        db.PosToppingGroups.Add(g);
                        groups.Add(g);
                        groupByKey[Key(name)] = g;
                    }
                    want.Add(g.Id);
                }
                foreach (var i in items.Where(i => i.ToppingProductId == c.Product.Id && !want.Contains(i.GroupId)))
                {
                    i.Deleted = now;
                    i.DeletedBy = actor;
                    i.IsActive = false;
                }
                foreach (var gid in want.Where(gid => !items.Any(i => i.ToppingProductId == c.Product.Id && i.GroupId == gid && i.IsActive)))
                {
                    var sort = nextSort.GetValueOrDefault(gid);
                    nextSort[gid] = sort + 1;
                    db.PosToppingGroupItems.Add(new PosToppingGroupItem
                    {
                        Id = Guid.NewGuid(), StoreId = storeId, GroupId = gid, ToppingProductId = c.Product.Id,
                        ExtraPrice = null, // = giá bán của topping
                        SortOrder = sort, IsActive = true, CreatedBy = actor,
                    });
                }
            }
            await db.SaveChangesAsync();
        }

        // 2) Dòng món.
        var dishCells = work.Where(c => PosToppingGroupLinker.CanHaveToppings(c.Product.ProductType)).ToList();
        foreach (var c in work.Where(c => c.Product.ProductType == PosProductType.Material && !IsNone(c.Text)))
            warnings.Add($"{c.Where} «{c.Product.Name}»: nguyên vật liệu không chọn topping — bỏ qua cột «{Header}»");
        if (dishCells.Count > 0)
        {
            var dishIds = dishCells.Select(c => c.Product.Id).ToHashSet();
            // Gồm cả liên kết đã gỡ (khóa duy nhất tính cả dòng xóa mềm) → gắn lại thì dựng lại dòng cũ.
            var links = (await db.PosProductToppingGroupLinks.AsTracking().IgnoreQueryFilters()
                .Where(l => l.StoreId == storeId && dishIds.Contains(l.ProductId)).ToListAsync()).ToLookup(l => l.ProductId);
            var options = (await db.PosProductToppingOptions.AsTracking().Include(o => o.ToppingProduct)
                .Where(o => o.StoreId == storeId && o.Deleted == null && dishIds.Contains(o.ProductId)).ToListAsync()).ToLookup(o => o.ProductId);
            var toppings = await db.PosProducts.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null && p.ProductType == PosProductType.Topping)
                .Select(p => new { p.Id, p.Name, p.ProductCode }).ToListAsync();
            var toppingByKey = new Dictionary<string, Guid>();
            foreach (var t in toppings) toppingByKey.TryAdd(Key(t.Name), t.Id);
            foreach (var t in toppings) toppingByKey.TryAdd(Key(t.ProductCode), t.Id);

            var unknown = new List<string>();
            foreach (var c in dishCells)
            {
                var own = options[c.Product.Id].ToList();
                Guid? ToppingOf(string name) =>
                    own.FirstOrDefault(o => Key(o.ToppingProduct?.Name) == Key(name))?.ToppingProductId
                    ?? (toppingByKey.TryGetValue(Key(name), out var id) ? id : null);
                var wantGroups = new List<Guid>();
                var wantToppings = new List<Guid>();
                var missing = new List<string>();
                foreach (var name in IsNone(c.Text) ? [] : Split(c.Text, t => groupByKey.ContainsKey(Key(t)) || ToppingOf(t) != null))
                {
                    if (groupByKey.TryGetValue(Key(name), out var g)) wantGroups.Add(g.Id);
                    else if (ToppingOf(name) is Guid tid) wantToppings.Add(tid);
                    else missing.Add(name);
                }
                if (missing.Count > 0)
                {
                    unknown.Add($"{c.Where} «{c.Product.Name}»: «{string.Join("», «", missing)}»");
                    // Gõ sai tên: chỉ thêm cái khớp, không gỡ topping đang có của món.
                    wantGroups.AddRange(links[c.Product.Id].Where(l => l.Deleted == null).Select(l => l.GroupId));
                    wantToppings.AddRange(own.Select(o => o.ToppingProductId));
                }

                foreach (var l in links[c.Product.Id].Where(l => l.Deleted == null && !wantGroups.Contains(l.GroupId)))
                {
                    l.Deleted = now;
                    l.DeletedBy = actor;
                    l.IsActive = false;
                }
                foreach (var gid in wantGroups.Distinct())
                {
                    var old = links[c.Product.Id].FirstOrDefault(l => l.GroupId == gid);
                    if (old is { Deleted: null, IsActive: true }) continue;
                    if (old != null)
                    {
                        old.Deleted = null;
                        old.DeletedBy = null;
                        old.IsActive = true;
                        old.UpdatedAt = now;
                        old.UpdatedBy = actor;
                    }
                    else
                    {
                        db.PosProductToppingGroupLinks.Add(new PosProductToppingGroupLink
                        {
                            Id = Guid.NewGuid(), StoreId = storeId, ProductId = c.Product.Id, GroupId = gid,
                            IsActive = true, CreatedBy = actor,
                        });
                    }
                }
                foreach (var o in own.Where(o => !wantToppings.Contains(o.ToppingProductId)))
                {
                    o.Deleted = now;
                    o.DeletedBy = actor;
                    o.IsActive = false;
                }
                var sort = own.Count == 0 ? 0 : own.Max(o => o.SortOrder) + 1;
                foreach (var tid in wantToppings.Distinct().Where(tid => own.All(o => o.ToppingProductId != tid)))
                {
                    db.PosProductToppingOptions.Add(new PosProductToppingOption
                    {
                        Id = Guid.NewGuid(), StoreId = storeId, ProductId = c.Product.Id, ToppingProductId = tid,
                        ExtraPrice = null, SortOrder = sort++, IsActive = true, CreatedAt = now, CreatedBy = actor,
                    });
                }

                // Hết topping thì tắt «cho chọn topping», khỏi bật hộp trống mỗi lần bán.
                var allow = wantGroups.Count + wantToppings.Count > 0;
                if (c.Product.AllowToppings != allow)
                {
                    var p = await db.PosProducts.AsTracking().FirstAsync(x => x.Id == c.Product.Id);
                    p.AllowToppings = allow;
                    p.UpdatedAt = now;
                    p.UpdatedBy = actor;
                }
            }
            await db.SaveChangesAsync();
            if (unknown.Count > 0)
                warnings.Add($"{unknown.Count} món ghi «{Header}» chưa có — ghi tên nhóm ở dòng topping trước, hoặc sửa chính tả: "
                             + string.Join("; ", unknown.Take(8)) + (unknown.Count > 8 ? "…" : ""));
        }

        // 3) Topping mới không nằm trong nhóm nào và không món nào gắn: bán hàng không chọn được, phải nói ngay.
        if (newToppings.Count > 0)
        {
            var ids = newToppings.Select(p => p.Id).ToHashSet();
            var used = (await db.PosToppingGroupItems.AsNoTracking()
                    .Where(i => i.StoreId == storeId && i.Deleted == null && ids.Contains(i.ToppingProductId)).Select(i => i.ToppingProductId)
                    .Concat(db.PosProductToppingOptions.AsNoTracking()
                        .Where(o => o.StoreId == storeId && o.Deleted == null && ids.Contains(o.ToppingProductId)).Select(o => o.ToppingProductId))
                    .ToListAsync()).ToHashSet();
            var idle = newToppings.Where(p => !used.Contains(p.Id)).Select(p => p.Name).ToList();
            if (idle.Count > 0)
                warnings.Add($"{idle.Count} topping chưa thuộc nhóm nào nên chưa chọn được khi bán — ghi cột «{Header}» ở dòng topping và dòng món "
                             + $"(vd «Topping trà sữa») rồi nhập lại, hoặc gắn trong app: {string.Join(", ", idle.Take(8))}{(idle.Count > 8 ? "…" : "")}");
        }
        return warnings;
    }
}
