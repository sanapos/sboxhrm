#!/usr/bin/env python3
"""Collect every Vietnamese UI string the app can show, for ko/ja/zh (and missing en).

Sources:
  * lib/l10n/en_ui_map.g.dart  — the existing VI→EN map (keys = runtime strings)
  * every Vietnamese string literal in lib/, not only tr('…') arguments: much UI copy
    reaches tr() through a variable, getter or config list
  * the 'vi' section of lib/l10n/app_localizations.dart

A literal is read as Dart builds it, so the pack holds what tr() really receives:
  * adjacent literals ('a' 'b') are one sentence
  * a value ($x, ${f(x)}) is a {0}, {1}… hole, matched at runtime by app_tr.dart
  * an optional tail ('$n đơn${late > 0 ? ' · $late trễ' : ''}') is an entry of its own,
    ' · {0} trễ'; app_tr.dart takes known tails off before looking up the rest
  * copy that varies inside a sentence ('${on ? 'đang bật' : 'đang tắt'} từ $t') gives one
    whole sentence per wording, so each language keeps its own word order

Writes tool/i18n/source.json, and tool/i18n/work/where.json (file:line of each string).
"""
from __future__ import annotations

import itertools
import json
import re
from dataclasses import dataclass
from pathlib import Path

from dart_scan import Hole, Literal, branches, literals, skip_string

ROOT = Path(__file__).resolve().parent.parent
LIB = ROOT / "lib"
OUT_DIR = ROOT / "tool" / "i18n"
# Lists of sentences this script cannot read off the Dart code, see [listed]: what the server writes and the
# app shows, and what the app builds from a fixed set of labels ('Sửa $title').
SERVER_COPY = OUT_DIR / "server_vi.txt"
COMPOSED_COPY = OUT_DIR / "ghep_vi.txt"
# In both: flutter_pos has none of what follows.
MAIN_APP_ONLY = "# === Chỉ app chính ==="

VN = re.compile(
    r"[àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ"
    r"ÀÁẠẢÃÂẦẤẬẨẪĂẰẮẶẲẴÈÉẸẺẼÊỀẾỆỂỄÌÍỊỈĨÒÓỌỎÕÔỒỐỘỔỖƠỜỚỢỞỠÙÚỤỦŨƯỪỨỰỬỮỲÝỴỶỸĐ]"
)
# Vietnamese that happens to need no diacritic, which VN cannot see: 'Kho', 'Doanh thu', '{0} ca', 'NV: {0}'.
# Copy when every word is one of these. Not here: words that are mostly names (Lan, Mai, Nam).
PLAIN_WORDS = set("""ca kho tem in treo xem xong giao nhanh theo trong sau trang khu khung bao thu chi doanh kinh tin
    vui chung nay cao ra tay vai eo xoay ly thanh cho hoa mua tra ghi sai sinh sp seri""".split())
# Not here either: T2 … T7, CN — also names of tables and floors, so [trWeekday] shows them.
ABBREVIATIONS = set("""NV NCC SL SP HSD NSX KH TT STT DT LN GV CK MST YC QL CL TB TS NVL GD GT CCCD CMND KCT MK TK KM
    MCC""".split())
# May stand beside them: 'In QR', 'Topping +{0} / ly', 'Thanh POS'.
BESIDE = {"qr", "pdf", "pos", "app", "link", "topping", "bill", "top", "ot", "mm", "cm"}
WORD = re.compile(r"[^\W_]*[^\W\d_][^\W_]*(?:-[^\W\d_]+)*")
# A number of the app's own, not copy: 'NV{0}', 'CA-{0}'.
CODE = re.compile(r"[^\W_]-?\{\d+\}|\{\d+\}[^\W\d_]")
TERABYTES = "{0} TB"
TR_CALLS = {"tr", "trN", "trOr", "trAs", "trName", "trLabel"}
# Mojibake leftovers (Ã, Â, â€…) — never real UI copy.
# (A bare "Ã" is real Vietnamese — "MÃ CỬA HÀNG" — so only match the byte pairs.)
MOJIBAKE = re.compile(r"[ÃÂ][\u0080-¿]|â€|Ä‘|Æ°|á»|áº")
PLACEHOLDER = re.compile(r"\{(\d+)\}")
LETTER = re.compile(r"[^\W\d_]")
# How a tail starts: ' · 3 trễ', ', bỏ qua 2', ' (nửa ca)', '\nIn xong'…
TAIL = re.compile(r"[\s,.;:(·•—–|/&+-]")
# Printed documents and rich-text samples, or a regex built from pieces: never UI labels.
MARKUP = re.compile(r"^## |</?(?:table|thead|tbody|tr|td|th|div|span|p|h[1-6]|b|br|style)\b|font-family:|\\s\*|\[0-9\]", re.I)
# A field of a print template or document number: {Ma_Hang}, {YYYY}, {SEQ:3}. «Mã: {Ma_Hang}» is template content;
# a longer sentence is a hint about the fields.
FIELD = re.compile(r"\{[A-Z]\w*(?::\w+)?\}")
# An amount written out ('35.000 đ'), an example or a preset: the same in every language. As an entry it would
# also claim a price that happens to be that much.
AMOUNT = re.compile(r"\s*[-+]?\d[\d.]* ?đ\s*")
# What a hint starts with; the example itself stays as typed ('VD: 079201001234', 'vd 05:00-16:00').
EXAMPLES = ("VD: {0}", "VD {0}", "vd {0}", "vd. {0}")
# 'Mai' alone is a name; with a time after it, it is «ngày mai».
TOMORROW = "Mai {0}"
# «12,5 tr», «20tr»: millions.
MILLIONS = ("{0} tr", "{0}tr")
# Copy that leaves the app in Vietnamese on purpose: messages and workout plans for customers.
KEEP_VIETNAMESE = re.compile(r"Quý khách|^Chào .*(?:anh/chị|cửa hàng)|^HÓA ĐƠN ĐIỆN TỬ (?:ký hiệu|số) |^Thứ 2: ")

