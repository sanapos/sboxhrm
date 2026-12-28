/// Đọc số tiền thành chữ tiếng Việt (đồng chẵn).
String vietnameseMoneyInWords(int amount) {
  final n = amount.abs();
  if (n == 0) return 'Không đồng';
  return '${_capitalizeFirst(_readWhole(n, false))} đồng chẵn';
}

/// Đọc từ nhóm cao xuống thấp. [hasHigherGroup] = phía trước đã đọc nhóm nào chưa: chỉ khi có mới thêm
/// «không trăm lẻ» — thiếu điều này hóa đơn 1.915.000 in thành «Lẻ một triệu…», 1.000.005 mất «không trăm lẻ».
/// Tách theo khối tỷ: 1.500 tỷ là «một nghìn năm trăm tỷ», không phải «một nghìn tỷ năm trăm tỷ».
String _readWhole(int n, bool hasHigherGroup) {
  const billion = 1000000000;
  const sizes = [1000000, 1000, 1];
  const names = [' triệu', ' nghìn', ''];
  final parts = <String>[];
  var higher = hasHigherGroup;
  if (n >= billion) {
    parts.add('${_readWhole(n ~/ billion, higher)} tỷ');
    higher = true;
  }
  for (var i = 0; i < sizes.length; i++) {
    final group = (n % billion) ~/ sizes[i] % 1000;
    if (group == 0) continue;
    parts.add('${_readThreeDigits(group, higher)}${names[i]}');
    higher = true;
  }
  return parts.join(' ');
}

String _capitalizeFirst(String s) {
  if (s.isEmpty) return s;
  return s[0].toUpperCase() + s.substring(1);
}

String _readThreeDigits(int n, bool hasHigherGroup) {
  final hundred = n ~/ 100;
  final ten = (n % 100) ~/ 10;
  final unit = n % 10;
  final parts = <String>[];

  if (hundred > 0) {
    parts.add('${_digitWord(hundred)} trăm');
  } else if (hasHigherGroup && (ten > 0 || unit > 0)) {
    parts.add('không trăm');
  }

  if (ten > 1) {
    parts.add('${_digitWord(ten)} mươi');
    if (unit == 1) {
      parts.add('mốt');
    } else if (unit == 5) {
      parts.add('lăm');
    } else if (unit > 0) {
      parts.add(_digitWord(unit));
    }
  } else if (ten == 1) {
    parts.add('mười');
    if (unit == 1) {
      parts.add('một');
    } else if (unit == 5) {
      parts.add('lăm');
    } else if (unit > 0) {
      parts.add(_digitWord(unit));
    }
  } else if (unit > 0) {
    if (hundred > 0 || hasHigherGroup) {
      parts.add('lẻ');
    }
    parts.add(_digitWord(unit));
  }

  return parts.join(' ');
}

String _digitWord(int d) {
  const w = [
    'không',
    'một',
    'hai',
    'ba',
    'bốn',
    'năm',
    'sáu',
    'bảy',
    'tám',
    'chín',
  ];
  return w[d.clamp(0, 9)];
}
