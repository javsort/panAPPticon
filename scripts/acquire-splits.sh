#!/usr/bin/env bash
#
# Forensic acquisition helper: pull an installed app's APK split set from a
# running device (emulator or real device over ADB), record SHA-256 hashes, and
# verify the APK signing certificate. Produces a provenance manifest alongside
# the pulled APKs.
#
# Typical use: install the app from the genuine Google Play Store on an x86_64
# `google_apis_playstore` emulator (so Google serves the x86_64 splits), then:
#   scripts/acquire-splits.sh com.duolingo apks localhost:5555
#
# Then analyse the pulled set on the rootable `google_apis` emulator with Frida.
#
# Args:
#   1  package      (default: auto -- the only 3rd-party-looking pkg, else error)
#   2  out_dir      (default: apks)
#   3  device       ADB serial (default: localhost:5555)
#
# Requires host `adb`. Uses `apksigner`/`sha256sum` from the toolbox image if not
# on the host (override TOOLBOX_IMAGE).
set -euo pipefail

PKG="${1:-}"
OUT_DIR="${2:-apks}"
SERIAL="${3:-localhost:5555}"
TOOLBOX_IMAGE="${TOOLBOX_IMAGE:-panappticon-toolbox}"
ADB="adb -s ${SERIAL}"

command -v adb >/dev/null 2>&1 || { echo "[!] host adb not found." >&2; exit 1; }

adb connect "${SERIAL%%:*}:${SERIAL##*:}" >/dev/null 2>&1 || true
$ADB wait-for-device

if [ -z "$PKG" ]; then
    echo "[!] Package name required, e.g. scripts/acquire-splits.sh com.duolingo" >&2
    exit 1
fi

echo "[+] Device: $SERIAL"
echo "[+] Package: $PKG"
$ADB shell pm path "$PKG" >/dev/null 2>&1 || { echo "[!] $PKG not installed on $SERIAL." >&2; exit 1; }

# Record the exact version for provenance.
VERNAME="$($ADB shell dumpsys package "$PKG" | sed -n 's/.*versionName=//p' | head -n1 | tr -d '\r')"
VERCODE="$($ADB shell dumpsys package "$PKG" | sed -n 's/.*versionCode=\([0-9]*\).*/\1/p' | head -n1 | tr -d '\r')"
ABI="$($ADB shell dumpsys package "$PKG" | sed -n 's/.*primaryCpuAbi=//p' | head -n1 | tr -d '\r ')"

mkdir -p "$OUT_DIR"
MANIFEST="$OUT_DIR/ACQUISITION.txt"
{
    echo "Acquisition manifest"
    echo "===================="
    echo "date (UTC):   $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "package:      $PKG"
    echo "versionName:  $VERNAME"
    echo "versionCode:  $VERCODE"
    echo "primaryCpuAbi: ${ABI:-<none>}"
    echo "device serial: $SERIAL"
    echo "source:        installed on this device (see how it was installed, e.g. Google Play)"
    echo
    echo "files (sha256):"
} > "$MANIFEST"

echo "[+] Pulling splits to $OUT_DIR/ ..."
# Never delete: move any existing APKs aside (they may be prior evidence).
existing="$(find "$OUT_DIR" -maxdepth 1 -name '*.apk' 2>/dev/null)"
if [ -n "$existing" ]; then
    bak="$OUT_DIR/_replaced_$(date -u +%Y%m%dT%H%M%SZ)"
    mkdir -p "$bak"
    echo "    moving existing APK(s) aside -> $bak/"
    find "$OUT_DIR" -maxdepth 1 -name '*.apk' -exec mv {} "$bak/" \;
fi

PATHS="$($ADB shell pm path "$PKG" | tr -d '\r' | sed 's/^package://')"
for remote in $PATHS; do
    local_name="$(basename "$remote")"
    echo "    $remote -> $OUT_DIR/$local_name"
    $ADB pull "$remote" "$OUT_DIR/$local_name" >/dev/null
done

# Hashing (prefer host sha256sum; else the toolbox image).
hash_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        docker run --rm -v "$PWD/$OUT_DIR:/a:ro" "$TOOLBOX_IMAGE" sha256sum "/a/$(basename "$1")" | awk '{print $1}'
    fi
}

for f in "$OUT_DIR"/*.apk; do
    printf '  %s  %s\n' "$(hash_file "$f")" "$(basename "$f")" >> "$MANIFEST"
done

echo "[+] Verifying signing certificate (base.apk) ..."
{
    echo
    echo "signing certificate (apksigner verify --print-certs base.apk):"
} >> "$MANIFEST"
if command -v apksigner >/dev/null 2>&1; then
    apksigner verify --print-certs "$OUT_DIR/base.apk" 2>&1 | sed 's/^/  /' >> "$MANIFEST" || echo "  [!] verification reported an issue" >> "$MANIFEST"
else
    docker run --rm -v "$PWD/$OUT_DIR:/a:ro" "$TOOLBOX_IMAGE" \
        apksigner verify --print-certs /a/base.apk 2>&1 | sed 's/^/  /' >> "$MANIFEST" \
        || echo "  [!] verification reported an issue" >> "$MANIFEST"
fi

echo
echo "[+] Done. Pulled $(ls "$OUT_DIR"/*.apk 2>/dev/null | wc -l) APK(s)."
echo "[+] Provenance manifest: $OUT_DIR/ACQUISITION.txt"
echo
cat "$MANIFEST"
