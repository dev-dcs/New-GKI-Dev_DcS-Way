#!/usr/bin/env bash
set -eo pipefail
. "$(dirname "$0")/lib.sh"

cd "$GITHUB_WORKSPACE/kernel_workspace"
set -uo pipefail
TARGET="${KTARGET:-kernel_aarch64}"
REF="${KMI_REF_BRANCH}"
MINE="$(find out/dist "bazel-bin/common/$TARGET" -maxdepth 2 -name vmlinux.symvers 2>/dev/null | head -n1 || true)"

kmi_unavailable() {
  if [ "${KMI_REF_EXACT}" = "true" ]; then
    echo "::error::$1 (required for an exact-reference build)"
    exit 1
  fi
  echo "::warning::$1"
  exit 0
}

[ -n "$MINE" ] || kmi_unavailable "no vmlinux.symvers in the build output - KMI not cross-checked"
[ -n "$REF" ] || kmi_unavailable "Google publishes no build to compare ${GKI_BRANCH} with - KMI not cross-checked"

CI="https://ci.android.com/builds"
BID="$(curl -fsSL --retry 3 --max-time 60 "$CI/branches/aosp_kernel-common-${REF}/status.json" \
         | python3 -c 'import json, sys; print(next(t["last_known_good_build"] for t in json.load(sys.stdin)["targets"] if t["name"] == sys.argv[1]))' "$TARGET" 2>/dev/null || true)"
THEIRS="$RUNNER_TEMP/google.symvers"
if [ -z "$BID" ] || ! curl -fsSL --retry 3 --max-time 300 -o "$THEIRS" "$CI/submitted/$BID/$TARGET/latest/raw/vmlinux.symvers"; then
  kmi_unavailable "could not fetch Google's vmlinux.symvers for $REF - KMI not cross-checked"
fi

LIST="common/gki/aarch64/symbols/${SYMBOL_LIST:-pixel}"
[ -f "$LIST" ] || LIST="common/android/abi_gki_aarch64_${SYMBOL_LIST:-pixel}"
rc=0
python3 - "$MINE" "$THEIRS" "$LIST" "$REF" "$BID" <<'PY' || rc=$?
import sys

def crcs(path):
    out = {}
    with open(path) as f:
        for line in f:
            col = line.rstrip("\n").split("\t")
            if len(col) >= 2 and col[0].startswith("0x"):
                out[col[1]] = col[0]
    return out

mine, theirs = crcs(sys.argv[1]), crcs(sys.argv[2])
ref, bid = sys.argv[4], sys.argv[5]
if len(mine) < 1000 or len(theirs) < 1000:
    print(f"::warning::symbol lists look wrong (ours {len(mine)}, Google's {len(theirs)}) - KMI not cross-checked")
    sys.exit(4)
try:
    with open(sys.argv[3]) as f:
        pixel = {l.strip() for l in f if l.strip() and not l.lstrip().startswith(("[", "#"))}
except OSError:
    pixel = set()

changed = sorted(s for s in theirs if s in mine and mine[s] != theirs[s])
missing = sorted(s for s in theirs if s not in mine)
hits = [s for s in changed + missing if not pixel or s in pixel]

print(f"[i] compared with Google's {ref} build {bid}: {len(theirs)} exported symbols, "
      f"{len(changed)} with a different CRC, {len(missing)} not exported here")
for s in (changed + missing)[:40]:
    print(f"      {'CRC ' if s in mine else 'gone'}  {s}{'   <- Pixel list' if s in pixel else ''}")
if hits:
    print(f"KMI_HITS={len(hits)} e.g. {', '.join(hits[:6])}")
    sys.exit(3)
scope = f"all {len(pixel & theirs.keys())} Pixel-list symbols" if pixel else "every exported symbol"
print(f"[+] KMI intact: {scope} match Google's build")
PY
if [ "$rc" -eq 3 ]; then
  MSG="symbols the Pixel drivers import do not match Google's $REF build (list above); modules using them will not load"
  if [ "${KMI_REF_EXACT}" = "true" ]; then
    echo "::error::KMI broken: $MSG. The ABI changed against the exact Google build - not packaging a kernel that would loop at boot. allow_version_mismatch does NOT override a real CRC break; drop whatever moved the ABI (CFS_BANDWIDTH/CGROUP_PIDS via enable_cgroup_limits are the usual cause)."
    exit 1
  fi
  echo "::warning::KMI differs: $MSG. Tip build against a near reference, so it may be version noise - boot-test before trusting it."
elif [ "$rc" -ne 0 ]; then
  kmi_unavailable "KMI comparison did not run to the end (rc=$rc)"
fi
