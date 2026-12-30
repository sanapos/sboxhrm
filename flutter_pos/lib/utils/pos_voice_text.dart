/// Đổi câu cần đọc thành các «tiếng» có trong gói giọng Việt đóng sẵn trong app.
/// File này giống hệt nhau ở flutter_client và flutter_pos.
library;

/// Một mảnh âm thanh cần phát: [key] trong gói giọng, rồi nghỉ [pauseMs].
class PosVoiceUnit {
  const PosVoiceUnit(this.key, {this.pauseMs = 0});

  final String key;
  final int pauseMs;

  @override
  bool operator ==(Object other) =>
      other is PosVoiceUnit && other.key == key && other.pauseMs == pauseMs;

  @override
  int get hashCode => Object.hash(key, pauseMs);

  @override
  String toString() => pauseMs == 0 ? key : '$key~$pauseMs';
}

const kVoicePauseComma = 160;
const kVoicePauseStop = 320;

const _toneMarks = {
  'à': 'a2', 'á': 'a3', 'ả': 'a4', 'ã': 'a5', 'ạ': 'a6',
  'ằ': 'ă2', 'ắ': 'ă3', 'ẳ': 'ă4', 'ẵ': 'ă5', 'ặ': 'ă6',
  'ầ': 'â2', 'ấ': 'â3', 'ẩ': 'â4', 'ẫ': 'â5', 'ậ': 'â6',
  'è': 'e2', 'é': 'e3', 'ẻ': 'e4', 'ẽ': 'e5', 'ẹ': 'e6',
  'ề': 'ê2', 'ế': 'ê3', 'ể': 'ê4', 'ễ': 'ê5', 'ệ': 'ê6',
  'ì': 'i2', 'í': 'i3', 'ỉ': 'i4', 'ĩ': 'i5', 'ị': 'i6',
  'ò': 'o2', 'ó': 'o3', 'ỏ': 'o4', 'õ': 'o5', 'ọ': 'o6',
  'ồ': 'ô2', 'ố': 'ô3', 'ổ': 'ô4', 'ỗ': 'ô5', 'ộ': 'ô6',
  'ờ': 'ơ2', 'ớ': 'ơ3', 'ở': 'ơ4', 'ỡ': 'ơ5', 'ợ': 'ơ6',
  'ù': 'u2', 'ú': 'u3', 'ủ': 'u4', 'ũ': 'u5', 'ụ': 'u6',
  'ừ': 'ư2', 'ứ': 'ư3', 'ử': 'ư4', 'ữ': 'ư5', 'ự': 'ư6',
  'ỳ': 'y2', 'ý': 'y3', 'ỷ': 'y4', 'ỹ': 'y5', 'ỵ': 'y6',
};

/// Dấu rời (kiểu gõ trên máy Mac / iPhone): huyền, sắc, hỏi, ngã, nặng.
const _combiningTone = {'\u0300': '2', '\u0301': '3', '\u0309': '4', '\u0303': '5', '\u0323': '6'};
const _combiningShape = {
  'a\u0302': 'â', 'e\u0302': 'ê', 'o\u0302': 'ô',
  'a\u0306': 'ă', 'o\u031b': 'ơ', 'u\u031b': 'ư',
};

/// «hòa» và «hoà» cùng ra «hoa2», «thúy» và «thuý» cùng ra «thuy3». Chữ không dấu: thanh 1.
String posVoiceSyllableKey(String word) {
  var tone = '1';
  final b = StringBuffer();
  for (final ch in word.toLowerCase().split('')) {
    final ct = _combiningTone[ch];
    if (ct != null) {
      tone = ct;
      continue;
    }
    final m = _toneMarks[ch];
    if (m != null) {
      b.write(m[0]);
      tone = m[1];
    } else {
      b.write(ch);
    }
  }
  var s = b.toString();
  _combiningShape.forEach((k, v) => s = s.replaceAll(k, v));
  return '$s$tone';
}

const _digits = ['không', 'một', 'hai', 'ba', 'bốn', 'năm', 'sáu', 'bảy', 'tám', 'chín'];

String _under1000(int n, {required bool full}) {
  final h = n ~/ 100, t = (n % 100) ~/ 10, u = n % 10;
  final out = <String>[];
  if (h > 0 || full) out.addAll([_digits[h], 'trăm']);
  if (t == 0) {
    if (u > 0) {
      if (out.isNotEmpty) out.add('linh');
      out.add(_digits[u]);
    }
  } else {
    if (t == 1) {
      out.add('mười');
    } else {
      out.addAll([_digits[t], 'mươi']);
    }
    if (u == 1) {
      out.add(t > 1 ? 'mốt' : 'một');
    } else if (u == 5) {
      out.add('lăm');
    } else if (u > 0) {
      out.add(_digits[u]);
    }
  }
  return out.join(' ');
}

