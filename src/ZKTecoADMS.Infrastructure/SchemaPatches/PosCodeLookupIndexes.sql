-- Tìm số chứng từ lớn nhất theo đầu mã («HD261226%», «TH-20261226-%») khi bán hàng / ghi phiếu thu.
-- CSDL dùng cách sắp xếp chữ tiếng Việt nên LIKE 'x%' KHÔNG dùng được chỉ mục thường, và chỉ mục duy nhất hiện có lại bỏ
-- dòng đã xóa trong khi câu tìm mã phải tính cả dòng đã xóa → mỗi đơn mới đọc hết đơn / phiếu của cửa hàng.
-- Đo trên 205.000 đơn: 47 ms → 0,1 ms mỗi lần cấp số (mỗi lần thanh toán cấp ít nhất hai số).
CREATE INDEX IF NOT EXISTS "IX_PosSaleOrders_Store_OrderNoPattern"
    ON "PosSaleOrders" ("StoreId", "OrderNo" text_pattern_ops);
CREATE INDEX IF NOT EXISTS "IX_CashTransactions_Store_CodePattern"
    ON "CashTransactions" ("StoreId", "TransactionCode" text_pattern_ops);

-- «Cửa hàng có đang dùng màn bếp không» — hỏi trong mỗi lần thanh toán đơn có món gửi bếp; trước đây đọc mọi dòng đơn của
-- cửa hàng (608.000 dòng: 110 ms). Hai chỉ mục nhỏ, chỉ chứa dòng đã qua bếp.
CREATE INDEX IF NOT EXISTS "IX_PosSaleOrderLines_Store_KitchenDoneAt"
    ON "PosSaleOrderLines" ("StoreId", "KitchenDoneAt") WHERE "KitchenDoneAt" IS NOT NULL;
CREATE INDEX IF NOT EXISTS "IX_PosSaleOrderLines_Store_KitchenCooking"
    ON "PosSaleOrderLines" ("StoreId", "UpdatedAt") WHERE "KitchenPrepStatus" = 'Cooking';
