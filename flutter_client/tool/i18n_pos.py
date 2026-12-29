#!/usr/bin/env python3
"""English for the Android 6 app (flutter_pos), taken from the main app's translations.

Usage: python tool/i18n_pos.py

flutter_pos speaks Vietnamese and English. Its first table, lib/l10n/en_ui_map.g.dart,
stays as it is; what that one lacks comes from here:
  1. every UI string in flutter_pos/lib, found the way tool/i18n_extract.py finds them,
     and tool/i18n/ghep_vi.txt;
  2. its English, from tool/i18n/pos_en.json (strings only this app has) or from the
     main app (lib/l10n/en_ui_map.g.dart, tool/i18n/en.json).
Also copies lib/l10n/tr_pack.dart, the code that uses them.

Outputs: flutter_pos/lib/l10n/en_ui_more.g.dart
         tool/i18n/work/pos_missing.json — strings without English: put them in
         tool/i18n/pos_en.json, or under "skip" there with the reason, then run again.
"""
from __future__ import annotations

import json

from generate_en_ui_map_dart import dart_escape
from i18n_extract import COMPOSED_COPY, MAIN_APP_ONLY, ROOT, SERVER_COPY, listed, parse_map, scan_lib

I18N = ROOT / "tool" / "i18n"
L10N = ROOT / "lib" / "l10n"
POS = ROOT.parent / "flutter_pos" / "lib"
OUT = POS / "l10n" / "en_ui_more.g.dart"


def translated(entries: dict[str, str]) -> dict[str, str]:
    """An entry equal to its key is a leftover, not a translation."""
    return {vi: en for vi, en in entries.items() if vi != en}


def dart_map(name: str, doc: str, entries: dict[str, str]) -> list[str]:
    return [f"/// {doc}", f"const Map<String, String> {name} = <String, String>{{",
            *(f"  '{dart_escape(vi)}': '{dart_escape(en)}'," for vi, en in sorted(entries.items())),
            "};", ""]


def main() -> None:
    shared = json.loads((I18N / "en.json").read_text(encoding="utf-8"))
    own = json.loads((I18N / "pos_en.json").read_text(encoding="utf-8"))
    english = {**translated(parse_map(L10N / "en_ui_map.g.dart")), **shared["m"],
               **dict(shared["t"]), **own["en"]}
    have = translated(parse_map(POS / "l10n" / "en_ui_map.g.dart"))
    english = {**have, **english}

    more: dict[str, str] = {}
    missing: dict[str, str] = {}
    unseen = {vi: p.name for p in (SERVER_COPY, COMPOSED_COPY)
              for vi in listed(p.read_text(encoding="utf-8").split(MAIN_APP_ONLY)[0])}
    for vi, at in {**unseen, **scan_lib(POS)}.items():
        # That first table is read as whole sentences: one with values in it is needed as a template too.
        if vi in have and "{0}" not in vi or vi in own["skip"]:
            continue
        if vi in english:
            more[vi] = english[vi]
        else:
            missing[vi] = at

    templates = {vi: en for vi, en in more.items() if "{0}" in vi}
    texts = {vi: en for vi, en in more.items() if vi not in templates}
    OUT.write_text("\n".join([
        "// GENERATED — do not edit by hand. Run: python tool/i18n_pos.py (in flutter_client)",
        "// ignore_for_file: prefer_single_quotes",
        "",
        *dart_map("kEnUiMore", "Vietnamese UI string → English, for what `kEnUiMap` lacks.", texts),
        *dart_map("kEnUiTemplates",
                  "The same for sentences with values in them: 'Đã xóa {0} đơn'.", templates),
    ]), encoding="utf-8")
    (POS / "l10n" / "tr_pack.dart").write_bytes((L10N / "tr_pack.dart").read_bytes())

    work = I18N / "work"
    work.mkdir(parents=True, exist_ok=True)
    (work / "pos_missing.json").write_text(
        json.dumps(missing, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"texts={len(texts)} templates={len(templates)} missing={len(missing)}")
    unused = [vi for vi in own["en"] if vi not in more]
    if unused:
        print(f"pos_en.json: {len(unused)} no longer needed: {unused[:5]}")


if __name__ == "__main__":
    main()