# app_legal_pages.dart: long legal documents, kept in their source language on purpose.
# pos_resource_words.dart: bảng chữ thay «bàn» → «phòng» / «ghế». Dịch riêng từng chữ («lịch», «của ghế») là hỏng câu ghép.
# vietnam_admin_units.dart: tên tỉnh / xã phường.
# vi_speech_text.dart, pos_voice_text.dart: lời đọc cho loa, bảng phiên âm; luôn đọc tiếng Việt.
# pos_unit_defaults.dart: tên đơn vị là chữ lưu vào món, hiện nguyên văn. pos_cup_label_tracking.dart: mẫu lọc ghi chú và chữ in trên tem.
SKIP_LITERAL_FILES = {"app_legal_pages.dart", "pos_resource_words.dart", "vietnam_admin_units.dart",
                      "vi_speech_text.dart", "pos_voice_text.dart", "pos_unit_defaults.dart",
                      "pos_cup_label_tracking.dart"}
# Arguments compared with data or written to a log, not shown.
SKIP_CALLS = {"RegExp", "debugPrint", "print", "contains", "startsWith", "endsWith",
              "indexOf", "split", "replaceAll", "replaceFirst", "speak"}
# trAs('Trễ', 'Món trễ'): only the meaning is looked up; contextBuilder: the request to the AI; debugLines, perf: a diagnostic log; sheetName: a tab in an Excel file.
SKIP_ARGUMENT = re.compile(r"(?:\btrAs\(|contextBuilder:\s*\(\)\s*=>|debugLines\.add\(|perf\.done\(|sheetName:(?:[^,()]*[?:])?)\s*$")
# Diacritic tables used by search/normalisation code ('àáạảã…').
CHAR_TABLE = re.compile(r"(?:[àáạảãâầấậẩẫăằắặẳẵ]{3}|[èéẹẻẽ]{3}|[ìíịỉĩ]{3}|[òóọỏõ]{3}|[ùúụủũ]{3}|[ỳýỵỷỹ]{3})")
# Search keywords («keywords: ['số liên', …]») are matched against what the user types, never shown.
KEYWORD_LIST = re.compile(r"keywords:\s*(?:const\s*)?(?:<String>\s*)?\[")


@dataclass
class Choice:
    """A hole whose wording depends on a condition."""
    options: list[list]  # each a sentence, see [pieces]; [] = shows nothing
    value: bool          # may also show a plain value


def parse_map(path: Path) -> dict[str, str]:
    pair = re.compile(r"^\s*'((?:[^'\\]|\\.)*)':\s*'((?:[^'\\]|\\.)*)',\s*$")
    out: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        m = pair.match(line)
        if m:
            out[dart_unescape(m.group(1))] = dart_unescape(m.group(2))
    return out


def dart_unescape(s: str) -> str:
    return re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t", "r": ""}.get(m[1], m[1]), s, flags=re.S)


def is_vn(text: str) -> bool:
    if VN.search(text):
        return True
    words = WORD.findall(text)
    known = [w.lower() in PLAIN_WORDS or w in ABBREVIATIONS for w in words]
    return any(known) and all(k or w.lower() in BESIDE for k, w in zip(known, words)) and "_" not in text


