#!/usr/bin/env python3
import glob
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path

SLOTS = 6

name = os.environ.get("ARTIFACT_NAME", "").strip() or "artifact"
patterns = [line.strip() for line in os.environ.get("ARTIFACT_PATHS", "").splitlines() if line.strip()]
when_empty = os.environ.get("IF_NO_FILES_FOUND", "").strip().lower() or "warn"
workspace = Path(os.environ.get("GITHUB_WORKSPACE") or os.getcwd()).resolve()


def hidden(path):
    try:
        parts = path.resolve().relative_to(workspace).parts
    except ValueError:
        parts = (path.name,)
    return any(part.startswith(".") for part in parts)


def files_under(pattern):
    pattern = os.path.expanduser(pattern)
    if not os.path.isabs(pattern):
        pattern = str(workspace / pattern)
    matches = sorted(glob.glob(pattern, recursive=True))
    if not matches and os.path.exists(pattern):
        matches = [pattern]
    for match in matches:
        entry = Path(match)
        if entry.is_dir():
            yield from (item for item in sorted(entry.rglob("*")) if item.is_file())
        elif entry.is_file():
            yield entry


def split_name(base):
    stem, ext = os.path.splitext(base)
    if stem.lower().endswith(".tar"):
        stem, ext = stem[:-4], ".tar" + ext
    return stem, ext


def tokens(text):
    return [token for token in re.split(r"[-_ ]+", text) if token]


def short_label(base):
    if base.startswith(name):
        return base
    stem, ext = split_name(base)
    known = {token.lower() for token in tokens(name)}
    extra = [token for token in tokens(stem) if token.lower() not in known]
    return "-".join([name, *extra]) + ext


def safe(label):
    return re.sub(r'[\\/:*?"<>|\s]+', "_", label)


def labels_for(found):
    labels = [safe(short_label(path.name)) for path in found]
    for index, path in enumerate(found):
        if labels.count(labels[index]) > 1:
            labels[index] = safe(f"{name}-{path.name}")
    seen = {}
    for index, label in enumerate(labels):
        seen[label] = seen.get(label, 0) + 1
        if seen[label] > 1:
            stem, ext = split_name(label)
            labels[index] = f"{stem}-{seen[label]}{ext}"
    return labels


def set_output(key, value):
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        out.write(f"{key}={value}\n")


found = []
for pattern in patterns:
    if pattern.startswith("!"):
        continue
    for path in files_under(pattern):
        if path not in found and not hidden(path):
            found.append(path)

if not found:
    message = f"No files were found for artifact '{name}' with: {' '.join(patterns) or '(no path given)'}"
    if when_empty == "error":
        print(f"::error::{message}")
        sys.exit(1)
    if when_empty != "ignore":
        print(f"::warning::{message}")
    sys.exit(0)

if len(found) > SLOTS or any(pattern.startswith("!") for pattern in patterns):
    print(f"[upload-flat] {name}: {len(found)} files, keeping them together as one zipped artifact")
    set_output("bundle", "true")
    sys.exit(0)

staging = Path(tempfile.mkdtemp(prefix="upload-flat-", dir=os.environ.get("RUNNER_TEMP")))
for slot, (path, label) in enumerate(zip(found, labels_for(found)), start=1):
    staged = staging / label
    try:
        os.link(path, staged)
    except OSError:
        shutil.copy2(path, staged)
    print(f"[upload-flat] {label} <- {path}")
    set_output(f"file{slot}", staged)
