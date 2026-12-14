namespace ZKTecoADMS.Domain.Enums;

public enum Roles
{
    User,
    Admin,
    Director,
    Manager,
    Employee,
    SuperAdmin,
    Agent,
    DepartmentHead,
    Accountant,
    Cashier,
    /// Order / phục vụ — gọi món, tạm tính; không thanh toán.
    Waiter,
    /// Bếp / Bar — chỉ màn bếp (KDS): xem vé, bump món; không bán, không khách hàng, không hàng hóa.
    Kitchen
}