def is_key(lit: Literal, code: str) -> bool:
    """A plain word that is data: something to match ('ca'), a map key (wb['Thu Chi'])."""
    text = "".join(p for p in lit.parts if isinstance(p, str))
    if VN.search(text) or lit.call in TR_CALLS:
        return False
    return (len(lit.parts) == 1 and text != "" and text == text.lower()
            or code[:lit.start].endswith("[") and code[lit.end:].startswith("]"))


def has_vn(sentence: list) -> bool:
    return any(is_vn(p) if isinstance(p, str) else isinstance(p, Choice) and any(map(has_vn, p.options))
               for p in sentence)


def pieces(lit: Literal) -> list:
    """A literal as a sentence: text, None (a value) and [Choice]s."""
    out: list = []
    for p in lit.parts:
        if isinstance(p, str):
            out.append(p)
            continue
        options, value = [], False
        for is_literal, code in branches(p.code):
            option = pieces(literals(code)[0]) if is_literal else None
            if option is None or (option and not any(not isinstance(q, str) or LETTER.search(q) for q in option)):
                value = True  # a variable, or a stand-in such as '—'
            else:
                options.append(option)
        if value:
            options = [o for o in options if o]  # '' beside a value: that value is just empty
        if any(map(has_vn, options)):
            out.append(Choice(options, value))
        elif value or any(options):
            out.append(None)
    return out


def stands_alone(option: list) -> bool:
    """Can this wording be an entry by itself, or does a short word need its sentence?"""
    text = "".join(p for p in option if isinstance(p, str))
    m = LETTER.search(text)
    return bool(m) and (m[0].isupper() or len(text.split()) > 2)


def expand(sentence: list, extra: list[list], limit: int = 24) -> list[list]:
    """Every wording of [sentence], without its optional tails; those go to [extra],
    as does wording that stands in for a value ('$name' or 'Khách lẻ')."""
    sentence = list(sentence)
    while len(sentence) > 1 and isinstance(tail := sentence[-1], Choice) and not tail.value:
        tails = [o for o in tail.options if o]
        if not all(isinstance(o[0], str) and TAIL.match(o[0]) for o in tails):
            break
        extra += tails
        sentence.pop()
    slots: list[list[list]] = []
    for p in sentence:
        if not isinstance(p, Choice):
            slots.append([[p]])
            continue
        apart = [o for o in p.options if o and (p.value or len(p.options) > 4) and stands_alone(o)]
        extra += apart
        inside = [o for o in p.options if o not in apart]
        slots.append(([[None]] if p.value or apart else [])
                     + [w for o in inside for w in (expand(o, extra, 6) if o else [[]])])
    out: list[list] = []
    for combo in itertools.islice(itertools.product(*slots), limit):
        merged: list = []
        for p in itertools.chain(*combo):
            if isinstance(p, str) and merged and isinstance(merged[-1], str):
                merged[-1] += p
            elif p is None and merged and merged[-1] is None:
                pass  # two values side by side read as one
            else:
                merged.append(p)
        if merged and merged not in out:
            out.append(merged)
    return out


def render(sentence: list) -> str | None:
    """['Còn ', None, ' món'] → 'Còn {0} món'; None when it is not UI copy."""
    text = "".join(p for p in sentence if p is not None)
    if (len(text.strip()) < 2 or not is_vn(PLACEHOLDER.sub("", text)) or MOJIBAKE.search(text)
            or CHAR_TABLE.search(text) or MARKUP.search(text) or KEEP_VIETNAMESE.search(text) or AMOUNT.fullmatch(text)
            or FIELD.search(text) and len(re.findall(r"\w+", FIELD.sub("", text))) < 4):
        return None
    if None not in sentence:
        return text
    if PLACEHOLDER.search(text):
        return None  # tr('… {0} …').replaceFirst('{0}', …) has its holes written out; do not mix
    n = itertools.count()
    text = "".join("{%d}" % next(n) if p is None else p for p in sentence)
    return None if CODE.search(text) and not VN.search(text) or text == TERABYTES else text


def skipped(lit: Literal, code: str) -> bool:
    """See SKIP_CALLS and SKIP_ARGUMENT."""
    return lit.call in SKIP_CALLS or bool(SKIP_ARGUMENT.search(code, max(0, lit.start - 80), lit.start))


def shown(lit: Literal, code: str) -> bool:
    """Is a literal inside ${…} copy, rather than something to compare or search with?"""
    return (not skipped(lit, code) and not code[lit.end:].lstrip().startswith(("==", "!="))
            and not code[:lit.start].rstrip().endswith(("==", "!=")))