/// Số nguyên thành chữ. Số bắt đầu bằng 0 («05») hoặc quá dài thì đọc từng chữ số.
String posVoiceNumber(String digits) {
  if (digits.isEmpty) return '';
  if ((digits.length > 1 && digits.startsWith('0')) || digits.length > 9) {
    return digits.split('').map((d) => _digits[int.parse(d)]).join(' ');
  }
  final n = int.parse(digits);
  if (n == 0) return _digits[0];
  final mil = n ~/ 1000000, tho = (n % 1000000) ~/ 1000, rest = n % 1000;
  final out = <String>[];
  if (mil > 0) out.add('${_under1000(mil, full: false)} triệu');
  if (tho > 0) out.add('${_under1000(tho, full: mil > 0)} nghìn');
  if (rest > 0) out.add(_under1000(rest, full: out.isNotEmpty));
  return out.join(' ');
}

const _units = {
  'ml': 'mi li lít', 'l': 'lít', 'lít': 'lít', 'g': 'gam', 'gr': 'gam', 'kg': 'ki lô gam',
  'cm': 'xăng ti mét', 'mm': 'mi li mét', 'm': 'mét', 'k': 'nghìn', 'h': 'giờ', 'p': 'phần',
};

/// Tên gọi nước ngoài hay gặp trong thực đơn, viết theo cách người Việt đọc.
const _foreign = {
  'americano': 'a mê ri ca nô', 'bacon': 'bây cần', 'bar': 'ba', 'bbq': 'bi bi kiu',
  'beefsteak': 'bít tết', 'burger': 'bơ gơ', 'cacao': 'ca cao', 'cafe': 'ca phê', 'café': 'ca phê',
  'california': 'ca li pho ni a', 'capuchino': 'ca pu chi nô', 'cappuccino': 'ca pu chi nô',
  'caramel': 'ca ra men', 'cheese': 'chi', 'chocolate': 'sô cô la', 'choco': 'sô cô',
  'coca': 'cô ca', 'cola': 'cô la', 'cocktail': 'cóc tai', 'coffee': 'cóp phi', 'combo': 'com bô',
  'cookie': 'cúc ki', 'cookies': 'cúc ki', 'cream': 'cờ rim', 'espresso': 'ét pờ rét sô',
  'fanta': 'phan ta', 'freeze': 'phờ ri', 'hamburger': 'ham bơ gơ', 'heineken': 'hai nơ ken',
  'hotdog': 'hót đóc', 'ice': 'ai', 'ketchup': 'két chúp', 'kimchi': 'kim chi', 'latte': 'la tê',
  'lemon': 'lê mân', 'macchiato': 'mác ki a tô', 'matcha': 'mát cha', 'milk': 'miu', 'mix': 'mích',
  'mocha': 'mô ca', 'mojito': 'mô hi tô', 'mousse': 'mút', 'oolong': 'ô long', 'online': 'on lai',
  'pasta': 'pát ta', 'pepsi': 'pép si', 'pizza': 'pi da', 'premium': 'pờ ri mi um',
  'ramen': 'ra men', 'redbull': 'rét bun', 'salad': 'xa lát', 'salmon': 'xan mần',
  'sashimi': 'sa si mi', 'set': 'xét', 'size': 'sai', 'smoothie': 'sờ mu thi', 'snack': 'sờ nách',
  'soda': 'xô đa', 'spaghetti': 'pa ghét ti', 'spicy': 'sờ pai xi', 'sting': 'sờ tinh',
  'strongbow': 'sờ trong bâu', 'sushi': 'su si', 'takeaway': 'tây cơ quây', 'tea': 'ti',
  'tiger': 'tai gơ', 'tiramisu': 'ti ra mi su', 'tokbokki': 'tóc bóc ki', 'topping': 'tóp pinh',
  'vip': 'víp', 'vodka': 'vốt ca', 'whisky': 'uýt ki', 'yakult': 'da cun', 'yaourt': 'da ua',
  'ahamove': 'a ha mu', 'baemin': 'be min', 'bingsu': 'binh su', 'croissant': 'cờ roa xăng', 'donut': 'đô nắt',
  'flan': 'phờ lan', 'grab': 'gờ ráp', 'jam': 'gem', 'jelly': 'giê li', 'lipton': 'líp tần', 'mango': 'men gô',
  'mayonnaise': 'mai o ne', 'mozzarella': 'mô da rê la', 'panna': 'pan na', 'cotta': 'cốt ta', 'pate': 'pa tê',
  'pudding': 'pút đinh', 'sapoche': 'sa bô chê', 'sandwich': 'xăng quít', 'shopee': 'sóp pi', 'steak': 'sờ tếch',
  'syrup': 'xi rô', 'toast': 'tốt', 'yogurt': 'da ua',
};

const _letters = {
  'a': 'a', 'b': 'bê', 'c': 'xê', 'd': 'dê', 'đ': 'đê', 'e': 'e', 'f': 'ép', 'g': 'gờ', 'h': 'hát',
  'i': 'i', 'j': 'di', 'k': 'ca', 'l': 'lờ', 'm': 'mờ', 'n': 'nờ', 'o': 'o', 'p': 'pê', 'q': 'quy',
  'r': 'rờ', 's': 'ét', 't': 'tê', 'u': 'u', 'v': 'vê', 'w': 'vê kép', 'x': 'ích', 'y': 'i dài', 'z': 'dét',
};

