#!/usr/bin/env python3
import base64
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

req_family = os.environ["KERNEL_BUILD_VERSION"]
req_lts = os.environ.get("REQ_LTS", "").strip()
req_kmi = os.environ.get("REQ_KMI", "").strip().lower() or "auto"
req_root = os.environ["ROOT_VARIANT"]
profile = os.environ.get("PROFILE", "pixel")

ROOT_GROUPS = {
    "All": ["FinaSU", "KernelSU-Next", "KernelSU", "SukiSU-Nova", "BakaSU", "KowSU"],
    "All-Experiment": ["RKSU", "xxksu", "HyperSU"],
    "All-APatch": ["FolkPatch", "APatch", "Aster"],
}
APATCH_FAMILY = ("FolkPatch", "APatch", "Aster")
roots = ROOT_GROUPS.get(req_root, [req_root])

DEFAULT_FEATURES = ["susfs", "bbg", "nv", "usb", "hardening", "tracerpid", "prochide", "hide_shell_su", "net",
                    "ntsync", "bpf", "droidspaces", "perf", "mosey", "nlmon", "kpm", "cache"]
OPTIONAL_FEATURES = ["cgroup", "bootspoof", "rekernel", "integrity", "mismatch", "prepatch", "hardened_cmdline"]

def parse_features(text):
    picked = []
    for raw in text.replace(" ", "").lower().split(","):
        if not raw:
            continue
        drop = raw.startswith("-")
        token = raw.lstrip("-+")
        names = DEFAULT_FEATURES if token == "default" else [token]
        for name in names:
            if name not in DEFAULT_FEATURES + OPTIONAL_FEATURES:
                print(f"::error::features: '{name}' is not a feature. Use 'default' and/or any of: "
                      f"{', '.join(DEFAULT_FEATURES + OPTIONAL_FEATURES)} (prefix one with - to drop it)")
                sys.exit(1)
            if drop and name in picked:
                picked.remove(name)
            elif not drop and name not in picked:
                picked.append(name)
    return picked

features = parse_features(os.environ.get("FEATURES_INPUT", "") or "default")
if profile == "xiaomi":
    for pixel_only in ("nv", "mosey"):
        if pixel_only in features:
            features.remove(pixel_only)
            print(f"::notice::{pixel_only} is Pixel-only and was left out for the xiaomi profile")

def features_for(root, family):
    mine = list(features)
    if root == "NoRoot" and "susfs" in mine:
        mine.remove("susfs")
        print("::notice::NoRoot has no driver to run susfs, so susfs was left out of that build")
    if root not in APATCH_FAMILY and "prepatch" in mine:
        mine.remove("prepatch")
    if family == "android14-6.1" and "hide_shell_su" in mine:
        mine.remove("hide_shell_su")
        print("::notice::android14-6.1 uses per-state SELinux; hide_shell_su is unsupported and was left out")
    return "," + ",".join(mine) + ","

def refuse(msg):
    print(f"::error::{msg}")
    sys.exit(1)

kernel_name = os.environ.get("KERNEL_NAME", "")
if not re.fullmatch(r"[A-Za-z0-9._-]*", kernel_name):
    refuse(f"kernel_name '{kernel_name}' may only hold letters, digits and ._-")
susfs_ref = os.environ.get("SUSFS_REF", "")
if not re.fullmatch(r"[A-Za-z0-9._/-]*", susfs_ref):
    refuse(f"susfs_ref '{susfs_ref}' does not look like a commit, tag or branch name")
mosey_mac = os.environ.get("MOSEY_MAC")
if mosey_mac:
    first = int(mosey_mac[:2], 16) if re.fullmatch(r"(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}", mosey_mac) else None
    if first is None or first & 1 or not first & 2:
        refuse(f"mosey_mac_addr '{mosey_mac}' has to be a unicast, locally administered MAC like 6a:b0:5d:c7:27:3d, or empty for a Pixel-based one")

all_families = [
    {"kernel_version": "android14-6.1",  "kver": "6.1",  "susfs_branch": "gki-android14-6.1",  "cache_type": "bazel", "build_tool": "bazel"},
    {"kernel_version": "android15-6.6",  "kver": "6.6",  "susfs_branch": "gki-android15-6.6",  "cache_type": "bazel", "build_tool": "bazel"},
    {"kernel_version": "android16-6.12", "kver": "6.12", "susfs_branch": "gki-android16-6.12", "cache_type": "bazel", "build_tool": "bazel"},
]

