#!/usr/bin/env python3
"""Fit a SUSFS kernel patch to an older GKI tree.

Older android14-6.1 / android15-6.6 bases lack some vendor-hook includes
(`#include <trace/hooks/...>`) that SUSFS uses only as hunk context. This drops
those context lines from hunks whose target file does not have them, fixes the
hunk headers, and writes the result. Nothing the patch adds or removes changes.

usage: susfs_compat.py <patch> <kernel tree> <output patch>
exit 0 when a fitted patch was written, 1 when there was nothing to drop.
"""
import re
import sys
from pathlib import Path

HEADER = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(.*)$")
DROPPABLE = re.compile(r"^#include <trace/hooks/[\w/.-]+>$")


def fit(patch_text, tree):
    out, dropped = [], []
    lines = patch_text.splitlines(keepends=True)
    target = None
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.startswith("+++ "):
            name = line[4:].strip().split("\t")[0]
            target = tree / name[2:] if name.startswith("b/") else None
        m = HEADER.match(line.rstrip("\n"))
        if not m:
            out.append(line)
            i += 1
            continue
        old_start, old_len = int(m.group(1)), int(m.group(2) or 1)
        new_start, new_len = int(m.group(3)), int(m.group(4) or 1)
        body = []
        i += 1
        left_old, left_new = old_len, new_len
        while i < len(lines) and (left_old > 0 or left_new > 0):
            tag = " " if lines[i] in ("\n", "\r\n") else lines[i][:1]
            if tag == " ":
                left_old -= 1
                left_new -= 1
            elif tag == "-":
                left_old -= 1
            elif tag == "+":
                left_new -= 1
            elif tag != "\\":
                break
            body.append(lines[i])
            i += 1
        while i < len(lines) and lines[i].startswith("\\"):
            body.append(lines[i])
            i += 1
        text = target.read_text(errors="replace") if target and target.is_file() else None
        kept = []
        for b in body:
            content = b[1:].rstrip("\r\n")
            if b[:1] == " " and text is not None and DROPPABLE.match(content) and content not in text.splitlines():
                old_len -= 1
                new_len -= 1
                dropped.append(f"{target.relative_to(tree)}: {content}")
                continue
            kept.append(b)
        out.append(f"@@ -{old_start},{old_len} +{new_start},{new_len} @@{m.group(5)}\n")
        out.extend(kept)
    return "".join(out), dropped


def main(argv):
    if len(argv) != 4:
        print(__doc__.strip().splitlines()[-2], file=sys.stderr)
        return 2
    patch, tree, dest = Path(argv[1]), Path(argv[2]), Path(argv[3])
    fitted, dropped = fit(patch.read_text(errors="replace"), tree)
    if not dropped:
        return 1
    dest.write_text(fitted)
    for d in dropped:
        print(f"dropped context {d}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
