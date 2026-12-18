#!/usr/bin/env python3
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import zipfile
from pathlib import Path

REPO = os.environ["GITHUB_REPOSITORY"]
OWN_PATH = os.environ.get("GITHUB_WORKFLOW_REF", "").split("@")[0].split("/", 2)[-1]
WORK = Path(os.environ.get("RUNNER_TEMP") or "/tmp") / "release-builds"
ZIP_BASED = (".zip", ".apk", ".apks", ".jar")
CHECKSUMS = "SHA256SUMS.txt"
ASSET_LIMIT = 1000
NOTES_LIMIT = 120000
RUNS_TO_SCAN = 30


def flag(key):
    return os.environ.get(key, "").strip().lower() == "true"


def stop(message):
    print(f"::error::{message}")
    sys.exit(1)


GH_TIMEOUT = 600


def gh(*args, check=True):
    try:
        done = subprocess.run(["gh", *args], capture_output=True, text=True, timeout=GH_TIMEOUT)
    except subprocess.TimeoutExpired:
        if check:
            stop(f"gh {' '.join(args[:4])}: no answer after {GH_TIMEOUT}s")
        return subprocess.CompletedProcess(["gh", *args], 124, "", "timeout")
    if check and done.returncode != 0:
        stop(f"gh {' '.join(args[:4])}: {done.stderr.strip()[:400] or 'failed'}")
    return done


def api(path, every_page=False):
    args = ["api", "--paginate", path] if every_page else ["api", path]
    text, decoder, position, pages = gh(*args).stdout, json.JSONDecoder(), 0, []
    while True:
        while position < len(text) and text[position].isspace():
            position += 1
        if position >= len(text):
            return pages
        page, position = decoder.raw_decode(text, position)
        pages.append(page)