final _tokenRe = RegExp(r'(\d+(?:[.,]\d+)*)|([a-zA-Z\u00C0-\u024F\u1E00-\u1EFF\u0300-\u036F]+)|([%&+])|([.!?;:\n]+)|([,\-–—/()\[\]|]+)');
final _groupedRe = RegExp(r'^\d{1,3}([.,]\d{3})+$');

List<String> _numberWords(String raw) {
  if (_groupedRe.hasMatch(raw)) return posVoiceNumber(raw.replaceAll(RegExp(r'[.,]'), '')).split(' ');
  final parts = raw.split(RegExp(r'[.,]'));
  final out = posVoiceNumber(parts.first).split(' ');
  for (final p in parts.skip(1)) {
    out
      ..add('phẩy')
      ..addAll(posVoiceNumber(p).split(' '));
  }
  return out;
}

/// Câu → các mảnh âm có trong gói. [has] cho biết gói có mảnh đó không; [maxPhrase]: cụm dài nhất trong gói.
List<PosVoiceUnit> posVoiceUnits(String text, bool Function(String key) has, {int maxPhrase = 4}) {
  final words = <String>[]; // khóa từng tiếng; '' = ngắt cụm
  final pauses = <int, int>{}; // vị trí trong words → nghỉ
  void pause(int ms) {
    if (words.isEmpty) return;
    final i = words.length - 1;
    if ((pauses[i] ?? 0) < ms) pauses[i] = ms;
  }

  void addWord(String w) => words.addAll(_wordKeys(w, has));

  var afterNumber = false;
  for (final m in _tokenRe.allMatches(text)) {
    final num = m.group(1), word = m.group(2), sym = m.group(3);
    if (num != null) {
      _numberWords(num).forEach(addWord);
      afterNumber = true;
      continue;
    }
    if (word != null) {
      final unit = afterNumber ? _units[word.toLowerCase()] : null;
      (unit ?? word).split(' ').forEach(addWord);
    } else if (sym != null) {
      (sym == '%' ? 'phần trăm' : sym == '&' ? 'và' : 'cộng').split(' ').forEach(addWord);
    } else {
      pause(m.group(4) != null ? kVoicePauseStop : kVoicePauseComma);
    }
    afterNumber = false;
  }

  // Ghép cụm dài nhất có sẵn trong gói («trà sữa», «số lượng») cho liền hơi, không ghép qua chỗ nghỉ.
  final out = <PosVoiceUnit>[];
  var i = 0;
  while (i < words.length) {
    var n = 1;
    for (var len = maxPhrase; len > 1; len--) {
      if (i + len > words.length) continue;
      if (Iterable<int>.generate(len - 1).any((k) => pauses.containsKey(i + k))) continue;
      if (has(words.sublist(i, i + len).join(' '))) {
        n = len;
        break;
      }
    }
    out.add(PosVoiceUnit(words.sublist(i, i + n).join(' '), pauseMs: pauses[i + n - 1] ?? 0));
    i += n;
  }
  return out;
}

List<String> _wordKeys(String word, bool Function(String) has) {
  final w = word.toLowerCase();
  final foreign = _foreign[w];
  if (foreign != null) return [for (final p in foreign.split(' ')) ..._syllable(p, has)];
  final key = posVoiceSyllableKey(w);
  if (has(key)) return [key];
  if (w.length > 1 && !RegExp('[aăâeêioôơuưyà-ỹ]').hasMatch(w)) return _spell(w, has);
  return _split(key.substring(0, key.length - 1), key.substring(key.length - 1), has);
}

List<String> _syllable(String s, bool Function(String) has) {
  final key = posVoiceSyllableKey(s);
  return has(key) ? [key] : _split(key.substring(0, key.length - 1), key.substring(key.length - 1), has);
}

List<String> _spell(String w, bool Function(String) has) => [
      for (final ch in w.split(''))
        if (_letters[ch] != null)
          for (final p in _letters[ch]!.split(' '))
            if (has(posVoiceSyllableKey(p))) posVoiceSyllableKey(p),
    ];

/// Từ lạ: cắt dần thành những tiếng dài nhất đọc được. Tiếng tận cùng p, t, c, ch phải có thanh sắc.
List<String> _split(String base, String tone, bool Function(String) has) {
  final out = <String>[];
  var i = 0;
  while (i < base.length) {
    String? hit;
    var used = 0;
    for (var len = base.length - i; len > 0 && hit == null; len--) {
      final piece = base.substring(i, i + len);
      // Một phụ âm đứng lẻ thì để đánh vần, đừng bắt nhầm.
      if (len == 1 && !RegExp('[aăâeêioôơuưy]').hasMatch(piece)) break;
      for (final t in [tone, '1', '3', '2', '6', '4', '5']) {
        if (has('$piece$t')) {
          hit = '$piece$t';
          used = len;
          break;
        }
      }
    }
    if (hit != null) {
      out.add(hit);
      i += used;
    } else {
      out.addAll(_spell(base[i], has));
      i++;
    }
  }
  return out;
}
