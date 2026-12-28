import '../models/pos_print_template.dart';
import '../models/pos_print_template_v2.dart';
import '../l10n/app_tr.dart';

/// Preset mẫu in V2 theo loại phiếu + khổ + máy in.
abstract final class PosPrintTemplateV2Presets {
  static PosPrintTemplateV2 build({
    required String documentType,
    required String paperSize,
    required String printerProfile,
    String? name,
  }) {
    final isLabel = PosPrintPaperSizes.isLabelSize(paperSize) ||
        PosPrintPaperSizes.isLabelDoc(documentType);
    final k58 = paperSize == PosPrintPaperSizes.k58 ||
        paperSize == PosPrintPaperSizes.label40x30 ||
        paperSize == 'roll_1_40x30';
    // Hóa đơn: chữ to, đậm chỗ quan trọng. Tem: cỡ vừa để không tràn 40×30.
    final titleSize = isLabel ? (k58 ? 24.0 : 26.0) : (k58 ? 40.0 : 44.0);
    final bodySize = isLabel ? (k58 ? 18.0 : 20.0) : (k58 ? 26.0 : 30.0);
    final smallSize = isLabel ? (k58 ? 14.0 : 16.0) : (k58 ? 22.0 : 24.0);
    final totalSize = k58 ? 32.0 : 38.0;

    if (documentType == PosPrintDocumentTypes.kitchenSlip ||
        documentType == PosPrintDocumentTypes.kitchenVoid) {
      return _kitchenPreset(
        documentType: documentType,
        paperSize: paperSize,
        printerProfile: printerProfile,
        titleSize: titleSize,
        bodySize: bodySize,
        name: name,
        isCancel: documentType == PosPrintDocumentTypes.kitchenVoid,
      );
    }

    if (documentType == PosPrintDocumentTypes.barcodeLabel) {
      return _productLabelPreset(
        paperSize: paperSize,
        printerProfile: printerProfile,
        titleSize: titleSize,
        bodySize: bodySize,
        smallSize: smallSize,
        name: name,
      );
    }

    if (documentType == PosPrintDocumentTypes.specLabel) {
      return _specLabelPreset(
        paperSize: paperSize,
        printerProfile: printerProfile,
        titleSize: titleSize,
        smallSize: smallSize,
        name: name,
      );
    }

    if (documentType == PosPrintDocumentTypes.scaleLabel) {
      return _scaleLabelPreset(
        paperSize: paperSize,
        printerProfile: printerProfile,
        titleSize: titleSize,
        bodySize: bodySize,
        smallSize: smallSize,
        name: name,
      );
    }

    if (documentType == PosPrintDocumentTypes.kitchenLabel) {
      return _kitchenLabelPreset(
        paperSize: paperSize,
        printerProfile: printerProfile,
        titleSize: titleSize,
        bodySize: bodySize,
        smallSize: smallSize,
        name: name,
      );
    }

    if (documentType == PosPrintDocumentTypes.stockIssue) {
      return PosPrintTemplateV2(
        paperSize: paperSize,
        printerProfile: printerProfile,
        documentType: documentType,
        name: name ??
            (paperSize == PosPrintPaperSizes.k58 ? 'XK K58' : 'XK K80'),
        blocks: [
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Ten_Cua_Hang',
            style: PosPrintTextStyle(fontSize: titleSize, bold: true, align: PosPrintTextAlign.center),
          ),
          const PosPrintBlock(type: PosPrintBlockType.divider),
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Tieu_De_In',
            style: PosPrintTextStyle(fontSize: bodySize + 2, bold: true, align: PosPrintTextAlign.center),
          ),
          // Mỗi thông tin một dòng: ghép «Số phiếu | Ngày» trên khổ 58 làm số phiếu vỡ 4 dòng và cụt năm.
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Ma_Don_Hang',
            label: 'Số phiếu',
            style: PosPrintTextStyle(fontSize: bodySize, bold: true),
          ),
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Ngay',
            label: 'Ngày',
            style: PosPrintTextStyle(fontSize: bodySize, bold: true),
          ),
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Gio',
            label: 'Giờ',
            style: PosPrintTextStyle(fontSize: bodySize, bold: true),
          ),
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Nguoi_Ban',
            label: 'NV',
            style: PosPrintTextStyle(fontSize: bodySize),
          ),
          const PosPrintBlock(type: PosPrintBlockType.divider),
          PosPrintBlock(
            type: PosPrintBlockType.lineItemsKitchen,
            style: PosPrintTextStyle(fontSize: bodySize, bold: true),
          ),
          const PosPrintBlock(type: PosPrintBlockType.divider),
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Ghi_Chu',
            style: PosPrintTextStyle(fontSize: smallSize, align: PosPrintTextAlign.center),
          ),
        ],
      );
    }

    // Hóa đơn / trả hàng — mẫu mặc định = HĐ K80 đang thiết lập cửa hàng demopos.
    final isReturn = documentType == PosPrintDocumentTypes.saleReturn;
    final invTitle = k58 ? 28.0 : 40.0;
    final invAddr = k58 ? 18.0 : 24.0;
    final invHeading = k58 ? 24.0 : 32.0;
    final invOrderNo = k58 ? 22.0 : 28.0;
    final invBody = k58 ? 18.0 : 24.0;
    final invTotLeft = k58 ? 20.0 : 26.0;
    final invTotRight = k58 ? 24.0 : 32.0;
    final invThanks = k58 ? 20.0 : 30.0;
    return PosPrintTemplateV2(
      paperSize: paperSize,
      printerProfile: printerProfile,
      documentType: documentType,
      stdRev: kPosPrintStdRev,
      name: name ??
          (isReturn
              ? (k58 ? 'Trả K58' : 'Trả K80')
              : (k58 ? 'HĐ K58' : 'HĐ K80')),
      blocks: [
        // Logo cửa hàng (Thiết lập SBOX › Thông tin cửa hàng) — cửa hàng chưa có logo thì không in gì.
        const PosPrintBlock(
          type: PosPrintBlockType.image,
          storeLogo: true,
          imageWidthPct: 50,
          style: PosPrintTextStyle(align: PosPrintTextAlign.center),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ten_Cua_Hang',
          style: PosPrintTextStyle(
              fontSize: invTitle, bold: true, align: PosPrintTextAlign.center),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Dia_Chi_Chi_Nhanh',
          style: PosPrintTextStyle(
              fontSize: invAddr, align: PosPrintTextAlign.center),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Dien_Thoai_Chi_Nhanh',
          style: PosPrintTextStyle(
              fontSize: invAddr, align: PosPrintTextAlign.center),
        ),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Tieu_De_In',
          style: PosPrintTextStyle(
              fontSize: invHeading,
              bold: true,
              align: PosPrintTextAlign.center),
        ),
        if (isReturn)
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Ma_Phieu_Tra',
            label: 'Số phiếu trả',
            style: PosPrintTextStyle(fontSize: invOrderNo),
          ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ma_Don_Hang',
          label: 'Số HĐ',
          style: PosPrintTextStyle(fontSize: invOrderNo),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ten_Ban',
          style: PosPrintTextStyle(fontSize: invBody),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ngay',
          label: 'Ngày',
          style: PosPrintTextStyle(fontSize: invBody),
        ),
        // Giờ bán (K58 tự gộp vào dòng Ngày), thu ngân, SĐT / địa chỉ giao — dòng trống tự bỏ.
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Gio',
          label: 'Giờ',
          style: PosPrintTextStyle(fontSize: invBody),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Nguoi_Ban',
          label: 'Thu ngân',
          style: PosPrintTextStyle(fontSize: invBody),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Khach_Hang',
          label: 'Khách hàng',
          style: PosPrintTextStyle(fontSize: invBody),
        ),
        if (!isReturn) ...[
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'SDT',
            label: 'SĐT',
            style: PosPrintTextStyle(fontSize: invBody),
          ),
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Dia_Chi_Giao',
            label: 'Giao đến',
            style: PosPrintTextStyle(fontSize: invBody),
          ),
        ],
        const PosPrintBlock(type: PosPrintBlockType.divider),
        PosPrintBlock(
          type: PosPrintBlockType.lineItems,
          showColumnHeader: true,
          fieldLabels: const {
            'Ten_Hang_Hoa': 'Tên hàng',
            'So_Luong': 'SL',
            'Don_Gia': 'Đ.giá',
            'Thanh_Tien': 'T.T',
          },
          style: PosPrintTextStyle(fontSize: invBody),
          rightStyle: PosPrintTextStyle(fontSize: invBody, bold: true),
        ),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        PosPrintBlock(
          type: PosPrintBlockType.totals,
          fields: isReturn
              ? const ['Tong_Cong']
              // Mọi khoản giảm trừ để các dòng cộng trừ ra TỔNG CỘNG, rồi hình thức thanh toán / khách đưa /
              // tiền thừa (dòng trống hoặc 0 tự bỏ: tiền thừa chỉ khi > 0, khách đưa chỉ khi trả tiền mặt).
              : const [
                  'Tong_Tien_Hang',
                  'Giam_Gia_Dong',
                  'Chiet_Khau_Hoa_Don',
                  'Giam_Voucher',
                  'Giam_Diem',
                  'Tien_Thue',
                  'Phu_Thu',
                  'Phi_Giao_Hang',
                  'Da_Tra_Hang',
                  'Tong_Cong',
                  'Hinh_Thuc_Thanh_Toan',
                  'Khach_Dua',
                  'Tien_Thua',
                ],
          fieldLabels: isReturn
              ? const {'Tong_Cong': 'HOÀN TIỀN'}
              : const {
                  'Tong_Tien_Hang': 'Tổng tiền hàng',
                  'Giam_Gia_Dong': 'Giảm giá dòng',
                  'Chiet_Khau_Hoa_Don': 'Chiết khấu',
                  'Giam_Voucher': 'Voucher',
                  'Giam_Diem': 'Đổi điểm',
                  'Tien_Thue': 'Thuế',
                  'Phu_Thu': 'Phụ thu',
                  'Phi_Giao_Hang': 'Phí GH',
                  'Da_Tra_Hang': 'Đã trả hàng',
                  'Tong_Cong': 'TỔNG CỘNG',
                  'Hinh_Thuc_Thanh_Toan': 'Thanh toán',
                  'Khach_Dua': 'Khách đưa',
                  'Tien_Thua': 'Tiền thừa',
                },
          style: PosPrintTextStyle(fontSize: invTotLeft, bold: true),
          rightStyle: PosPrintTextStyle(
              fontSize: invTotRight, bold: true, align: PosPrintTextAlign.right),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Tong_Cong_Bang_Chu',
          style: PosPrintTextStyle(
              fontSize: invBody, align: PosPrintTextAlign.center),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ghi_Chu',
          label: 'Ghi chú',
          style: PosPrintTextStyle(fontSize: invBody),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          // Lưu chữ gốc; compiler dịch theo ngôn ngữ giao diện lúc in.
          text: isReturn ? 'Phiếu trả hàng' : 'Cảm ơn quý khách!',
          style: PosPrintTextStyle(
              fontSize: invThanks,
              bold: true,
              align: PosPrintTextAlign.center),
        ),
      ],
    );
  }

  /// Tem dán sản phẩm — tên to, giá đậm, mã vạch vừa khổ (không tràn 40×30).
  static PosPrintTemplateV2 _productLabelPreset({
    required String paperSize,
    required String printerProfile,
    required double titleSize,
    required double bodySize,
    required double smallSize,
    String? name,
  }) {
    final compact = paperSize.contains('40x30') ||
        paperSize.contains('35x22') ||
        paperSize.contains('22');
    return PosPrintTemplateV2(
      paperSize: paperSize,
      printerProfile: printerProfile,
      documentType: PosPrintDocumentTypes.barcodeLabel,
      name: name ??
          (paperSize.contains('40x30') ? 'Tem SP 40×30' : 'Tem SP 50×30'),
      blocks: [
        if (!compact)
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Ten_Cua_Hang',
            style: PosPrintTextStyle(
              fontSize: smallSize,
              bold: true,
              align: PosPrintTextAlign.center,
            ),
          ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ten_Hang_Hoa',
          style: PosPrintTextStyle(
            fontSize: compact ? 24 : titleSize + 2,
            bold: true,
            align: PosPrintTextAlign.center,
          ),
        ),
        if (!compact)
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Thong_So',
            style: PosPrintTextStyle(
              fontSize: smallSize,
              align: PosPrintTextAlign.center,
            ),
          ),
        PosPrintBlock(
          type: PosPrintBlockType.barcode,
          field: 'Ma_Vach',
          barcodeHeight: compact ? 36 : 48,
          barcodeShowText: !compact,
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr('{Don_Gia} đ'),
          style: PosPrintTextStyle(
            fontSize: compact ? 20 : bodySize + 2,
            bold: true,
            align: PosPrintTextAlign.center,
          ),
        ),
      ],
    );
  }

  /// Tem thông số kỹ thuật: tên hàng · thuộc tính · thương hiệu / KL / KT / bảo hành · QR nội dung tự soạn.
  /// Dòng có trường trống tự bỏ (hàng không khai báo bảo hành → không in «Bảo hành:»).
  static PosPrintTemplateV2 _specLabelPreset({
    required String paperSize,
    required String printerProfile,
    required double titleSize,
    required double smallSize,
    String? name,
  }) {
    final h = PosPrintPaperSizes.heightMm(paperSize);
    final compact = h <= 30;
    PosPrintBlock line(String text, {bool bold = false}) => PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr(text),
          style: PosPrintTextStyle(fontSize: compact ? 14 : smallSize, bold: bold),
        );
    return PosPrintTemplateV2(
      paperSize: paperSize,
      printerProfile: printerProfile,
      documentType: PosPrintDocumentTypes.specLabel,
      name: name ?? 'Tem thông số ${PosPrintPaperSizes.displayLabel(paperSize)}',
      blocks: [
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ten_Hang_Hoa',
          style: PosPrintTextStyle(
            fontSize: compact ? 20 : titleSize,
            bold: true,
            align: PosPrintTextAlign.center,
          ),
        ),
        if (compact)
          line('{Thong_So}')
        else ...[
          line('Mã: {Ma_Hang}'),
          line('{Thuoc_Tinh}'),
          line('Thương hiệu: {Thuong_Hieu}'),
          line('Khối lượng: {Khoi_Luong_SP}'),
          line('Kích thước: {Kich_Thuoc}'),
          line('Bảo hành: {Bao_Hanh}', bold: true),
        ],
        PosPrintBlock(
          type: PosPrintBlockType.barcode,
          field: 'Ma_Vach',
          barcodeQr: true,
          codeContent: '{Ma_Hang}\n{Ten_Hang_Hoa}\n{Thong_So}',
          barcodeHeight: 120,
          barcodeShowText: false,
        ),
      ],
    );
  }

  /// Tem cân hàng tươi: tên hàng · KL × đơn giá · THÀNH TIỀN to · mã cân · ngày giờ in / HSD.
  static PosPrintTemplateV2 _scaleLabelPreset({
    required String paperSize,
    required String printerProfile,
    required double titleSize,
    required double bodySize,
    required double smallSize,
    String? name,
  }) {
    final compact = paperSize.contains('40x30') ||
        paperSize.contains('35x22') ||
        paperSize.contains('22');
    return PosPrintTemplateV2(
      paperSize: paperSize,
      printerProfile: printerProfile,
      documentType: PosPrintDocumentTypes.scaleLabel,
      name: name ?? (paperSize.contains('40x30') ? 'Tem cân 40×30' : 'Tem cân 50×30'),
      blocks: [
        if (!compact)
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: 'Ten_Cua_Hang',
            style: PosPrintTextStyle(fontSize: smallSize, bold: true, align: PosPrintTextAlign.center),
          ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ten_Hang_Hoa',
          style: PosPrintTextStyle(
            fontSize: compact ? 22 : titleSize,
            bold: true,
            align: PosPrintTextAlign.center,
          ),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.pair,
          leftField: 'Khoi_Luong',
          rightField: 'Don_Gia_Kg',
          // Khối lượng / đơn giá phải đọc rõ để khách đối chiếu — không dùng cỡ chữ nhỏ.
          style: PosPrintTextStyle(fontSize: compact ? 20 : bodySize, bold: true),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr('{Thanh_Tien} đ'),
          style: PosPrintTextStyle(
            fontSize: compact ? 26 : bodySize + 8,
            bold: true,
            align: PosPrintTextAlign.center,
          ),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.barcode,
          field: 'Ma_Vach',
          barcodeHeight: compact ? 34 : 44,
          barcodeShowText: !compact,
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr('In: {Ngay_Gio_In}'),
          style: PosPrintTextStyle(fontSize: compact ? 16 : smallSize, align: PosPrintTextAlign.center),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr('HSD: {HSD}'),
          style: PosPrintTextStyle(fontSize: compact ? 16 : smallSize, bold: true, align: PosPrintTextAlign.center),
        ),
      ],
    );
  }

  /// Tem báo bếp / tem ly — ít dòng, tên món to, không tràn viền.
  static PosPrintTemplateV2 _kitchenLabelPreset({
    required String paperSize,
    required String printerProfile,
    required double titleSize,
    required double bodySize,
    required double smallSize,
    String? name,
  }) {
    final compact = paperSize.contains('40x30') ||
        paperSize.contains('35x22') ||
        paperSize.contains('22');
    return PosPrintTemplateV2(
      paperSize: paperSize,
      printerProfile: printerProfile,
      documentType: PosPrintDocumentTypes.kitchenLabel,
      name: name ??
          (paperSize.contains('40x30') ? 'Tem bếp 40×30' : 'Tem bếp 50×30'),
      // Cùng bố cục «Tem ly chuẩn» của trình soạn tem: TÊN QUÁN / mã đơn + giờ / tên món (size) / topping + ghi
      // chú / bàn__[ly/tổng]__giá.
      blocks: [
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ten_Cua_Hang_In_Hoa',
          style: PosPrintTextStyle(fontSize: smallSize + 4, bold: true, align: PosPrintTextAlign.center),
        ),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: '{Ma_Don_Hang} {Gio}',
          style: PosPrintTextStyle(fontSize: smallSize, align: PosPrintTextAlign.center),
        ),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ten_Hang_Hoa',
          // Chỉ tên món (cả dòng). Size + topping + ghi chú ở dòng dưới, số thứ tự ly ở dòng cuối [1/3].
          fields: const ['Ten_Hang_Hoa'],
          style: PosPrintTextStyle(
            fontSize: compact ? bodySize + 4 : titleSize,
            bold: true,
          ),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: '{Don_Vi_Tinh} {Topping_Ghi_Chu}',
          style: PosPrintTextStyle(
            fontSize: compact ? smallSize + 2 : bodySize - 2,
            align: PosPrintTextAlign.left,
          ),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: '{Ten_Ban}__[{So_Luong}]__{Don_Gia}₫',
          style: PosPrintTextStyle(fontSize: smallSize + 2, bold: true, align: PosPrintTextAlign.center),
        ),
      ],
    );
  }

  static PosPrintTemplateV2 _kitchenPreset({
    required String documentType,
    required String paperSize,
    required String printerProfile,
    required double titleSize,
    required double bodySize,
    String? name,
    required bool isCancel,
  }) {
    final k80 = paperSize == PosPrintPaperSizes.k80;
    final itemSize = k80 ? bodySize + 2 : bodySize;
    return PosPrintTemplateV2(
      paperSize: paperSize,
      printerProfile: printerProfile,
      documentType: documentType,
      stdRev: kPosPrintStdRev,
      name: name ??
          (isCancel
              ? (k80 ? 'Hủy bếp K80' : 'Hủy bếp K58')
              : (k80 ? 'Bếp K80' : 'Bếp K58')),
      blocks: [
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ten_Ban',
          style: PosPrintTextStyle(
            fontSize: titleSize,
            bold: true,
            align: PosPrintTextAlign.center,
          ),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr(isCancel ? '*** PHIẾU HỦY ***' : '*** BÁO CHẾ BIẾN ***'),
          style: PosPrintTextStyle(
            fontSize: titleSize - 2,
            bold: true,
            align: PosPrintTextAlign.center,
          ),
        ),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr('Mã HĐ: {Ma_Don_Hang}'),
          style: PosPrintTextStyle(fontSize: bodySize, bold: true),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr('NV: {Nguoi_Ban}'),
          style: PosPrintTextStyle(fontSize: bodySize, bold: true),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr('Gọi lúc: {Ngay} {Gio}'),
          style: PosPrintTextStyle(fontSize: bodySize, bold: true),
        ),
        // Lượt gọi (lần báo bếp thứ mấy của bàn), loại đơn (mang về / giao), số khách — dòng trống tự bỏ.
        for (final f in const [('Dot_Goi', 'Lượt gọi'), ('Loai_Don', 'Loại đơn'), ('So_Khach', 'Số khách')])
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: f.$1,
            label: f.$2,
            style: PosPrintTextStyle(fontSize: bodySize, bold: true),
          ),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        PosPrintBlock(
          type: PosPrintBlockType.lineItemsKitchen,
          style: PosPrintTextStyle(fontSize: itemSize, bold: true),
        ),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        for (final f in const [('Tong_So_Mon', 'Tổng số món'), ('Ghi_Chu_Don', 'Ghi chú đơn')])
          PosPrintBlock(
            type: PosPrintBlockType.field,
            field: f.$1,
            label: f.$2,
            style: PosPrintTextStyle(fontSize: bodySize, bold: true),
          ),
      ],
    );
  }

  /// Mẫu KDS «Làm xong» — khác phiếu báo chế biến.
  static PosPrintTemplateV2 kdsReady({
    required String paperSize,
    required String printerProfile,
  }) {
    final k80 = paperSize == PosPrintPaperSizes.k80;
    final titleSize = k80 ? 40.0 : 36.0;
    final bodySize = k80 ? 26.0 : 22.0;
    final itemSize = k80 ? bodySize + 2 : bodySize;
    return PosPrintTemplateV2(
      paperSize: paperSize,
      printerProfile: printerProfile,
      documentType: PosPrintDocumentTypes.kitchenSlip,
      name: k80 ? 'Ra món K80' : 'Ra món K58',
      blocks: [
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Tieu_De_In',
          style: PosPrintTextStyle(
            fontSize: titleSize,
            bold: true,
            align: PosPrintTextAlign.center,
          ),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.field,
          field: 'Ten_Ban',
          style: PosPrintTextStyle(
            fontSize: titleSize - 6,
            bold: true,
            align: PosPrintTextAlign.center,
          ),
        ),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr('Mã đơn hàng: {Ma_Don_Hang}'),
          style: PosPrintTextStyle(fontSize: bodySize, bold: true),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr('Thời gian gọi: {Gio_Goi}'),
          style: PosPrintTextStyle(fontSize: bodySize, bold: true),
        ),
        PosPrintBlock(
          type: PosPrintBlockType.text,
          text: tr('Thời gian ra: {Gio_Ra}'),
          style: PosPrintTextStyle(fontSize: bodySize, bold: true),
        ),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        PosPrintBlock(
          type: PosPrintBlockType.lineItemsKitchen,
          style: PosPrintTextStyle(fontSize: itemSize, bold: true),
        ),
      ],
    );
  }

  static List<PosPrintTemplateV2> seedSetForDocument(String documentType) {
    if (documentType == PosPrintDocumentTypes.kitchenLabel) {
      return [
        for (final size in PosPrintPaperSizes.kitchenLabelSizes)
          build(
            documentType: documentType,
            paperSize: size,
            printerProfile: PosPrintPrinterProfiles.genericK58,
            name: 'Tem báo bếp ${PosPrintPaperSizes.displayLabel(size)}',
          ),
      ];
    }
    if (documentType == PosPrintDocumentTypes.scaleLabel) {
      return [
        for (final size in PosPrintPaperSizes.productLabelSizes.take(6))
          build(
            documentType: documentType,
            paperSize: size,
            printerProfile: PosPrintPrinterProfiles.genericK58,
            name: 'Tem cân ${PosPrintPaperSizes.displayLabel(size)}',
          ),
      ];
    }
    if (documentType == PosPrintDocumentTypes.specLabel) {
      return [
        for (final size in const ['roll_1_60x40', 'roll_1_50x30', 'roll_1_75x100'])
          build(
            documentType: documentType,
            paperSize: size,
            printerProfile: PosPrintPrinterProfiles.genericK58,
            name: 'Tem thông số ${PosPrintPaperSizes.displayLabel(size)}',
          ),
      ];
    }
    if (documentType == PosPrintDocumentTypes.barcodeLabel) {
      return [
        for (final size in PosPrintPaperSizes.productLabelSizes.take(6))
          build(
            documentType: documentType,
            paperSize: size,
            printerProfile: PosPrintPrinterProfiles.genericK58,
            name: 'Tem sản phẩm ${PosPrintPaperSizes.displayLabel(size)}',
          ),
      ];
    }
    return [
      build(
        documentType: documentType,
        paperSize: PosPrintPaperSizes.k58,
        printerProfile: PosPrintPrinterProfiles.sunmiK58,
        name: 'Sunmi K57/K58 — ${PosPrintDocumentTypes.all[documentType] ?? documentType}',
      ),
      build(
        documentType: documentType,
        paperSize: PosPrintPaperSizes.k80,
        printerProfile: PosPrintPrinterProfiles.sunmiK80,
        name: 'Sunmi K80 — ${PosPrintDocumentTypes.all[documentType] ?? documentType}',
      ),
      build(
        documentType: documentType,
        paperSize: PosPrintPaperSizes.k80,
        printerProfile: PosPrintPrinterProfiles.zywellK80,
        name: 'Zywell K80 — ${PosPrintDocumentTypes.all[documentType] ?? documentType}',
      ),
    ];
  }
}
