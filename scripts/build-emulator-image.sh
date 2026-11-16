#!/usr/bin/env bash
#
# Build a local Android emulator Docker image using Google's
# android-emulator-container-scripts (emu-docker).
#
# Why: Google's *prebuilt* public emulator containers
# (us-docker.pkg.dev/android-emulator-268719/...) stop at API 30 (Android 11)
# and are not updated. This builds a newer image locally from official Google
# system images.
#
# Two kinds of system image:
#   * x86_64 images -- fast (KVM accelerated). They had ARM-to-x86 translation
#     through API 31 only; API >= 32 x86_64 images are x86_64-only and cannot run
#     arm64 code. Select them by emu-docker regex via IMAGE_SELECTOR.
#   * arm64-v8a images -- run the real ARM64 OS under software emulation (slower,
#     no KVM accel on an x86_64 host) but run arm64-only apps unmodified at any
#     API. These are NOT in `emu-docker list`, so fetch them by URL via
#     IMAGE_ZIP_URL (see https://dl.google.com/android/repository/sys-img/...).
#
# Usage:
#   scripts/build-emulator-image.sh                       # default: arm64-v8a API 33
#   IMAGE_TAG=34-google-x64 IMAGE_ZIP_URL= IMAGE_SELECTOR='U google_apis x86_64$' \
#     scripts/build-emulator-image.sh                     # x86_64 API 34 (no arm)
#
# Environment overrides:
#   IMAGE_TAG        Docker tag for the built image.     (default: 33-google-arm64)
#   IMAGE_ZIP_URL    Direct system-image .zip URL. When set, used instead of
#                    IMAGE_SELECTOR. (default: arm64-v8a API 33)
#   IMAGE_SELECTOR   emu-docker `list` regex for an x86/x86_64 image. Used only
#                    when IMAGE_ZIP_URL is empty. The match string has NO API
#                    number, only the letter codename -- S=31, T=33, U=34, V=35.
#   EMULATOR_CHANNEL stable | canary | <build-id> | <zipfile>  (default: stable)
#   BUILD_DIR        Working dir for the clone + downloads + build context. Needs
#                    ~8GB free; defaults to a dir under /var/tmp (a DISK-backed
#                    temp, not a small RAM /tmp tmpfs which overflows mid-build).
#   BUILD_TMPDIR     Base dir for the default BUILD_DIR.        (default: /var/tmp)
set -euo pipefail

# Default: fast x86_64 API 33 (install the app's x86_64 split; preferred path).
# For a true arm64 image (only usable on an arm64 host), set e.g.:
#   IMAGE_TAG=33-google-arm64 \
#   IMAGE_ZIP_URL='https://dl.google.com/android/repository/sys-img/google_apis/arm64-v8a-33_r17.zip'
IMAGE_TAG="${IMAGE_TAG:-33-google-x64}"
IMAGE_ZIP_URL="${IMAGE_ZIP_URL-}"
IMAGE_SELECTOR="${IMAGE_SELECTOR:-T google_apis x86_64\$}"
EMULATOR_CHANNEL="${EMULATOR_CHANNEL:-stable}"
BUILD_TMPDIR="${BUILD_TMPDIR:-/var/tmp}"
BUILD_DIR="${BUILD_DIR:-$(mktemp -d "${BUILD_TMPDIR%/}/panappticon-emu-XXXXXX")}"

AECS_REPO="https://github.com/google/android-emulator-container-scripts.git"
AECS_DIR="$BUILD_DIR/android-emulator-container-scripts"

command -v docker  >/dev/null 2>&1 || { echo "[!] docker not found on PATH."  >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "[!] python3 not found on PATH." >&2; exit 1; }
command -v curl    >/dev/null 2>&1 || { echo "[!] curl not found on PATH."    >&2; exit 1; }

# Resolve the system-image argument passed to `emu-docker create`.
if [ -n "$IMAGE_ZIP_URL" ]; then
    IMG_ZIP="$BUILD_DIR/$(basename "$IMAGE_ZIP_URL")"
    IMG_SOURCE="$IMAGE_ZIP_URL"
    IMG_ARG="$IMG_ZIP"
else
    IMG_SOURCE="regex: $IMAGE_SELECTOR"
    IMG_ARG="$IMAGE_SELECTOR"
fi

echo "[+] Building emulator image 'emulator:${IMAGE_TAG}'"
echo "    system image : ${IMG_SOURCE}"
echo "    emulator     : ${EMULATOR_CHANNEL}"
echo "    work dir     : ${BUILD_DIR}"
echo

if [ -n "$IMAGE_ZIP_URL" ] && [ ! -f "$IMG_ZIP" ]; then
    echo "[+] Downloading system image (~1.5GB)..."
    curl -L --fail -o "$IMG_ZIP" "$IMAGE_ZIP_URL"
fi

if [ ! -d "$AECS_DIR/.git" ]; then
    echo "[+] Cloning android-emulator-container-scripts..."
    git clone --depth 1 "$AECS_REPO" "$AECS_DIR"
fi

cd "$AECS_DIR"

echo "[+] Setting up emu-docker (Python venv)..."
python3 -m venv .venv
# shellcheck disable=SC1091
. .venv/bin/activate
pip install --quiet --upgrade pip
pip install --quiet -e .

echo "[+] Accepting Android SDK licenses..."
emu-docker licenses --accept

echo "[+] Building (downloads the emulator the first time)..."
# emu-docker derives the image name from the system image (e.g. arm64 -> "a64")
# and ignores --tag for the base name, so we don't guess it: we read the name of
# the emulator layer it builds from its output and re-tag that to a clean name.
CREATE_LOG="$BUILD_DIR/emu-docker-create.log"
emu-docker create --no-metrics "$EMULATOR_CHANNEL" "$IMG_ARG" --tag "$IMAGE_TAG" 2>&1 | tee "$CREATE_LOG"

FINAL_TAG="${FINAL_TAG:-emulator:${IMAGE_TAG}}"
PRODUCED="$(grep -oE 'docker build [^ ]*/bld/emulator -t [^ ]+' "$CREATE_LOG" | tail -1 | awk '{print $NF}')"
PRODUCED="${PRODUCED:-${IMAGE_TAG}-no-metrics}"
case "$PRODUCED" in *:*) ;; *) PRODUCED="${PRODUCED}:latest" ;; esac
echo "[+] Re-tagging ${PRODUCED} -> ${FINAL_TAG}"
docker tag "$PRODUCED" "$FINAL_TAG"

echo
echo "[+] Done. Emulator image: ${FINAL_TAG}"
docker image inspect "$FINAL_TAG" --format '    {{.RepoTags}}  {{.Size}} bytes' 2>/dev/null || true
echo
echo "[+] config.mk already points EMULATOR_LOCAL_TAG at this. Run 'make setup'"
echo "    (single machine), or 'make push-emulator' to publish it to a registry."