def sentences(text: str) -> dict[str, int]:
    """Every Vietnamese sentence the literals of [text] can build → offset of the literal."""
    out: dict[str, int] = {}

    def add(sentence: list, at: int) -> None:
        extra: list[list] = []
        for wording in expand(sentence, extra):
            if s := render(wording):
                out.setdefault(s, at)
        for e in extra:
            add(e, at)

    def inside(lit: Literal, at: int) -> None:
        """Literals within ${…} that are not a wording of [lit] itself: '${tr('Bàn')} $n'."""
        if any(isinstance(p, str) and MARKUP.search(p) for p in lit.parts):
            return
        for p in lit.parts:
            if not isinstance(p, Hole):
                continue
            wordings = {code for is_literal, code in branches(p.code) if is_literal}
            for sub in literals(p.code):
                if p.code[sub.start:sub.end] not in wordings and shown(sub, p.code) and not is_key(sub, p.code):
                    add(pieces(sub), at)
                inside(sub, at)

    for lit in literals(text):
        if skipped(lit, text):
            continue
        if not is_key(lit, text):
            add(pieces(lit), lit.start)
        inside(lit, lit.start)
    return out


def blank_keywords(text: str) -> str:
    """Empty the keywords: […] lists, keeping every offset."""
    out, i = [], 0
    for m in KEYWORD_LIST.finditer(text):
        if m.start() < i:
            continue
        end = m.end()
        while end < len(text) and text[end] != "]":
            end = skip_string(text, end) if text[end] in "'\"" else end + 1
        out += [text[i:m.end()], re.sub(r"[^\n]", " ", text[m.end():end])]
        i = end
    return "".join(out) + text[i:]


def scan_lib(lib: Path) -> dict[str, str]:
    """Every sentence in [lib] → where it was first seen ('pos_sell_screen.dart:120')."""
    out = dict.fromkeys([*EXAMPLES, TOMORROW, *MILLIONS], Path(__file__).name)
    for p in sorted(lib.rglob("*.dart")):
        if ("l10n" in p.parts and p.name != "app_tr.dart" or p.name.endswith(".g.dart")
                or p.name in SKIP_LITERAL_FILES):
            continue
        text = blank_keywords(p.read_text(encoding="utf-8", errors="ignore"))
        for s, at in sentences(text).items():
            out.setdefault(s, f"{p.name}:{text.count(chr(10), 0, at) + 1}")
    return out


def listed(text: str) -> list[str]:
    """The sentences of a list, one per line; 'Sửa [bàn|phòng]' is two."""
    out: list[str] = []
    for line in text.splitlines():
        if line and not line.startswith("#"):
            parts = re.split(r"\[([^\]]*)\]", line)  # the odd ones are the choices
            out += map("".join, itertools.product(
                *(p.split("|") if i % 2 else [p] for i, p in enumerate(parts))))
    return out


def app_localizations_vi() -> set[str]:
    src = (LIB / "l10n" / "app_localizations.dart").read_text(encoding="utf-8")
    start = src.find("'vi': {")
    end = src.find("'en': {")
    seg = src[start:end]
    vals = re.findall(r"'[A-Za-z0-9_]+'\s*:\s*'((?:[^'\\]|\\.)*)'", seg)
    return {dart_unescape(v) for v in vals}


def main() -> None:
    en_map = parse_map(LIB / "l10n" / "en_ui_map.g.dart")
    where = scan_lib(LIB)
    for p in (SERVER_COPY, COMPOSED_COPY):
        for s in listed(p.read_text(encoding="utf-8")):
            where.setdefault(s, p.name)
    templates = {s for s in where if PLACEHOLDER.search(s)}

    texts = {k for k in en_map if k.strip() and LETTER.search(k) and not MOJIBAKE.search(k)}
    texts |= where.keys() - templates
    texts |= {v for v in app_localizations_vi() if VN.search(v)}

    en_missing = sorted(t for t in texts if en_map.get(t, t) == t)
    (OUT_DIR / "work").mkdir(parents=True, exist_ok=True)
    data = {
        "texts": sorted(texts),
        "templates": sorted(templates),
        "en_missing_texts": en_missing,
    }
    (OUT_DIR / "source.json").write_text(
        json.dumps(data, ensure_ascii=False, indent=1), encoding="utf-8")
    (OUT_DIR / "work" / "where.json").write_text(
        json.dumps(where, ensure_ascii=False, indent=0), encoding="utf-8")
    chars = sum(len(t) for t in texts) + sum(len(t) for t in templates)
    print(f"texts={len(texts)} templates={len(templates)} "
          f"en_missing={len(en_missing)} chars={chars}")


if __name__ == "__main__":
    main()
