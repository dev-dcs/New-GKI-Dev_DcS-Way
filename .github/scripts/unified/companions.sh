#!/usr/bin/env bash
set -eo pipefail
. "$(dirname "$0")/lib.sh"

fetch_manager() {
  mkdir -p managers
  case "${ROOT_VARIANT}" in
    FinaSU)        MGR_REPO="LyraVoid/FinaSU" ;;
    KernelSU-Next) MGR_REPO="KernelSU-Next/KernelSU-Next" ;;
    KernelSU)      MGR_REPO="tiann/KernelSU" ;;
    SukiSU-Nova)   MGR_REPO="SukiSU-Nova/SukiSU-Nova" ;;
    SukiSU-Ultra)  MGR_REPO="SukiSU-Ultra/SukiSU-Ultra" ;;
    ReSukiSU)      MGR_REPO="ReSukiSU/ReSukiSU" ;;
    BakaSU)        MGR_REPO="Baka-SU/BakaSU" ;;
    KowSU)         MGR_REPO="KOWX712/KernelSU" ;;
    RKSU)          MGR_REPO="rsuntk/KernelSU" ;;
    xxksu)         MGR_REPO="backslashxx/KernelSU" ;;
    HyperSU)       MGR_REPO="HyperSU-Team/HyperSU" ;;
    FolkPatch)     MGR_REPO="LyraVoid/FolkPatch" ;;
    APatch)        MGR_REPO="bmax121/APatch" ;;
    Aster)         MGR_REPO="LyraVoid/Aster" ;;
    *)             MGR_REPO="" ;;
  esac
  if [ -z "$MGR_REPO" ]; then
    echo "[i] ${ROOT_VARIANT}: no manager app to fetch"
    return 0
  fi
  if [ "$MGR_REPO" = "LyraVoid/FinaSU" ] && compgen -G "$RUNNER_TEMP/fmgr/*.apk" > /dev/null; then
    cp "$RUNNER_TEMP"/fmgr/*.apk managers/
    echo "[+] manager APK(s) reused from the signature step: $(ls managers | tr '\n' ' ')"
    return 0
  fi
  echo "[+] Fetching manager APK from $MGR_REPO (latest release)..."
  if gh release download --repo "$MGR_REPO" --pattern '*.apk' --dir managers 2>/dev/null; then
    echo "[+] manager APK(s): $(ls managers 2>/dev/null | tr '\n' ' ')"
  else
    echo "::warning::no .apk in $MGR_REPO latest release (or repo unavailable); install the $MGR_REPO manager by hand"
  fi
}

fetch_kpm_runtime() {
  mkdir -p kpm_out
  if gh release download --repo KernelSU-Next/KPatch-Next-Module --pattern 'KPatch-Next-Module*.zip' --dir kpm_out 2>/dev/null; then
    echo "[+] KPM runtime: $(ls kpm_out | tr '\n' ' ')"
  else
    echo "::warning::KPatch-Next-Module fetch failed - grab it from KernelSU-Next/KPatch-Next-Module releases by hand"
  fi
  if compgen -G "$GITHUB_WORKSPACE/sources/kpms/*.kpm" > /dev/null; then
    cp "$GITHUB_WORKSPACE"/sources/kpms/*.kpm kpm_out/
    echo "[+] vendored KPMs along for the ride: $(cd kpm_out && ls *.kpm 2>/dev/null | tr '\n' ' ')"
  fi
}

fetch_metamodule() {
  mkdir -p metamodule_out
  case "${METAMODULE}" in
    NoMount)        META_REPO="maxsteeel/nomount" ;;
    ZeroMount)      META_REPO="Enginex0/zeromount" ;;
    Mountify)       META_REPO="backslashxx/mountify" ;;
    Hybrid)         META_REPO="Hybrid-Mount/meta-hybrid_mount" ;;
    Magic-Mount-rs) META_REPO="Tools-cx-app/meta-magic_mount-rs" ;;
    *)              META_REPO="" ;;
  esac
  if [ -z "$META_REPO" ]; then
    echo "[i] no metamodule to fetch"
    return 0
  fi
  echo "[+] Fetching ${METAMODULE} module ($META_REPO, latest release)..."
  if gh release download --repo "$META_REPO" --pattern '*.zip' --dir metamodule_out 2>/dev/null; then
    echo "[+] metamodule zip(s): $(ls metamodule_out 2>/dev/null | tr '\n' ' ')"
  else
    echo "::warning::could not fetch $META_REPO (no zip asset or repo unavailable); install the metamodule by hand"
  fi
}

fetch_manager
if has kpm; then
  fetch_kpm_runtime
fi
fetch_metamodule
