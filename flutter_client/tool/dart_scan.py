#!/usr/bin/env python3
"""Minimal Dart-aware scanner: strings (with interpolation), brackets, args."""
from __future__ import annotations

import re
from dataclasses import dataclass, field

QUOTES = ("'", '"')


def skip_string(text: str, i: int) -> int:
    """text[i] is a quote (possibly preceded by r). Return index after string."""
    raw = False
    if text[i] == "r" and i + 1 < len(text) and text[i + 1] in QUOTES:
        raw = True
        i += 1
    q = text[i]
    triple = text.startswith(q * 3, i)
    term = q * 3 if triple else q
    i += len(term)
    while i < len(text):
        c = text[i]
        if not raw and c == "\\":
            i += 2
            continue
        if not raw and c == "$" and i + 1 < len(text):
            if text[i + 1] == "{":
                i = skip_braces(text, i + 1)
                continue
            j = i + 1
            while j < len(text) and (text[j].isalnum() or text[j] == "_"):
                j += 1
            i = j
            continue
        if text.startswith(term, i):
            return i + len(term)
        i += 1
    return i


def skip_braces(text: str, i: int) -> int:
    """text[i] == '{'. Return index after matching '}'."""
    depth = 0
    while i < len(text):
        c = text[i]
        if c in QUOTES or (c == "r" and i + 1 < len(text) and text[i + 1] in QUOTES):
            i = skip_string(text, i)
            continue
        if c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return i


def first_arg_span(text: str, open_paren: int) -> tuple[int, int] | None:
    """text[open_paren] == '('. Return (start, end) of first argument."""
    i = open_paren + 1
    while i < len(text) and text[i].isspace():
        i += 1
    start = i
    depth = 0
    while i < len(text):
        c = text[i]
        if c in QUOTES or (c == "r" and i + 1 < len(text) and text[i + 1] in QUOTES):
            i = skip_string(text, i)
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            if depth == 0 and c == ")":
                return (start, i)
            depth -= 1
        elif c in ",;" and depth == 0:
            return (start, i)
        i += 1
    return None


def value_span(text: str, colon: int) -> tuple[int, int] | None:
    """text[colon] == ':' of a named arg. Return (start, end) of its value."""
    i = colon + 1
    while i < len(text) and text[i].isspace():
        i += 1
    start = i
    depth = 0
    while i < len(text):
        c = text[i]
        if c in QUOTES or (c == "r" and i + 1 < len(text) and text[i + 1] in QUOTES):
            i = skip_string(text, i)
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            if depth == 0:
                return (start, i)
            depth -= 1
        elif c in ",;" and depth == 0:
            return (start, i)
        i += 1
    return None


@dataclass
class Hole:
    """One interpolation: $name or ${code}."""
    code: str


@dataclass
class Literal:
    """A string literal, with adjacent ones ('a' 'b') joined as Dart joins them."""
    start: int
    end: int
    parts: list[str | Hole] = field(default_factory=list)
    call: str = ""  # function the literal is an argument of ('' = none)


_ESCAPES = {"n": "\n", "t": "\t", "r": "", "b": "", "f": "", "v": ""}
_UNICODE = re.compile(r"\\u(?:\{([0-9A-Fa-f]+)\}|([0-9A-Fa-f]{4}))|\\x([0-9A-Fa-f]{2})")
_NAME = re.compile(r"[A-Za-z_]\w*")
_CALLEE = re.compile(r"[A-Za-z_]\w*$")


def opens_string(text: str, i: int) -> bool:
    """Does a literal start at text[i] (r'…' included)?"""
    if text[i] in QUOTES:
        return True
    return (text[i] == "r" and text[i + 1:i + 2] in QUOTES
            and not (i and (text[i - 1].isalnum() or text[i - 1] in "_$")))


def _skip_blank(text: str, i: int) -> int:
    """Index of the next code character: skips whitespace and comments."""
    while i < len(text):
        if text[i].isspace():
            i += 1
        elif text.startswith("//", i):
            j = text.find("\n", i)
            i = len(text) if j < 0 else j
        elif text.startswith("/*", i):
            j = text.find("*/", i)
            i = len(text) if j < 0 else j + 2
        else:
            break
    return i


