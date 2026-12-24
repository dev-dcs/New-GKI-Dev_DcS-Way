#!/usr/bin/env python3
"""Apply the kernel hardening set to a GKI defconfig and check that it survived the build.

The set lives in kernel-patches/hardening: hardening.config holds Kconfig lines,
hardening.cmdline holds boot parameters that go into the built-in command line
(CONFIG_CMDLINE, which GKI extends with what the bootloader passes).

usage:
  hardening_config.py apply  --kernel <tree> --manifest <json> [--defconfig <file>] [--optin <section>]...
  hardening_config.py verify --config <built .config> --manifest <json> [--report <file>]

apply   writes what this tree supports into the defconfig and records it in the manifest;
        a symbol with no Kconfig entry, or a parameter the tree has no handler for, is skipped
verify  exits 1 when something the manifest lists is missing from the built .config
"""
import argparse
import glob
import json
import os
import re
import sys
from pathlib import Path

SOURCE_DIR = Path(__file__).resolve().parents[1] / "kernel-patches" / "hardening"
DEFCONFIG = "arch/arm64/configs/gki_defconfig"
COMMAND_LINE_ROOM = 1024
SET_LINE = re.compile(r"^(CONFIG_[A-Za-z0-9_]+)=(.+)$")
UNSET_LINE = re.compile(r"^# (CONFIG_[A-Za-z0-9_]+) is not set$")
KCONFIG_ENTRY = re.compile(r"^\s*(?:menu)?config\s+([A-Za-z0-9_]+)\s*$")
CMDLINE_LINE = re.compile(r'^CONFIG_CMDLINE="(.*)"$')
SKIP_DIRS = {".git", "out", "bazel-bin", "bazel-out", "prebuilts", "Documentation"}


def read_symbols(path):
    wanted = []
    for raw in Path(path).read_text().splitlines():
        line = raw.strip()
        m = SET_LINE.match(line)
        if m:
            wanted.append((m.group(1), m.group(2)))
            continue
        m = UNSET_LINE.match(line)
        if m:
            wanted.append((m.group(1), "n"))
    return wanted


def read_parameters(path, sections):
    wanted, seen, current = [], set(), None
    for raw in Path(path).read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            current = line[1:-1].strip()
            seen.add(current)
            continue
        if current not in sections:
            continue
        fields = [part.strip() for part in line.split("|")]
        token, probe, needs = fields[0], fields[1] if len(fields) > 1 else "", fields[2] if len(fields) > 2 else ""
        if not re.fullmatch(r"[A-Za-z0-9_.]+(=[A-Za-z0-9_.,-]+)?", token):
            sys.exit(f"hardening.cmdline: '{token}' is not a plain boot parameter")
        pattern, _, needle = probe.partition(":")
        if not pattern or not needle:
            sys.exit(f"hardening.cmdline: '{token}' needs a probe written as <glob>:<text>")
        if needs and not re.fullmatch(r"CONFIG_[A-Za-z0-9_]+", needs):
            sys.exit(f"hardening.cmdline: '{needs}' after '{token}' is not a CONFIG_ name")
        wanted.append({"token": token, "glob": pattern.strip(), "text": needle.strip(), "needs": needs})
    unknown = sorted(set(sections) - seen)
    if unknown:
        sys.exit(f"hardening.cmdline has no section named: {', '.join(unknown)}")
    return wanted


def kconfig_symbols(tree):
    found = set()
    for root, dirs, files in os.walk(tree):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for name in files:
            if not name.startswith("Kconfig"):
                continue
            try:
                text = Path(root, name).read_text(errors="replace")
            except OSError:
                continue
            for line in text.splitlines():
                m = KCONFIG_ENTRY.match(line)
                if m:
                    found.add("CONFIG_" + m.group(1))
    return found


def tree_handles(tree, pattern, needle):
    for candidate in sorted(glob.glob(str(Path(tree) / pattern))):
        try:
            if needle in Path(candidate).read_text(errors="replace"):
                return True
        except OSError:
            continue
    return False


def config_line(symbol, value):
    return f"# {symbol} is not set" if value == "n" else f"{symbol}={value}"


def set_symbol(lines, symbol, value):
    kept = [l for l in lines if not l.startswith(symbol + "=") and l != f"# {symbol} is not set"]
    kept.append(config_line(symbol, value))
    return kept


def key_of(token):
    return token.split("=", 1)[0]


def extend_command_line(lines, tokens):
    index = next((i for i, l in enumerate(lines) if CMDLINE_LINE.match(l)), None)
    if index is None or "CONFIG_CMDLINE_EXTEND=y" not in lines:
        return lines, None
    current = CMDLINE_LINE.match(lines[index]).group(1).split()
    keys = {key_of(t) for t in tokens}
    merged = [t for t in current if key_of(t) not in keys] + list(tokens)
    value = " ".join(merged)
    if len(value) > COMMAND_LINE_ROOM:
        sys.exit(f"the built-in command line would be {len(value)} bytes, over the {COMMAND_LINE_ROOM} this script allows")
    lines = list(lines)
    lines[index] = f'CONFIG_CMDLINE="{value}"'
    return lines, value


