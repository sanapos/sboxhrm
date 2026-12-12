import '../widgets/report_column_picker.dart';

/// Cột của 2 file Excel dựng ở máy chủ (tham số `columns` của
/// /api/pos/reports/sales/export/excel và /stock/export/excel). Khóa phải khớp
/// SalesExcelColumnKeys / StockExcelColumnKeys trong PosReportsController.
const posSalesExcelColumns = <ReportColumnDef>[
  ReportColumnDef('stt', 'STT', locked: true),
  ReportColumnDef('orderNo', 'Mã đơn'),
  ReportColumnDef('date', 'Ngày'),
  ReportColumnDef('customer', 'Khách hàng'),
  ReportColumnDef('subTotal', 'Tạm tính'),
  ReportColumnDef('discount', 'Giảm giá'),
  ReportColumnDef('total', 'Tổng (chưa VAT)'),
  ReportColumnDef('vat', 'VAT'),
  ReportColumnDef('grandTotal', 'Tổng gồm VAT'),
  ReportColumnDef('paid', 'Khách đã trả'),
  ReportColumnDef('paymentMethod', 'Thanh toán'),
  ReportColumnDef('status', 'Trạng thái'),
  ReportColumnDef('soldBy', 'Người bán'),
  ReportColumnDef('createdBy', 'Người tạo'),
  ReportColumnDef('voucher', 'Voucher'),
  ReportColumnDef('note', 'Ghi chú'),
];

const posStockExcelColumns = <ReportColumnDef>[
  ReportColumnDef('stt', 'STT', locked: true),
  ReportColumnDef('productCode', 'Mã hàng'),
  ReportColumnDef('barcode', 'Mã vạch'),
  ReportColumnDef('name', 'Tên hàng'),
  ReportColumnDef('category', 'Nhóm hàng'),
  ReportColumnDef('unit', 'ĐVT'),
  ReportColumnDef('onHand', 'Tồn kho'),
  ReportColumnDef('minStock', 'Tồn tối thiểu'),
  ReportColumnDef('maxStock', 'Tồn tối đa'),
  ReportColumnDef('costPrice', 'Giá vốn'),
  ReportColumnDef('stockValue', 'Giá trị tồn'),
  ReportColumnDef('status', 'Tình trạng'),
];
