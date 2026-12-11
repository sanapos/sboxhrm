-- SL dòng đơn bán (PosSaleOrderLines.Qty) lưu 4 chữ số lẻ, nhưng các cột theo dõi bếp chỉ 3:
-- món bán theo kích thước 1,25 × 1,15 = 1,4375 m² báo bếp xong vẫn còn «chưa báo 0,0005» mãi
-- (KitchenSentQty lưu thành 1,438 ≠ 1,4375), mỗi lần báo bếp in thêm phiếu «0».
-- Nới các cột SL bếp / phiếu hủy món / nhật ký hủy-trả lên numeric(18,4) cho khớp Qty.
--
-- Chạy lại nhiều lần vẫn đúng: chỉ ALTER khi cột còn scale < 4 (đổi scale là ghi lại bảng,
-- không muốn lặp lại mỗi lần deploy). Không đổi dữ liệu nghiệp vụ.

DO $$
DECLARE
    r record;
BEGIN
    FOR r IN
        SELECT c.table_name, c.column_name
        FROM information_schema.columns c
        WHERE c.table_schema = current_schema()
          AND c.data_type = 'numeric'
          AND COALESCE(c.numeric_scale, 4) < 4
          AND (c.table_name, c.column_name) IN (
              ('PosSaleOrderLines', 'KitchenSentQty'),
              ('PosSaleOrderLines', 'KitchenDoneQty'),
              ('PosKitchenVoidSlips', 'Qty'),
              ('PosCancelReturnAudits', 'Qty'))
    LOOP
        EXECUTE format('ALTER TABLE %I ALTER COLUMN %I TYPE numeric(18,4)', r.table_name, r.column_name);
        RAISE NOTICE 'Đã nới %.% lên numeric(18,4)', r.table_name, r.column_name;
    END LOOP;
END $$;
