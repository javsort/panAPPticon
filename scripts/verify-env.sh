#!/usr/bin/env bash

set -euo pipefail

# Target package: first argument, else $PACKAGE, else auto-detect from the base
# APK with aapt. Keep this in sync with config.mk (APK_DIR / BASE_APK).
PACKAGE="${1:-${PACKAGE:-}}"
APK_DIR="${APK_DIR:-apks}"
BASE_APK="${BASE_APK:-base.apk}"

FRIDA_PS="frida-ps"
SERIAL="${EMULATOR_SERIAL:-emulator:5555}"
ADB="adb -s ${SERIAL}"

echo "=== Verifying research environment ==="

echo
echo "[1/6] Checking ADB..."

if ! command -v adb >/dev/null 2>&1; then
    echo "[!] adb not found."
    exit 1
fi

echo "[+] adb found."


echo
echo "[2/6] Checking emulator..."

if ! $ADB get-state >/dev/null 2>&1; then
    echo "[!] No Android device connected."
    exit 1
fi

echo "[+] Android device connected."


echo
echo "[3/6] Checking Android configuration..."

ABI="$($ADB shell getprop ro.product.cpu.abi | tr -d '\r')"
ABI_LIST="$($ADB shell getprop ro.product.cpu.abilist | tr -d '\r')"
BRIDGE="$($ADB shell getprop ro.dalvik.vm.native.bridge | tr -d '\r')"
ANDROID_VERSION="$($ADB shell getprop ro.build.version.release | tr -d '\r')"

echo "Android version: $ANDROID_VERSION"
echo "System ABI:      $ABI"
echo "Supported ABIs:  $ABI_LIST"
echo "Native bridge:   $BRIDGE"

# Whether arm64 apps can run: either the system is an arm image (arm in abilist)
# or an x86 image with the ARM translation bridge. This is a warning, not a hard
# failure, so the lab can be repointed at any emulator image.
if echo "$ABI_LIST" | grep -q 'arm64-v8a\|armeabi'; then
    echo "ARM support:     yes (arm in supported ABIs)"
elif [ "$BRIDGE" = "libndk_translation.so" ]; then
    echo "ARM support:     yes (x86 + translation bridge)"
else
    echo "[~] No arm ABI and no translation bridge: arm-only apps will NOT run here."
fi


echo
echo "[4/6] Checking target package..."

# Resolve the package if it was not supplied.
if [ -z "$PACKAGE" ]; then
    if command -v aapt >/dev/null 2>&1 && [ -f "$APK_DIR/$BASE_APK" ]; then
        PACKAGE="$(aapt dump badging "$APK_DIR/$BASE_APK" 2>/dev/null \
            | sed -n "s/.*package: name='\([^']*\)'.*/\1/p")"
    fi
fi

if [ -z "$PACKAGE" ]; then
    echo "[!] Could not determine the target package."
    echo "    Pass it explicitly (verify-env.sh <package>) or set PACKAGE,"
    echo "    or place $BASE_APK in $APK_DIR/ for auto-detection."
    exit 1
fi

echo "Target package: $PACKAGE"

if ! $ADB shell pm path "$PACKAGE" >/dev/null 2>&1; then
    echo "[!] $PACKAGE is not installed."
    exit 1
fi

APP_ABI="$(
    $ADB shell dumpsys package "$PACKAGE" |
        grep 'primaryCpuAbi=' |
        head -n1 |
        cut -d= -f2 |
        tr -d '\r '
)"

echo "App ABI:        ${APP_ABI:-<none / not native>}"
echo "[+] $PACKAGE is installed."


echo
echo "[5/6] Checking Frida installation..."

if ! command -v "$FRIDA_PS" >/dev/null 2>&1; then
    echo "[!] Frida tools are missing from the toolbox container."
    exit 1
fi

echo "[+] Frida tools installed."


echo
echo "[6/6] Checking Frida connection..."

if ! "$FRIDA_PS" -U >/dev/null 2>&1; then
    echo "[!] Frida cannot communicate with emulator."
    exit 1
fi

if "$FRIDA_PS" -Uai | grep -q "$PACKAGE"; then
    echo "[+] Frida can see $PACKAGE."
else
    echo "[~] Frida is reachable but does not list $PACKAGE (it may only appear while running)."
fi


echo
echo "========================================"
echo "[+] Environment verified successfully."
echo "========================================"
