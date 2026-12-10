# Rà lược đồ CSDL sboxpos.com so với model EF — 24/11/2026

Khởi nguồn: lỗi 409 «Vai trò máy in đang được lưu từ máy khác» hoá ra là do sboxpos.com chưa
bao giờ chạy `scripts/add_pos_print_multi_route.sql`. Câu hỏi tiếp theo: **còn thứ gì nữa đang
nằm im chờ nổ cùng kiểu?**

## Cách rà

Lấy lược đồ thật (`pg_dump -s`, 17.529 dòng) rồi so với **lược đồ chuẩn sinh từ model EF**
(`db.Database.GenerateCreateScript()`, 9.966 dòng). Model EF là nguồn chuẩn duy nhất ở đây, vì
`ZKTecoDbInitializer` nói rõ phần lớn bảng POS từng được thêm tay trên server nên migration EF
không phản ánh đúng lược đồ.

Lần đầu tôi dựng model từ cây làm việc và nó báo thiếu `Devices.Brand` + `Devices.EventToken`.
**Sai** — đó là code Hikvision chưa commit của phiên khác. Phải dựng lại từ worktree sạch tại
commit đang chạy (`6dc483ef`).

## Kết quả

| Hạng mục | Số lượng | Mức |
|---|---|---|
| Bảng model có mà production không có | **0** | — |
| Cột model có mà production không có | **0** | — |
| Chỉ mục **duy nhất** model khai mà production thiếu | 9 | cho phép trùng dữ liệu |
| Chỉ mục (kể cả không duy nhất) production thiếu | 178 / 78 bảng | tốc độ truy vấn |
| Chỉ mục duy nhất **toàn phần** chỉ có trên production | 13 | đã soi — không nguy hiểm |
| Chỉ mục duy nhất **một phần** chỉ có trên production | 13 | cố ý, bỏ qua |
| Migration EF trong repo / đã ghi trên production | 65 / 45 | bẫy cho việc sau |

### Không còn lỗi cùng loại với 409 vừa sửa

Loại nguy hiểm là: chỉ mục duy nhất **toàn phần** (không lọc `Deleted IS NULL`) trên bảng **xoá
mềm** — xoá một dòng là vĩnh viễn không tạo lại được. Đã soi cả 13 chỉ mục ứng viên:

- 12 bảng là `Entity<Guid>` — **không có** cột `Deleted`, nên xoá là xoá cứng, chỗ được giải phóng.
- `Payslips` là `AuditableEntity<Guid>` (có `Deleted`), nhưng `PayslipRepository.cs:108` dùng
  `context.Payslips.Remove(...)`, và `AuditableEntityInterceptor` chỉ gán `Deleted`/`DeletedBy`
  **mà không đổi `EntityState`** → DELETE vẫn chạy thật. Cũng là xoá cứng.

13 chỉ mục một phần còn lại đều có `WHERE` cố ý (khoá idempotency `ClientRequestId`, `OfflineNo`,
token chia sẻ, `Status = 'Open'`…) — không phải thiếu sót.

### 1. Chín chỉ mục duy nhất production đang thiếu

Không chặn ghi, nhưng **cho phép dữ liệu trùng** mà code tin là không thể trùng:

| Chỉ mục | Hậu quả nếu trùng |
|---|---|
| `PosVouchers (StoreId, Code)` | một mã voucher phát hành hai lần |
| `PosQuotes (StoreId, QuoteNo)` | hai báo giá cùng số |
| `PosQuoteDocuments (StoreId, DocNo)` | hai chứng từ cùng số |
| `Payslips (EmployeeId, Year, Month)` | hai phiếu lương một người một tháng |
| `PosProductWarrantyRegistrations (StoreId, SerialNumber)` | hai phiếu bảo hành một serial |
| `MobileLocationEmployees (StoreId, WorkLocationId, EmployeeId)` | gán trùng nhân viên vào địa điểm |
| `Leaves (ShiftId)` | hai đơn nghỉ cho một ca |
| `BusinessTripAdvanceClaims (CaseId)` | hai đề nghị tạm ứng một chuyến |
| `BusinessTripSettlementClaims (CaseId)` | hai quyết toán một chuyến |

**Đã kiểm: cả 9 đều có 0 nhóm trùng trên production** (chỉ đếm, không đọc dữ liệu), nên thêm
chỉ mục bây giờ là an toàn — xem SQL ở cuối.

### 2. Payslips bắt buộc trên cột sai

Production có `IX_Payslips_EmployeeUserId_Year_Month` — duy nhất trên `EmployeeUserId`, là cột
đời cũ. Model muốn duy nhất trên `EmployeeId` (xem `scripts/add_payslip_employee_id.sql`). Tức
hiện tại server đang ràng buộc **một người dùng** một phiếu/tháng thay vì **một nhân viên**.
Một người dùng có hai bản ghi nhân viên (hai cửa hàng) thì phiếu thứ hai bị chặn.

### 3. 178 chỉ mục thiếu — phần lớn là chỉ mục khoá ngoại

Không ảnh hưởng đúng/sai, chỉ chậm. EF tự khai chỉ mục cho mọi khoá ngoại; các bảng dựng tay
trên server không có. Nhiều nhất: `PosProductWarrantyRegistrations` (9),
`PosProducts` (6), `PosStockLots` (6), `BusinessTripCases` (5), `FundTransfers` (5).
Danh sách đầy đủ: `sboxpos-chi-muc-thieu-20261124.txt`.

