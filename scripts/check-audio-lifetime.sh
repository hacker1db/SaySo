#!/bin/bash
# Static guard for issue #52 in Sources/main.swift (which unit tests do not compile):
# 1. Every AVAudioEngineConfigurationChange observer must run on queue: nil, convert note.object directly to ObjectIdentifier,
#    and never bind an AVAudioEngine variable or capture the Notification in an async block.
# 2. Every `<*Engine>.stop()` outside WarmAudioPool.swift must have a matching `retire(<*Engine>)` in its enclosing function or closure.
set -euo pipefail
cd "$(dirname "$0")/.."

python3 - <<'PY'
import glob
import re
import sys


def strip_comments_and_strings(src: str) -> str:
    """Replace comments and string literal bodies with spaces, preserving newlines and braces."""
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        nxt = src[i + 1] if i + 1 < n else ""
        if c == "/" and nxt == "/":
            while i < n and src[i] != "\n":
                out.append(" ")
                i += 1
        elif c == "/" and nxt == "*":
            depth = 1
            out.extend("  ")
            i += 2
            while i < n and depth > 0:
                if src[i : i + 2] == "/*":
                    depth += 1
                    out.extend("  ")
                    i += 2
                elif src[i : i + 2] == "*/":
                    depth -= 1
                    out.extend("  ")
                    i += 2
                else:
                    out.append("\n" if src[i] == "\n" else " ")
                    i += 1
        elif c == '"':
            if src[i : i + 3] == '"""':
                out.extend('"""')
                i += 3
                while i < n and src[i : i + 3] != '"""':
                    out.append("\n" if src[i] == "\n" else " ")
                    i += 1
                if i < n:
                    out.extend('"""')
                    i += 3
            else:
                out.append('"')
                i += 1
                while i < n and src[i] != '"':
                    if src[i] == "\\" and i + 1 < n:
                        out.extend("  ")
                        i += 2
                    else:
                        out.append("\n" if src[i] == "\n" else " ")
                        i += 1
                if i < n:
                    out.append('"')
                    i += 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


def find_balanced(text: str, start: int, open_ch: str, close_ch: str) -> int:
    depth = 0
    for idx in range(start, len(text)):
        if text[idx] == open_ch:
            depth += 1
        elif text[idx] == close_ch:
            depth -= 1
            if depth == 0:
                return idx
    return -1


def line_no(text: str, pos: int) -> int:
    return text.count("\n", 0, pos) + 1


errors = []
observer_count = 0

