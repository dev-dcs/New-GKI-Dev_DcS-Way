#!/usr/bin/env bash
set -eo pipefail
. "$(dirname "$0")/lib.sh"

mkdir -p kernel_workspace && cd kernel_workspace
repo init -u https://android.googlesource.com/kernel/manifest -b "${MANIFEST_BRANCH}" --depth=1
for attempt in 1 2 3; do
  repo sync -c -j"$(nproc --all)" --no-tags --no-clone-bundle --force-sync && break
  if [ "$attempt" -eq 3 ]; then
    echo "::error::repo sync failed three times in a row - googlesource is not having a good day"
    exit 1
  fi
  echo "::warning::repo sync attempt $attempt failed, trying again in $((attempt * 30))s"
  sleep $((attempt * 30))
done

cd common
VERSION=$(grep -E '^VERSION = ' Makefile | awk '{print $3}')
PATCHLEVEL=$(grep -E '^PATCHLEVEL = ' Makefile | awk '{print $3}')
CURRENT_SUBLEVEL=$(grep -E '^SUBLEVEL = ' Makefile | awk '{print $3}')
REQ_LTS="${LTS_VERSION}"

sublevel_commit() {
  local want="$1" hit="" below="" c s
  while read -r c; do
    s="$(git show "$c:Makefile" 2>/dev/null | sed -n 's/^SUBLEVEL = //p' | head -n1)"
    case "$s" in ''|*[!0-9]*) continue ;; esac
    if [ "$s" -eq "$want" ]; then
      hit="$c"
    elif [ "$s" -lt "$want" ]; then
      below=1
      break
    fi
  done < <(git log --first-parent --format=%H -- Makefile)
  if [ -n "$below" ] || [ "$(git rev-parse --is-shallow-repository)" = "false" ]; then
    echo "$hit"
    return 0
  fi
  return 1
}

if [ "${FOLLOW_TIP}" != "true" ]; then
  TARGET_SUBLEVEL="${REQ_LTS##*.}"
  case "$TARGET_SUBLEVEL" in
    ''|*[!0-9]*) echo "::error::can't read a sublevel out of '$REQ_LTS'"; exit 1 ;;
  esac
  if [ "$TARGET_SUBLEVEL" -gt "$CURRENT_SUBLEVEL" ]; then
    echo "::error::${VERSION}.${PATCHLEVEL}.${TARGET_SUBLEVEL} does not exist yet: ${MANIFEST_BRANCH} is at ${VERSION}.${PATCHLEVEL}.${CURRENT_SUBLEVEL}. Use 'LTS' or a sublevel up to ${CURRENT_SUBLEVEL}."
    exit 1
  fi
  if [ "$TARGET_SUBLEVEL" -lt "$CURRENT_SUBLEVEL" ]; then
    REMOTE="$(git remote | head -n1)"
    COMMON_REV="$(cd .. && repo forall common -c 'echo "$REPO_RREV"' 2>/dev/null | head -n1 || true)"
    [ -n "$COMMON_REV" ] || COMMON_REV="${MANIFEST_BRANCH}"
    COMMON_REV="${COMMON_REV#common-}"
    MATCH_COMMIT=""
    for depth in have 300 1500 6000 all; do
      case "$depth" in
        have) ;;
        all)  git fetch -q --unshallow "${REMOTE:-aosp}" "$COMMON_REV" || true ;;
        *)    git fetch -q --depth="$depth" "${REMOTE:-aosp}" "$COMMON_REV" || true ;;
      esac
      if MATCH_COMMIT="$(sublevel_commit "$TARGET_SUBLEVEL")"; then
        break
      fi
    done
    if [ -z "$MATCH_COMMIT" ]; then
      echo "::error::no commit on $COMMON_REV carries ${VERSION}.${PATCHLEVEL}.${TARGET_SUBLEVEL} (the branch may have started later than that)"
      exit 1
    fi
    echo "[+] ${VERSION}.${PATCHLEVEL}.${TARGET_SUBLEVEL} -> $(git log -1 --format='%h %s' "$MATCH_COMMIT")"
    git checkout -q "$MATCH_COMMIT"
    CURRENT_SUBLEVEL=$(grep -E '^SUBLEVEL = ' Makefile | awk '{print $3}')
    if [ "$CURRENT_SUBLEVEL" != "$TARGET_SUBLEVEL" ]; then
      echo "::error::checked out $MATCH_COMMIT but its Makefile says SUBLEVEL=$CURRENT_SUBLEVEL, not $TARGET_SUBLEVEL"
      exit 1
    fi
  fi
fi

RESOLVED_KVER="${VERSION}.${PATCHLEVEL}.${CURRENT_SUBLEVEL}"
if [ "$REQ_LTS" != "$RESOLVED_KVER" ]; then
  echo "::notice::job name says $REQ_LTS, the tree that was synced is $RESOLVED_KVER - the artifacts carry the real one"
fi

KMI_GEN="$(sed -n 's/^KMI_GENERATION=//p' build.config.constants build.config.common 2>/dev/null | head -n1)"
WANT_KMI="${WANT_KMI_GENERATION:-}"
if [ -n "$WANT_KMI" ] && [ "$KMI_GEN" != "$WANT_KMI" ]; then
  echo "::error::${RESOLVED_KVER} on ${GKI_BRANCH} is KMI generation ${KMI_GEN:-unknown}, this run is for generation ${WANT_KMI}. An older sublevel can sit on an older generation: pick one from this generation or set kmi_generation to match the phone."
  exit 1
fi
BRANCH_TAG="$(sed -n 's/^BRANCH=//p' build.config.constants build.config.common 2>/dev/null | head -n1)"
KMI_TAG="${BRANCH_TAG%-*}-${KMI_GEN}"

echo "resolved_kver=${RESOLVED_KVER}" >> "$GITHUB_OUTPUT"
echo "resolved_sublevel=${CURRENT_SUBLEVEL}" >> "$GITHUB_OUTPUT"
echo "kmi_generation=${KMI_GEN}" >> "$GITHUB_OUTPUT"
echo "kmi_tag=${KMI_TAG}" >> "$GITHUB_OUTPUT"
{
  echo "RESOLVED_KVER=${RESOLVED_KVER}"
  echo "RESOLVED_SUBLEVEL=${CURRENT_SUBLEVEL}"
  echo "KMI_TAG=${KMI_TAG}"
} >> "$GITHUB_ENV"
echo "[*] Building kernel version: ${RESOLVED_KVER} (${GKI_BRANCH}, KMI ${KMI_TAG})"