### 4. Migration EF trên server này không còn tin được — đây là bẫy cho việc sau

Repo có 65 migration, `__EFMigrationsHistory` của production ghi 45. Và lịch sử **không liên
tục**: có `20260604080000_MapSitePhotoUrlOnMobileAttendanceRecord` nhưng thiếu
`20260525120000_RestoreWorkScheduleMultiShiftIndex` nằm trước nó.

`ZKTecoDbInitializer` gọi `MigrateAsync()` khi còn migration chờ, và **bắt lỗi rồi bỏ qua**
(«Skipping automatic migration because an existing migration failed»). Nên:

> Bất kỳ migration EF nào thêm mới từ giờ sẽ **không được áp dụng** trên sboxpos.com — EF chạy
> theo thứ tự, gặp cái cũ lỗi là dừng cả lô, và lỗi bị bỏ qua im lặng.

Đây chính là cơ chế đã làm mất `add_pos_print_multi_route`. `deploy-sboxpos-server.ps1` cũng
không chạy `apply_all_migrations.sql` như luồng deploy máy chủ HRM
(`scripts/deploy-pos-print-api.ps1`) có.

## SQL thêm 9 chỉ mục còn thiếu

```sql
CREATE UNIQUE INDEX IF NOT EXISTS "IX_PosVouchers_StoreId_Code"
    ON "PosVouchers" ("StoreId", "Code");
CREATE UNIQUE INDEX IF NOT EXISTS "IX_PosQuotes_StoreId_QuoteNo"
    ON "PosQuotes" ("StoreId", "QuoteNo");
CREATE UNIQUE INDEX IF NOT EXISTS "IX_PosQuoteDocuments_StoreId_DocNo"
    ON "PosQuoteDocuments" ("StoreId", "DocNo");
CREATE UNIQUE INDEX IF NOT EXISTS "IX_Payslips_EmployeeId_Year_Month"
    ON "Payslips" ("EmployeeId", "Year", "Month");
CREATE UNIQUE INDEX IF NOT EXISTS "IX_PosProductWarrantyRegistrations_StoreId_SerialNumber"
    ON "PosProductWarrantyRegistrations" ("StoreId", "SerialNumber");
CREATE UNIQUE INDEX IF NOT EXISTS "IX_MobileLocationEmployees_StoreId_WorkLocationId_EmployeeId"
    ON "MobileLocationEmployees" ("StoreId", "WorkLocationId", "EmployeeId");
CREATE UNIQUE INDEX IF NOT EXISTS "IX_Leaves_ShiftId" ON "Leaves" ("ShiftId");
CREATE UNIQUE INDEX IF NOT EXISTS "IX_BusinessTripAdvanceClaims_CaseId"
    ON "BusinessTripAdvanceClaims" ("CaseId");
CREATE UNIQUE INDEX IF NOT EXISTS "IX_BusinessTripSettlementClaims_CaseId"
    ON "BusinessTripSettlementClaims" ("CaseId");
```

**Cân nhắc trước khi chạy:** 9 chỉ mục này sẽ bắt đầu *từ chối* những lần ghi mà hôm nay vẫn
thành công. Đó đúng là ý của model, nhưng nếu có đường code nào đang lặng lẽ ghi trùng thì nó sẽ
chuyển thành 500. Nên chạy cùng lúc rà các đường ghi tương ứng.

## Việc nên làm, theo thứ tự

1. ~~**Thêm bước migration vào `deploy-sboxpos-server.ps1`**~~ — **đã làm 24/11/2026.**
   Danh sách script nằm ở `scripts/sboxpos-migrations.txt`, chạy bởi
   `scripts/_migrate_sboxpos.sh` (bước «3b. DB migrations» trong `scripts/_deploy_sboxpos.sh`),
   một script lỗi là dừng deploy. Thêm `-MigrationsOnly` để chạy riêng migration mà không
   build lại Flutter web.

   Phát hiện kèm theo: **`apply_all_migrations.sql` KHÔNG được chạy tự động mỗi lần deploy** —
   nó có 9 câu ghi dữ liệu, trong đó `UPDATE "AppSettings"` đè hotline hỗ trợ và
   `UPDATE "PosPriceListItems" SET "IsActive" = true` bật lại mọi dòng bảng giá cửa hàng đã
   tắt. Nên nó chỉ chạy khi gọi tay với `-WithFullMigrations`. Danh sách tự động chỉ nhận
   script chạy lại nhiều lần vẫn đúng và không ghi dữ liệu nghiệp vụ.

   Thứ tự trong danh sách là bắt buộc: `add_pos_print_cloud.sql` tạo bảng **kèm** ràng buộc
   2 cột đời cũ, `add_pos_print_multi_route.sql` mới bỏ nó đi.
2. Sửa `Payslips`: thêm chỉ mục đúng cột, bỏ chỉ mục đời cũ trên `EmployeeUserId`.
3. Thêm 9 chỉ mục duy nhất còn thiếu (an toàn ngay bây giờ, 0 nhóm trùng).
4. Thêm dần 178 chỉ mục khoá ngoại — ưu tiên bảng POS hay truy vấn.
5. Dọn `__EFMigrationsHistory` cho khớp (ghi nhận 20 migration đã áp dụng bằng tay) để
   `MigrateAsync` thôi thất bại mỗi lần khởi động.
