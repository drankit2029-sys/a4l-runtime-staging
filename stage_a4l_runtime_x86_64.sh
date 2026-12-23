#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# One-time staging script for the a4l x86_64 runtime bundle (runtime-x86_64.tar.zst)
# Run on a Linux x86_64 host with ~60-120 GB free disk (e.g., a1 / build runner).
# Produces:
#   - runtime-x86_64.tar.zst        (upload to Drive folder 169FhS-NKU6hjR9vBFBFIZ8B1seJOFUT9)
#   - runtime-x86_64.bionic-offsets.h (optional: pass to meson -Dbionic_offsets=...)
#
# Usage:
#   chmod +x stage_a4l_runtime_x86_64.sh
#   ACL_AOSP_ROOT=/path/to/aosp ./stage_a4l_runtime_x86_64.sh
#
# Optional env vars:
#   A4L_DIR=/path/to/a4l            (cloned automatically if missing)
#   OUT_DIR=/path/to/out            (default: $PWD/a4l_stage_out)
#   RUNTIME_PREFIX=/tmp/a4l_runtime (must match where a4l runs inside the sandbox VM)
#   JOBS=4                          (parallelism for repo sync & Soong build)
#   SKIP_SYNC=1                     (skip repo init/sync if ACL_AOSP_ROOT is already synced)
#   SKIP_BUILD=1                    (skip Soong build if already built)
#   INCLUDE_WEBVIEW=1               (pass --webview to stage-runtime.sh, adds ~100 MB)
#   RECLAIM_GIT_OBJECTS=1           (delete synced projects' git object stores under
#                                    .repo/projects after patching, to save ~20-40 GB disk
#                                    on size-constrained runners; working trees untouched)
#   ADD_SWAP_GB=12                  (at build start, add a swapfile of this size via sudo;
#                                    a standard GH runner has 15 GiB RAM, under AOSP's
#                                    ~16 GB minimum, and Soong bootstrap/analysis OOMs)
set -euo pipefail
unset -f grep egrep fgrep sed awk ls find 2>/dev/null || true

A4L_REPO="https://github.com/android-4-linux/a4l.git"
AOSP_MANIFEST_URL="https://android.googlesource.com/platform/manifest"
AOSP_BRANCH="android-13.0.0_r84"
A4L_DIR="${A4L_DIR:-$PWD/a4l}"
ACL_AOSP_ROOT="${ACL_AOSP_ROOT:-$PWD/aosp-13r84}"
OUT_DIR="${OUT_DIR:-$PWD/a4l_stage_out}"
RUNTIME_PREFIX="${RUNTIME_PREFIX:-/tmp/a4l_runtime}"
JOBS="${JOBS:-$(nproc)}"
SKIP_SYNC="${SKIP_SYNC:-0}"
SKIP_BUILD="${SKIP_BUILD:-0}"
INCLUDE_WEBVIEW="${INCLUDE_WEBVIEW:-0}"
RECLAIM_GIT_OBJECTS="${RECLAIM_GIT_OBJECTS:-0}"

export ACL_AOSP_ROOT

echo "== [1/6] Checking prerequisites =="
for cmd in git python3 curl zstd bash; do
  command -v "$cmd" >/dev/null || { echo "Missing required command: $cmd" >&2; exit 1; }
done
mkdir -p "$OUT_DIR"

echo "== [2/6] Cloning/updating android-4-linux/a4l =="
if [ ! -d "$A4L_DIR/.git" ]; then
  git clone --depth=1 "$A4L_REPO" "$A4L_DIR"
else
  git -C "$A4L_DIR" pull --ff-only || true
fi
PINNED_MANIFEST="$A4L_DIR/tools/aosp/manifests/android-13.0.0_r84-pinned.xml"
[ -f "$PINNED_MANIFEST" ] || { echo "Missing pinned manifest: $PINNED_MANIFEST" >&2; exit 1; }