def clean(text):
    cleaned = re.sub(r"[^A-Za-z0-9._+-]+", "_", text).strip("_")
    return "file" if cleaned in ("", ".", "..") else cleaned


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as source:
        for block in iter(lambda: source.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def readable(size):
    for unit in ("B", "KB", "MB", "GB"):
        if size < 1024 or unit == "GB":
            return f"{size:.0f} {unit}" if unit == "B" else f"{size:.1f} {unit}"
        size /= 1024


def build_workflows():
    wanted = os.environ.get("WORKFLOWS", "").strip() or "all"
    listed = [w for page in api(f"repos/{REPO}/actions/workflows?per_page=100", True) for w in page["workflows"]]
    listed = [w for w in listed if w["path"].startswith(".github/workflows/") and w["path"] != OWN_PATH]
    if wanted.lower() == "all":
        if not flag("INCLUDE_TESTS"):
            listed = [w for w in listed if not Path(w["path"]).name.startswith("test-")]
        return sorted(listed, key=lambda w: w["path"])
    names = {re.sub(r"\.ya?ml$", "", name.strip()) for name in wanted.split(",") if name.strip()}
    by_stem = {Path(w["path"]).stem: w for w in listed}
    unknown = sorted(names - set(by_stem))
    if unknown:
        stop(f"no such workflow: {', '.join(unknown)}. Known: {', '.join(sorted(by_stem))}")
    return [by_stem[name] for name in sorted(names)]


def stored_artifacts(run_id):
    pages = api(f"repos/{REPO}/actions/runs/{run_id}/artifacts?per_page=100", True)
    return [artifact for page in pages for artifact in page["artifacts"] if not artifact["expired"]]


def usable(run):
    if run["status"] != "completed":
        return False
    if run["conclusion"] == "success":
        return True
    return flag("INCLUDE_FAILED") and run["conclusion"] in ("failure", "cancelled", "timed_out")


def newest_run(workflow):
    pages = api(f"repos/{REPO}/actions/workflows/{workflow['id']}/runs?status=completed&per_page={RUNS_TO_SCAN}")
    listing = pages[0] if pages else {}
    for run in listing.get("workflow_runs", []):
        if usable(run):
            artifacts = stored_artifacts(run["id"])
            if artifacts:
                return run, artifacts
    return None, []


def pick_sources():
    run_id = os.environ.get("RUN_ID", "").strip()
    if run_id:
        if not run_id.isdigit():
            stop(f"run_id must be the number from the run's URL, got '{run_id}'")
        found = gh("api", f"repos/{REPO}/actions/runs/{run_id}", check=False)
        if found.returncode != 0:
            stop(f"run {run_id} was not found in {REPO}")
        run = json.loads(found.stdout)
        artifacts = stored_artifacts(run["id"])
        if not artifacts:
            stop(f"run {run_id} has no artifacts left (none uploaded, or they expired)")
        return [(run, artifacts)], []
    sources, left_out = [], []
    for workflow in build_workflows():
        run, artifacts = newest_run(workflow)
        if run:
            sources.append((run, artifacts))
        else:
            left_out.append(workflow["name"])
    return sources, left_out


def raw_archive_extension(members):
    names = {member.filename.lstrip("./") for member in members if not member.is_dir()}
    if "AndroidManifest.xml" in names:
        return ".apk"
    if "toc.pb" in names:
        return ".apks"
    if "anykernel.sh" in names or "module.prop" in names:
        return ".zip"
    if "META-INF/MANIFEST.MF" in names:
        return ".jar"
    return None


def extract_archive(archive, into):
    root = into.resolve()
    for member in archive.infolist():
        target = (into / member.filename).resolve()
        if target != root and root not in target.parents:
            raise ValueError(f"artifact member escapes its destination: {member.filename}")
        if ((member.external_attr >> 16) & 0o170000) == 0o120000:
            raise ValueError(f"artifact contains an unsupported symlink: {member.filename}")
    archive.extractall(into)


def fetch(run, artifact, into):
    into.mkdir(parents=True)
    payload = WORK / "payload.bin"
    try:
        with open(payload, "wb") as out:
            done = subprocess.run(["gh", "api", f"repos/{REPO}/actions/artifacts/{artifact['id']}/zip"],
                                  stdout=out, stderr=subprocess.PIPE, timeout=GH_TIMEOUT)
        failed = done.returncode != 0
    except subprocess.TimeoutExpired:
        failed = True
    if failed:
        payload.unlink(missing_ok=True)
        again = gh("run", "download", str(run["id"]), "--repo", REPO, "--name", artifact["name"], "--dir", str(into), check=False)
        return again.returncode == 0
    name = clean(artifact["name"])
    if not zipfile.is_zipfile(payload):
        shutil.move(payload, into / name)
        return True
    with zipfile.ZipFile(payload) as archive:
        members = archive.infolist()
        inside = [Path(member.filename).name for member in members if not member.is_dir()]
        extension = raw_archive_extension(members)
        has_archive_suffix = name.lower().endswith(ZIP_BASED)
        wrapped = artifact["name"] in inside or name in inside or (not has_archive_suffix and extension is None)
        if wrapped:
            extract_archive(archive, into)
    if wrapped:
        payload.unlink()
    else:
        output_name = name if has_archive_suffix else name + (extension or ".zip")
        shutil.move(payload, into / output_name)
    return True


def download(sources):
    files, rows, missed = [], [], []
    for run, artifacts in sources:
        stem = Path(run["path"].split("@")[0]).stem
        count = 0
        for index, artifact in enumerate(sorted(artifacts, key=lambda a: a["name"])):
            folder = WORK / "runs" / str(run["id"]) / str(index)
            if not fetch(run, artifact, folder):
                missed.append(f"{artifact['name']} (run {run['run_number']})")
                print(f"::warning::could not download artifact {artifact['name']} from run {run['id']}")
                continue
            for item in sorted(folder.rglob("*")):
                if item.is_file() and not item.is_symlink():
                    files.append({"path": item, "base": clean(item.name), "sha": sha256(item), "size": item.stat().st_size,
                                  "artifact": clean(artifact["name"]), "stem": stem, "number": run["run_number"]})
                    count += 1
        rows.append((run, count))
        print(f"[+] {run['name']} run {run['run_number']}: {count} file(s) from {len(artifacts)} artifact(s)")
    return files, rows, missed


def joined(prefix, base):
    stem, ext = os.path.splitext(base)
    if ext and prefix.lower().endswith(ext.lower()):
        prefix = prefix[:-len(ext)]
    return prefix + ext if prefix.lower().endswith(stem.lower()) else f"{prefix}-{base}"


SCHEMES = (
    lambda f: joined(f["artifact"], f["base"]),
    lambda f: joined(f["stem"], f["base"]),
    lambda f: joined(f"{f['stem']}-{f['artifact']}", f["base"]),
    lambda f: joined(f"{f['stem']}-run{f['number']}-{f['artifact']}", f["base"]),
)


def name_assets(files):
    variants = {}
    for item in files:
        variants.setdefault(item["base"], {}).setdefault(item["sha"], item)
    plain = sorted(base for base in variants if len(variants[base]) == 1 and base != CHECKSUMS)
    taken = {CHECKSUMS, *plain}
    assets = [(base, next(iter(variants[base].values()))) for base in plain]
    for base in sorted(set(variants) - set(plain)):
        group = list(variants[base].values())
        names = None
        for scheme in SCHEMES:
            candidate = [scheme(item) for item in group]
            if len(set(candidate)) == len(candidate) and not taken & set(candidate):
                names = candidate
                break
        if names is None:
            names = [f"{index}-{SCHEMES[-1](item)}" for index, item in enumerate(group, start=1)]
        taken.update(names)
        assets.extend(zip(names, group))
    return sorted(assets, key=lambda pair: pair[0])


def notes_for(rows, left_out, missed, assets):
    lines = [f"**Builds gathered {time.strftime('%Y-%m-%d %H:%M', time.gmtime())} UTC**", "",
             "| Workflow | Run | Result | Commit | Started | Files |", "| --- | --- | --- | --- | --- | --- |"]
    for run, count in rows:
        lines.append(f"| {run['name']} | [run {run['run_number']}]({run['html_url']}) | {run['conclusion']} "
                     f"| `{run['head_sha'][:7]}` | {run['created_at'][:10]} | {count} |")
    lines.append("")
    if left_out:
        lines += [f"Left out, no finished run with artifacts still stored: {', '.join(left_out)}", ""]
    if missed:
        lines += [f"Could not be downloaded: {', '.join(missed)}", ""]
    total = sum(item["size"] for _, item in assets)
    lines += [f"{len(assets)} files, {readable(total)}. Checksums are in `{CHECKSUMS}`.", "", "@Dev_DcS"]
    return "\n".join(lines)


def checksum_lines(tag, exists, assets):
    sums = {}
    if exists:
        old = WORK / "old"
        gh("release", "download", tag, "--repo", REPO, "--pattern", CHECKSUMS, "--dir", str(old), "--clobber", check=False)
        if (old / CHECKSUMS).is_file():
            for line in (old / CHECKSUMS).read_text().splitlines():
                digest, _, name = line.partition("  ")
                if name:
                    sums[name] = digest
    sums.update({name: item["sha"] for name, item in assets})
    return "".join(f"{sums[name]}  {name}\n" for name in sorted(sums))


def publish(tag, section, assets):
    seen = gh("release", "view", tag, "--repo", REPO, "--json", "body,assets,url", check=False)
    existing = json.loads(seen.stdout) if seen.returncode == 0 else None
    already = {asset["name"] for asset in existing["assets"]} if existing else set()
    if len(already | {name for name, _ in assets} | {CHECKSUMS}) > ASSET_LIMIT:
        stop(f"release {tag} would hold more than {ASSET_LIMIT} files; use a new tag")

    staged = WORK / "assets"
    staged.mkdir()
    for name, item in assets:
        shutil.move(item["path"], staged / name)
    (staged / CHECKSUMS).write_text(checksum_lines(tag, existing is not None, assets))
    notes = WORK / "notes.md"

    if existing:
        merged = f"{existing['body'].rstrip()}\n\n{section}" if existing["body"].strip() else section
        notes.write_text(merged if len(merged) <= NOTES_LIMIT else section)
        gh("release", "edit", tag, "--repo", REPO, "--notes-file", str(notes))
        print(f"[+] adding to the existing release {tag}")
    else:
        notes.write_text(section)
        title = tag if os.environ.get("TAG", "").strip() else f"Builds {time.strftime('%Y-%m-%d %H:%M', time.gmtime())} UTC"
        create = ["release", "create", tag, "--repo", REPO, "--title", title, "--notes-file", str(notes),
                  "--target", os.environ["GITHUB_SHA"]]
        create += ["--draft"] if flag("DRAFT") else []
        create += ["--prerelease"] if flag("PRERELEASE") else []
        gh(*create)
        print(f"[+] created release {tag}")

    upload = sorted(str(path) for path in staged.iterdir())
    for start in range(0, len(upload), 10):
        gh("release", "upload", tag, *upload[start:start + 10], "--repo", REPO, "--clobber")
    return json.loads(gh("release", "view", tag, "--repo", REPO, "--json", "url").stdout)["url"]


def main():
    tag = os.environ.get("TAG", "").strip() or time.strftime("builds-%Y%m%d-%H%M", time.gmtime())
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,99}", tag):
        stop(f"'{tag}' is not usable as a release tag (letters, digits, dot, dash, underscore)")
    shutil.rmtree(WORK, ignore_errors=True)
    WORK.mkdir(parents=True)

    sources, left_out = pick_sources()
    if not sources:
        stop("nothing to publish: no finished run with stored artifacts was found"
             + (f" (looked at: {', '.join(left_out)})" if left_out else ""))
    files, rows, missed = download(sources)
    assets = name_assets(files)
    if not assets:
        stop("nothing to publish: the artifacts held no files")

    section = notes_for(rows, left_out, missed, assets)
    url = publish(tag, section, assets)
    for name, item in assets:
        print(f"    {name}  {readable(item['size'])}")
    print(f"[+] {len(assets)} file(s) published: {url}")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a") as out:
            out.write(f"{section}\n\nRelease: {url}\n")


if __name__ == "__main__":
    main()