def string_parts(lit: str) -> list[str | Hole]:
    """Source of one literal (with quotes) → its text and interpolations, unescaped."""
    raw = lit[0] == "r"
    body = lit[1:] if raw else lit
    q = body[0]
    term = q * 3 if len(body) >= 6 and body.startswith(q * 3) else q
    body = body[len(term):-len(term)]
    if len(term) == 3 and body.startswith("\n"):
        body = body[1:]
    if raw:
        return [body] if body else []
    parts: list[str | Hole] = []
    text: list[str] = []

    def hole(code: str) -> None:
        if text:
            parts.append("".join(text))
            text.clear()
        parts.append(Hole(code))

    i = 0
    while i < len(body):
        c = body[i]
        if c == "\\" and i + 1 < len(body):
            if m := _UNICODE.match(body, i):
                text.append(chr(int(m[1] or m[2] or m[3], 16)))
                i = m.end()
            else:
                text.append(_ESCAPES.get(body[i + 1], body[i + 1]))
                i += 2
        elif c == "$" and body[i + 1:i + 2] == "{":
            end = skip_braces(body, i + 1)
            hole(body[i + 2:end - 1])
            i = end
        elif c == "$" and (m := _NAME.match(body, i + 1)):
            hole(m[0])
            i = m.end()
        else:
            text.append(c)
            i += 1
    if text:
        parts.append("".join(text))
    return parts


def literals(text: str) -> list[Literal]:
    """The literals of [text], not those inside their ${…} (see [branches])."""
    out: list[Literal] = []
    calls: list[str] = []
    i = 0
    while i < len(text):
        i = _skip_blank(text, i)
        if i >= len(text):
            break
        c = text[i]
        if opens_string(text, i):
            lit = Literal(i, i, call=next((n for n in reversed(calls) if n), ""))
            while True:
                lit.end = skip_string(text, i)
                for p in string_parts(text[i:lit.end]):
                    if isinstance(p, str) and lit.parts and isinstance(lit.parts[-1], str):
                        lit.parts[-1] += p
                    else:
                        lit.parts.append(p)
                i = _skip_blank(text, lit.end)
                if i >= len(text) or not opens_string(text, i):
                    break
            out.append(lit)
            i = lit.end
            continue
        if c in "([{":
            m = _CALLEE.search(text[max(0, i - 60):i].rstrip()) if c == "(" else None
            calls.append(m[0] if m else "")
        elif c in ")]}" and calls:
            calls.pop()
        i += 1
    return out


def _operator(code: str, op: str, i: int = 0) -> int:
    """Index of a top-level '?', '??' or the ':' closing a conditional; -1 when absent."""
    depth = pending = 0
    while i < len(code):
        c = code[i]
        if opens_string(code, i):
            i = skip_string(code, i)
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif depth == 0 and c == "?":
            two = code[i:i + 2]
            if two == "??":
                if op == "??":
                    return i
                i += 2
                continue
            if two not in ("?.", "?["):
                if op == "?":
                    return i
                pending += 1
        elif depth == 0 and c == ":" and op == ":":
            if pending == 0:
                return i
            pending -= 1
        i += 1
    return -1


def branches(code: str) -> list[tuple[bool, str]]:
    """What an expression can evaluate to: (is it a string literal, its source) per branch.

    `n > 0 ? ' · $n lỗi' : ''` → both literals; `name ?? 'Khách lẻ'` → a value, a literal.
    """
    code = code.strip()
    while code.startswith("(") and skip_parens(code, 0) == len(code):
        code = code[1:-1].strip()
    q = _operator(code, "?")
    if q >= 0 and (c := _operator(code, ":", q + 1)) >= 0:
        return branches(code[q + 1:c]) + branches(code[c + 1:])
    q = _operator(code, "??")
    if q >= 0:
        return branches(code[:q]) + branches(code[q + 2:])
    i = 0
    while i < len(code) and opens_string(code, i):
        i = _skip_blank(code, skip_string(code, i))
    return [(bool(code) and i >= len(code), code)]


def skip_parens(text: str, i: int) -> int:
    """text[i] opens a bracket. Return index after the matching one."""
    depth = 0
    while i < len(text):
        if opens_string(text, i):
            i = skip_string(text, i)
            continue
        if text[i] in "([{":
            depth += 1
        elif text[i] in ")]}":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return i