def apply(args):
    tree = Path(args.kernel)
    defconfig = Path(args.defconfig) if args.defconfig else tree / DEFCONFIG
    source = Path(args.source_dir)
    lines = defconfig.read_text().splitlines()
    known = kconfig_symbols(tree)
    manifest = {"symbols": {}, "skipped_symbols": [], "parameters": [], "parameter_needs": {},
                "skipped_parameters": [], "optin": sorted(args.optin)}

    for symbol, value in read_symbols(source / "hardening.config"):
        if symbol not in known:
            manifest["skipped_symbols"].append(symbol)
            print(f"[i] {symbol} skipped: this tree has no such Kconfig entry")
            continue
        lines = set_symbol(lines, symbol, value)
        manifest["symbols"][symbol] = value
        print(f"[+] {config_line(symbol, value)}")

    supported = []
    for item in read_parameters(source / "hardening.cmdline", {"hardening", *args.optin}):
        if tree_handles(tree, item["glob"], item["text"]):
            supported.append(item)
        else:
            manifest["skipped_parameters"].append(item["token"])
            print(f"[i] {item['token']} skipped: this tree has no handler for it ({item['glob']})")
    if supported:
        tokens = [item["token"] for item in supported]
        lines, value = extend_command_line(lines, tokens)
        if value is None:
            manifest["skipped_parameters"].extend(tokens)
            print("[i] boot parameters skipped: this defconfig has no CONFIG_CMDLINE with CONFIG_CMDLINE_EXTEND=y")
        else:
            manifest["parameters"] = tokens
            manifest["parameter_needs"] = {item["token"]: item["needs"] for item in supported if item["needs"]}
            print(f"[+] built-in command line gains: {' '.join(tokens)}")

    defconfig.write_text("\n".join(lines) + "\n")
    Path(args.manifest).write_text(json.dumps(manifest, indent=1) + "\n")
    return 0


def read_built_config(path):
    values = {}
    for raw in Path(path).read_text(errors="replace").splitlines():
        m = SET_LINE.match(raw)
        if m:
            values[m.group(1)] = m.group(2)
            continue
        m = UNSET_LINE.match(raw)
        if m:
            values[m.group(1)] = "n"
    return values


def verify(args):
    manifest = json.loads(Path(args.manifest).read_text())
    built = read_built_config(args.config)
    missing = []
    for symbol, value in manifest["symbols"].items():
        got = built.get(symbol, "n")
        if got != value:
            missing.append(f"{config_line(symbol, value)} (the build has {config_line(symbol, got)})")
    command_line = built.get("CONFIG_CMDLINE", '""').strip('"').split()
    for token in manifest["parameters"]:
        needs = manifest.get("parameter_needs", {}).get(token)
        if token not in command_line:
            missing.append(f"boot parameter {token}")
        elif needs and built.get(needs, "n") == "n":
            missing.append(f"boot parameter {token} (it needs {needs}, which the build does not have)")
    for item in missing:
        print(f"::error::hardening was asked for but did not reach the build: {item}")

    held = {s: v for s, v in manifest["symbols"].items() if built.get(s, "n") == v}
    on = [s.replace("CONFIG_", "") for s, v in held.items() if v != "n"]
    off = [s.replace("CONFIG_", "") for s, v in held.items() if v == "n"]
    active = [t for t in manifest["parameters"] if t in command_line]
    skipped = [s.replace("CONFIG_", "") for s in manifest["skipped_symbols"]] + manifest["skipped_parameters"]
    report = [
        "Kernel hardening (config): " + (", ".join(on) or "none") + (f"; disabled: {', '.join(off)}" if off else ""),
        "Kernel hardening (boot parameters): " + (" ".join(active) or "none"),
    ]
    if skipped:
        report.append("Kernel hardening not available on this tree: " + ", ".join(skipped))
    if missing:
        report.append("Kernel hardening MISSING from the build: " + "; ".join(missing))
    text = "\n".join(report) + "\n"
    if args.report:
        Path(args.report).write_text(text)
    sys.stdout.write(text)
    return 1 if missing else 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    a = commands.add_parser("apply")
    a.add_argument("--kernel", required=True)
    a.add_argument("--manifest", required=True)
    a.add_argument("--defconfig")
    a.add_argument("--optin", action="append", default=[])
    a.add_argument("--source-dir", default=str(SOURCE_DIR))
    a.set_defaults(run=apply)
    v = commands.add_parser("verify")
    v.add_argument("--config", required=True)
    v.add_argument("--manifest", required=True)
    v.add_argument("--report")
    v.set_defaults(run=verify)
    args = parser.parse_args(argv)
    return args.run(args)


if __name__ == "__main__":
    sys.exit(main())