echo "== [3/6] Syncing pinned AOSP tree ($AOSP_BRANCH) =="
if [ "$SKIP_SYNC" != "1" ]; then
  if ! command -v repo >/dev/null; then
    mkdir -p "$HOME/.local/bin"
    curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$HOME/.local/bin/repo"
    chmod +x "$HOME/.local/bin/repo"
    export PATH="$HOME/.local/bin:$PATH"
  fi
  mkdir -p "$ACL_AOSP_ROOT"
  pushd "$ACL_AOSP_ROOT" >/dev/null
  repo init -u "$AOSP_MANIFEST_URL" -b "$AOSP_BRANCH" --depth=1
  cp -f "$PINNED_MANIFEST" .repo/manifests/
  repo init -m "$(basename "$PINNED_MANIFEST")" --depth=1
  repo sync -c -j"$JOBS" --no-tags --no-clone-bundle
  # Apply required a4l patches (per third_party/aosp/METADATA)
  for patch_info in \
    "libcore:$A4L_DIR/tools/aosp/patches/libcore-host-musl-sigrtmin.patch" \
    "external/skia:$A4L_DIR/tools/aosp/patches/external-skia-host-vulkan.patch"; do
    sub="${patch_info%%:*}"
    pfile="${patch_info#*:}"
    if [ -f "$pfile" ] && [ -d "$sub" ]; then
      if git -C "$sub" apply --check -R "$pfile" 2>/dev/null; then
        echo "  patch already applied: $sub"
      else
        echo "  applying patch: $pfile -> $sub"
        git -C "$sub" apply "$pfile"
      fi
    fi
  done
  if [ "$RECLAIM_GIT_OBJECTS" = "1" ]; then
    # A 1145-project depth-1 sync leaves a second copy of most_history in
    # .repo/projects/<path>.git object stores. On a 145 GB runner that plus
    # the working tree leaves <1 GB for out/, so reclaim it here (the two
    # patched projects keep theirs). Working trees are untouched; neither
    # stage-runtime.sh (aosp_tag from METADATA) nor the JNI stamps use them.
    echo "  RECLAIM_GIT_OBJECTS=1: deleting project git object stores..."
    df -h . || true
    # Modern repo keeps real git dirs in .repo/project-objects/<name>.git
    # and per-checkout gitdirs in .repo/projects/<path>.git (whose objects/
    # symlink into project-objects). NOTE the pattern: the stores are named
    # "<name>.git", so -name .git matches nothing -- that bug freed 0 bytes
    # in runs 51425050867/51431194978, leaving 6.5 GB for out/. The patches
    # above are already applied and neither the build nor stage-runtime.sh
    # needs AOSP git metadata, so delete every store in both roots.
    find .repo/project-objects .repo/projects -type d -name "*.git" \
      -prune -exec rm -rf {} + 2>/dev/null || true
    # Remove the worktrees' .git symlinks/files (exported-tree layout).
    find . -maxdepth 5 -name .git \( -type f -o -type l \) \
      ! -path "./.repo/*" \
      -delete 2>/dev/null || true
    rm -rf .repo/downloads 2>/dev/null || true
    df -h . || true
  fi
  popd >/dev/null
else
  echo "  SKIP_SYNC=1: reusing $ACL_AOSP_ROOT"
fi

echo "== [4/6] Syncing a4l JNI library sources into AOSP tree =="
"$A4L_DIR/tools/sync-aosp-jni.sh"

echo "== [5/6] Building host ART, framework-res, and stamped a4l JNI libs =="
if [ "$SKIP_BUILD" != "1" ]; then
  # Add swap after sync/reclaim (not before: it would eat sync headroom).
  # Runs 51425050867+ died SIGTERM in Soong bootstrap on a 15 GiB runner.
  if [ -n "${ADD_SWAP_GB:-}" ] && [ "$ADD_SWAP_GB" != "0" ]; then
    swapfile="/a4l.swap"
    echo "== Adding ${ADD_SWAP_GB}G swapfile at $swapfile =="
    if sudo -n true 2>/dev/null; then
      sudo fallocate -l "${ADD_SWAP_GB}G" "$swapfile" \
        && sudo chmod 600 "$swapfile" \
        && sudo mkswap "$swapfile" >/dev/null \
        && sudo swapon "$swapfile" \
        && { swapon --show || true; free -h; } \
        || echo "WARNING: could not add swapfile (continuing without it)" >&2
    else
      echo "WARNING: no passwordless sudo, skipping swapfile" >&2
    fi
    df -h . || true
  fi
  pushd "$ACL_AOSP_ROOT" >/dev/null
  # build/envsetup.sh is not nounset-safe: it references unset variables
  # (TOP, ZSH_VERSION, ...), so sourcing it under `set -u` aborts the build.
  set +u
  # shellcheck disable=SC1091
  source build/envsetup.sh
  lunch aosp_x86_64-eng
  m -j"$JOBS" \
    build-art-host \
    framework-res \
    libacl_graphics_jni \
    libacl_gles_jni \
    libandroid_runtime \
    libjavacore \
    libopenjdk \
    libnativehelper \
    libopenjdkjvm \
    libjavacrypto \
    libart-compiler
  set -u
  popd >/dev/null
else
  echo "  SKIP_BUILD=1: reusing existing build outputs in $ACL_AOSP_ROOT/out"
fi

echo "== [6/6] Staging and packing runtime-x86_64.tar.zst =="
STAGE_DIR="$OUT_DIR/runtime-x86_64"
TAR_FILE="$OUT_DIR/runtime-x86_64.tar.zst"
OFFSETS_FILE="$OUT_DIR/runtime-x86_64.bionic-offsets.h"
rm -rf "$STAGE_DIR"
EXTRA_FLAGS=()
if [ "$INCLUDE_WEBVIEW" = "1" ]; then
  EXTRA_FLAGS+=(--webview)
fi
"$A4L_DIR/tools/stage-runtime.sh" \
  --arch x86_64 \
  --out "$STAGE_DIR" \
  --prefix "$RUNTIME_PREFIX" \
  --boot-image \
  --cacerts \
  --offsets "$OFFSETS_FILE" \
  --tar "$TAR_FILE" \
  "${EXTRA_FLAGS[@]}"
"$A4L_DIR/tools/stage-runtime.sh" --check "$STAGE_DIR"
echo ""
echo "=== DONE ==="
ls -lh "$TAR_FILE" "$OFFSETS_FILE"
sha256sum "$TAR_FILE" "$OFFSETS_FILE"
echo "Upload both files to Google Drive folder 'Teleprompter v2.0.0' (ID: 169FhS-NKU6hjR9vBFBFIZ8B1seJOFUT9)."
echo "The hourly Teleprompter QA watchers will automatically pick them up, combine with a4l-x86_64-bin.tar.gz,"
echo "and run multi-resolution headless Weston 10 QA video captures locally."