for path in sorted(glob.glob("Sources/*.swift")):
    raw = open(path, encoding="utf-8").read()
    clean = strip_comments_and_strings(raw)

    # 1. Check every AVAudioEngineConfigurationChange observer.
    for m in re.finditer(r"addObserver\s*\(", clean):
        arg_open = m.end() - 1
        arg_close = find_balanced(clean, arg_open, "(", ")")
        if arg_close < 0:
            continue
        args = clean[arg_open : arg_close + 1]
        if "AVAudioEngineConfigurationChange" not in args:
            continue
        observer_count += 1
        ln = line_no(clean, m.start())

        if not re.search(r"\bqueue\s*:\s*nil\b", args):
            errors.append(f"{path}:{ln}: AVAudioEngineConfigurationChange observer must use queue: nil so NotificationCenter does not retain the dying engine across threads")

        rest = clean[arg_close + 1 :]
        ws = re.match(r"\s*", rest).end()
        brace_open = arg_close + 1 + ws
        if brace_open >= len(clean) or clean[brace_open] != "{":
            errors.append(f"{path}:{ln}: AVAudioEngineConfigurationChange observer must use an inline trailing closure that extracts ObjectIdentifier immediately")
            continue
        brace_close = find_balanced(clean, brace_open, "{", "}")
        if brace_close < 0:
            errors.append(f"{path}:{ln}: unclosed observer closure")
            continue

        body = clean[brace_open + 1 : brace_close]
        # Extract closure parameter name if present (e.g. `[weak self] note in`).
        header_match = re.match(r"\s*(?:\[[^\]]*\]\s*)?(?:\(\s*)?([A-Za-z_]\w*)?\s*(?:\)\s*)?in\b", body)
        note_param = header_match.group(1) if header_match and header_match.group(1) else None
        body_after_in = body[header_match.end() :] if header_match else body

        if "ObjectIdentifier(" not in body_after_in:
            errors.append(f"{path}:{ln}: AVAudioEngineConfigurationChange observer must convert note.object to ObjectIdentifier")

        if "===" in body_after_in or "!==" in body_after_in:
            errors.append(f"{path}:{ln}: AVAudioEngineConfigurationChange observer must compare ObjectIdentifier, not engine references (===)")

        # Reject binding note.object as an AVAudioEngine variable outside an immediate ObjectIdentifier conversion.
        for stmt in re.split(r"[;\n]", body_after_in):
            if re.search(r"\bas[?!]?\s+AVAudioEngine\b", stmt) and "ObjectIdentifier(" not in stmt:
                errors.append(f"{path}:{ln}: AVAudioEngineConfigurationChange observer must not bind AVAudioEngine without immediately converting to ObjectIdentifier")

        # Scan nested closures inside the observer body: reject capturing note/note.object or AVAudioEngine.
        idx = 0
        while idx < len(body_after_in):
            if body_after_in[idx] == "{":
                end = find_balanced(body_after_in, idx, "{", "}")
                if end < 0:
                    break
                nested = body_after_in[idx + 1 : end]
                # Allow the synchronous `.map({ ObjectIdentifier($0) })` / `.map { ObjectIdentifier($0) }` transform.
                prefix = body_after_in[:idx].rstrip()
                is_id_map = (
                    (prefix.endswith(".map(") or prefix.endswith(".map"))
                    and re.fullmatch(r"\s*ObjectIdentifier\(\s*\$0\s*\)\s*", nested) is not None
                )
                if not is_id_map:
                    if note_param and re.search(rf"\b{re.escape(note_param)}\b", nested):
                        errors.append(f"{path}:{ln}: AVAudioEngineConfigurationChange observer must not capture '{note_param}' inside a nested closure")
                    if ".object" in nested or "AVAudioEngine" in nested:
                        errors.append(f"{path}:{ln}: AVAudioEngineConfigurationChange observer must not reference note.object or AVAudioEngine inside a nested closure")
                idx = end + 1
            else:
                idx += 1

    # Also ensure handleConfigurationChange does not take AVAudioEngine directly.
    for m in re.finditer(r"\bfunc\s+handleConfigurationChange\s*\(([^)]*)\)", clean):
        if "AVAudioEngine" in m.group(1):
            ln = line_no(clean, m.start())
            errors.append(f"{path}:{ln}: handleConfigurationChange must take ObjectIdentifier, not AVAudioEngine")

    # 2. Check every `<*Engine>.stop()` outside WarmAudioPool.swift has a matching retire call in its enclosing function/closure.
    if path == "Sources/WarmAudioPool.swift":
        continue

    # Build a list of all `{ ... }` spans with their header context.
    stack = []
    blocks = []
    for idx, ch in enumerate(clean):
        if ch == "{":
            stack.append(idx)
        elif ch == "}" and stack:
            open_idx = stack.pop()
            blocks.append((open_idx, idx))

    for m in re.finditer(r"\b([A-Za-z_]\w*[Ee]ngine)\.stop\s*\(\s*\)", clean):
        var = m.group(1)
        pos = m.start()
        ln = line_no(clean, pos)
        enclosing = [b for b in blocks if b[0] < pos < b[1]]
        enclosing.sort(key=lambda b: b[1] - b[0])
        # Walk outward up to the enclosing `func` body (never into the enclosing class/struct).
        found_retire = False
        for open_idx, close_idx in enclosing:
            header = clean[max(0, open_idx - 200) : open_idx]
            if re.search(r"\b(class|struct|enum|extension)\b[^{};]*$", header):
                break
            scope_text = clean[open_idx : close_idx + 1]
            if re.search(rf"\.retire\(\s*{re.escape(var)}\s*\)", scope_text):
                found_retire = True
                break
            if re.search(r"\bfunc\b[^{};]*$", header):
                break
        if not found_retire:
            errors.append(f"{path}:{ln}: '{var}.stop()' has no matching retire({var}) in its enclosing function or closure")

if observer_count == 0:
    errors.append("Sources/*.swift: expected at least one AVAudioEngineConfigurationChange observer, found none")

if errors:
    for err in errors:
        print(f"FAIL: {err}", file=sys.stderr)
    sys.exit(1)

print(f"Audio lifetime check: {observer_count} configuration-change observer(s) use queue: nil + ObjectIdentifier only; all stopped engines retire")
PY
