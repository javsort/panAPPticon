# ---------------------------------------------------------------------------
# panAPPticon configuration
#
# Everything app-specific lives here. For most apps you only need to drop the
# APK(s) into ./apks/ and run `make setup` -- the package name is read from the
# base APK automatically. Override any value below (or on the command line, e.g.
# `make setup PACKAGE=com.example.app`) if you want to pin it explicitly.
# ---------------------------------------------------------------------------

# Emulator Docker image.
#
# Google's prebuilt public images (us-docker.pkg.dev/android-emulator-268719/...)
# stop at API 30 (Android 11), so we build our own once and then pull it like any
# other container image.
#
# Choosing the system image (see scripts/build-emulator-image.sh):
#   * x86_64 image  -- fast (KVM accelerated), but ARM-to-x86 translation exists
#                      only up to API 31. API >= 32 x86_64 images are x86_64-only
#                      and CANNOT run arm64 code.
#   * arm64-v8a image -- runs the real ARM64 OS under software emulation (slower,
#                      no KVM accel on an x86_64 host), but runs arm64-only apps
#                      unmodified at any API.
# The default below is a fast x86_64 API 33 image. This is the preferred path:
# install the app's x86_64 ABI split (most Play Store apps ship one) and it runs
# natively, KVM-accelerated.
#
# Only if the app is arm64-ONLY (no x86_64 split available) AND minSdk >= 32 do
# you hit a wall on an x86_64 host: ARM-to-x86 translation was dropped after API
# 31, and the emulator refuses arm64 images on an x86_64 host. In that case you
# need real arm64 silicon (device / Apple Silicon / arm64 box) -- see the README.
#
# Workflow:
#   make build-emulator   # build locally as $(EMULATOR_LOCAL_TAG), once
#   make push-emulator    # tag as $(EMULATOR_IMAGE) and push to your registry
#   make up               # pulls/runs $(EMULATOR_IMAGE) in a container
#
# EMULATOR_LOCAL_TAG: the tag `make build-emulator` produces on the build host.
#
# NON-ROOTED LAB (this branch): run the Play-enabled, Play-CERTIFIED image so
# Google sign-in works and Google Play Services auto-updates. Trade-off: this
# image is NOT rootable, so there is no frida-server -- use frida-gadget (patch
# the APK) if you need instrumentation, and keep the APK otherwise unmodified or
# Google sign-in breaks on a re-signed build.
#
# Build it with the playstore SELECTOR -- a bare `make build-emulator` would
# build the google_apis (rootable, no Play Store) image instead:
#   IMAGE_TAG=33-google-playstore-x64 IMAGE_SELECTOR='T google_apis_playstore x86_64$' \
#     BUILD_TMPDIR=/var/tmp make build-emulator
EMULATOR_LOCAL_TAG ?= emulator:33-google-playstore-x64
#
# EMULATOR_IMAGE: what the lab actually runs. Leave it equal to the local tag for
# a single machine. To build once and pull everywhere, set it to a registry path
# (private recommended -- see note in the README about redistributing Google's
# system images), e.g.:
#   EMULATOR_IMAGE ?= ghcr.io/<you>/panappticon-emulator:33-google-x64
#   EMULATOR_IMAGE ?= docker.io/<you>/panappticon-emulator:33-google-x64
EMULATOR_IMAGE ?= $(EMULATOR_LOCAL_TAG)

# Target application package.
# Leave empty to auto-detect from the base APK with aapt.
PACKAGE ?=

# Directory (relative to the repo root) holding the APK(s) to install.
# A single APK or a set of split APKs are both fine -- every *.apk in here is
# installed together with `adb install-multiple`.
APK_DIR ?= apks

# Base APK filename used for package auto-detection.
BASE_APK ?= base.apk

# Sibling directory (relative to the repo root) for generated runtime output:
# logcat captures, Frida logs, memory dumps, JADX output. Mounted at /runtime
# inside the toolbox (see compose.yaml).
RUNTIME_DIR ?= ../app_runtime

# How the toolbox addresses the emulator over ADB.
EMULATOR_SERIAL ?= emulator:5555

# Frida instrumentation script launched by `make frida-run` / `make frida-log`.
FRIDA_SCRIPT ?= frida/bypass.js