selected = all_families if req_family == "all" else [f for f in all_families if f["kernel_version"] == req_family]
if not selected:
    known = ", ".join(f["kernel_version"] for f in all_families)
    print(f"::error::kernel_build_version '{req_family}' is not one of: all, {known}")
    sys.exit(1)

if req_kmi != "auto" and not req_kmi.isdigit():
    print(f"::error::kmi_generation is '{req_kmi}': use 'auto' or the number from `uname -r` (…-android16-6-… is 6)")
    sys.exit(1)

GOOGLE = "https://android.googlesource.com"

def fetch(url):
    for attempt in (1, 2, 3):
        try:
            with urllib.request.urlopen(url, timeout=30) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code == 404 or attempt == 3:
                raise
        except Exception:
            if attempt == 3:
                raise
        time.sleep(2 * attempt)

def gitiles(repo, ref, path):
    return base64.b64decode(fetch(f"{GOOGLE}/{repo}/+/refs/heads/{ref}/{path}?format=TEXT")).decode("utf-8", "replace")

_branches = []
def manifest_branches():
    if not _branches:
        _branches.extend(json.loads(fetch(f"{GOOGLE}/kernel/manifest/+refs/heads?format=JSON").decode().split("\n", 1)[1]))
    return list(_branches)

_seen = {}
def branch_info(manifest_branch):
    if manifest_branch not in _seen:
        try:
            manifest = gitiles("kernel/manifest", manifest_branch, "default.xml")
            proj = re.search(r'<project[^>]*path="common"[^>]*>', manifest)
            rev = re.search(r'revision="([^"]+)"', proj.group(0)) if proj else None
            rev = (rev or re.search(r'<default[^>]*revision="([^"]+)"', manifest)).group(1)
            makefile = gitiles("kernel/common", rev, "Makefile")
            version = ".".join(re.search(rf"^{k} = (\d+)", makefile, re.M).group(1)
                               for k in ("VERSION", "PATCHLEVEL", "SUBLEVEL"))
            kmi = None
            for f in ("build.config.constants", "build.config.common"):
                try:
                    m = re.search(r"^KMI_GENERATION=(\d+)", gitiles("kernel/common", rev, f), re.M)
                except Exception:
                    m = None
                if m:
                    kmi = int(m.group(1))
                    break
            _seen[manifest_branch] = {"manifest": manifest_branch, "branch": rev, "version": version, "kmi": kmi}
        except Exception:
            _seen[manifest_branch] = None
    return _seen[manifest_branch]

def pick_branch(fam, kmi, asked):
    name = fam["kernel_version"]
    lts, dated, want = wanted_gen(fam, kmi)

    def releases(gen):
        seen_one = False
        for b in dated:
            i = branch_info(b)
            if not i or i["kmi"] is None:
                if seen_one:
                    return
                continue
            seen_one = True
            if i["kmi"] < gen:
                return
            if i["kmi"] == gen:
                yield i

    if want is None:
        print(f"::error::{name}: could not read Google's branches to work out the KMI generation. "
              f"Nothing built - run it again.")
        sys.exit(1)

    if lts and lts["kmi"] == want:
        ref = next(releases(want), None)
        return dict(lts, ref=ref["branch"] if ref else "", ref_exact="false")

    src = None
    if asked:
        src = next((i for i in releases(want) if i["version"] == asked), None)
    src = src or next(releases(want), None)
    if src:
        print(f"[i] {name}: -lts is on KMI generation {lts['kmi'] if lts else '?'}, "
              f"building {src['branch']} ({src['version']}) which is on {want}")
        return dict(src, ref=src["branch"], ref_exact="true")

    have = sorted({i["kmi"] for i in map(branch_info, dated[:6]) if i and i["kmi"]} | ({lts["kmi"]} if lts else set()))
    msg = f"{name}: no branch on KMI generation {want} (Google has {', '.join(map(str, have)) or 'none readable'})."
    if len(selected) == 1 or not kmi.isdigit():
        print(f"::error::{msg}")
        sys.exit(1)
    print(f"::warning::{msg} Using 'auto' for this family.")
    return None

def requested(fam):
    if req_lts.isdigit():
        return f'{fam["kver"]}.{int(req_lts)}'
    if re.fullmatch(re.escape(fam["kver"]) + r"\.\d+", req_lts):
        return f'{fam["kver"]}.{int(req_lts.rsplit(".", 1)[1])}'
    return None

req_all = req_lts.upper() == "ALL"

def wanted_gen(fam, kmi=None):
    name = fam["kernel_version"]
    lts = branch_info(f"common-{name}-lts")
    try:
        dated = sorted((b for b in manifest_branches()
                        if re.fullmatch(rf"common-{re.escape(name)}-\d{{4}}-\d{{2}}", b)), reverse=True)
    except Exception as e:
        print(f"::warning::could not list Google's release branches ({e})")
        dated = []
    kmi = req_kmi if kmi is None else kmi
    if kmi.isdigit():
        gen = int(kmi)
    else:
        gen = next((i["kmi"] for i in map(branch_info, dated) if i and i["kmi"]), None)
        if gen is None and lts:
            gen = lts["kmi"]
    return lts, dated, gen

def list_sources(fam):
    lts, dated, gen = wanted_gen(fam)
    on_gen, seen_gen = [], False
    for b in dated:
        i = branch_info(b)
        if not i or i["kmi"] is None:
            if seen_gen:
                break
            continue
        if i["kmi"] < gen:
            break
        if i["kmi"] == gen:
            seen_gen = True
            on_gen.append(i)
    out, seen = [], set()
    if lts and lts["kmi"] == gen:
        out.append(dict(lts, ref=on_gen[0]["branch"] if on_gen else "", ref_exact="false"))
        seen.add(lts["version"])
    for i in on_gen:
        if i["version"] in seen:
            continue
        out.append(dict(i, ref=i["branch"], ref_exact="true"))
        seen.add(i["version"])
    return out, gen

if not req_all and req_lts and req_lts.upper() != "LTS" and not any(requested(f) for f in selected):
    print(f"::warning::gki_lts_version '{req_lts}' is not a sublevel of the selected family; building the branch tip instead")

include = []
for fam in selected:
    if req_all:
        srcs, gen = list_sources(fam)
        if not srcs:
            print(f"::error::{fam['kernel_version']}: found no branch on KMI generation {gen} to build. Nothing built - run it again.")
            sys.exit(1)
        built = []
        for src in srcs:
            entry = dict(fam)
            entry["manifest_branch"] = src["manifest"]
            entry["gki_branch"] = src["branch"]
            entry["kmi_generation"] = str(src["kmi"] or "")
            entry["kmi_ref_branch"] = src["ref"]
            entry["kmi_ref_exact"] = src["ref_exact"]
            entry["lts_version"] = src["version"] or f'{fam["kver"]}-LTS'
            entry["follow_tip"] = "true" if src["ref_exact"] == "false" else "false"
            for r in roots:
                e = dict(entry)
                e["root_variant"] = r
                e["features"] = features_for(r, fam["kernel_version"])
                include.append(e)
            built.append(src["version"] or "tip")
        print(f"[i] {fam['kernel_version']}: building all {len(srcs)} sublevel(s) on KMI {gen}: {', '.join(built)}")
        continue
    entry = dict(fam)
    want = requested(fam)
    src = pick_branch(fam, req_kmi, want) or pick_branch(fam, "auto", want)
    entry["manifest_branch"] = src["manifest"]
    entry["gki_branch"] = src["branch"]
    entry["kmi_generation"] = str(src["kmi"] or "")
    entry["kmi_ref_branch"] = src["ref"]
    entry["kmi_ref_exact"] = src["ref_exact"]
    tip = src["version"]
    if want == tip:
        want = None
    if want and tip and int(want.rsplit(".", 1)[1]) > int(tip.rsplit(".", 1)[1]):
        msg = f"{want} does not exist on {src['branch']}, which is at {tip}."
        if len(selected) == 1:
            print(f"::error::{msg} Use 'LTS' or a sublevel up to {tip.rsplit('.', 1)[1]}.")
            sys.exit(1)
        print(f"::warning::{msg} Building {tip} for this family.")
        want = None
    if want:
        entry["lts_version"] = want
        entry["follow_tip"] = "false"
    else:
        entry["lts_version"] = tip or f'{fam["kver"]}-LTS'
        entry["follow_tip"] = "true"
    for r in roots:
        e = dict(entry)
        e["root_variant"] = r
        e["features"] = features_for(r, fam["kernel_version"])
        include.append(e)

if not include:
    print("::error::nothing to build: the selection produced an empty matrix")
    sys.exit(1)

if len(include) > 256:
    print(f"::error::this selection makes {len(include)} jobs and GitHub caps a matrix at 256. Narrow it: one family, 'LTS' or a single sublevel, or fewer root variants.")
    sys.exit(1)

matrix_json = json.dumps({"include": include})
print("Generated matrix:", matrix_json)
with open(os.environ["GITHUB_OUTPUT"], "a") as out:
    out.write(f"matrix={matrix_json}\n")
    out.write(f"features=,{','.join(features)},\n")
