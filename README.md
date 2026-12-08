# panAPPticon

Docker Android Emulator Kit with Tooling for Security and Forensics Analysis and Testing

![Logo (did u get the reference?)](panAPPticon_logo.jpg)
Look at this funny meme and enjoy this decent emulator engine with very off performance, but don't blame me for that for that (go blame bloatware).

> [!IMPORTANT]
> This environment is intended for **local**, security research and education

> [!NOTE]
> Current repository status is pointed at ongoing Duolingo Forsensics Research. 

The setup runs the Android emulator and the analysis tooling (ADB, Frida, JADX)
inside Docker. The host is only used for Docker/KVM and optional UI tools such as
`scrcpy`. It is **app-agnostic**: drop any APK (or set of split APKs) into
`apks/` and the environment targets it automatically.

## Quick start

```bash
# 0. One-time: build the local emulator image (see "Emulator image" below).
#    Google's prebuilt public images stop at API 30; this builds a newer one.
make build-emulator

# 1. Put the target APK(s) in ./apks/  (single APK, or base.apk + split_config.*.apk)
# 2. Bring everything up, install the app, set up Frida, and verify:
make setup
```

A successful run ends with:

```text
[+] Environment verified successfully.
[+] Environment ready.
```

Point it at a different package without editing anything:

```bash
make setup PACKAGE=com.example.app
```

## Requirements

Host system:

- Linux x86_64
- Docker + Docker Compose
- KVM available at `/dev/kvm`
- ADB installed on the host (used by `make connect`)
- ADB key available at `~/.android/adbkey` (and `~/.android/adbkey.pub`)
- `python3`, `git`, `curl` (one-time, to build the emulator image with `make build-emulator`; needs ~8 GB free temp space on a real disk)
- Optional: `scrcpy` for graphical interaction with the emulator

Quick checks:

```bash
ls -l /dev/kvm
docker --version && docker compose version
```

## Configuration

All app-specific settings live in [`config.mk`](config.mk). The defaults work for
most apps; override any value there or on the command line.

| Variable          | Default                  | Meaning                                                  |
| ----------------- | ------------------------ | -------------------------------------------------------- |
| `EMULATOR_IMAGE`  | `emulator:33-google-x64` | Emulator Docker image (built locally; see below).        |
| `PACKAGE`         | *(auto-detect)*    | Target package. Empty → read from the base APK with `aapt`.    |
| `APK_DIR`         | `apks`             | Directory holding the APK(s) to install.                       |
| `BASE_APK`        | `base.apk`         | Base APK used for package auto-detection.                      |
| `RUNTIME_DIR`     | `../app_runtime`   | Sibling dir for generated output; mounted at `/runtime`.       |
| `EMULATOR_SERIAL` | `emulator:5555`    | How the toolbox addresses the emulator over ADB.               |
| `FRIDA_SCRIPT`    | `frida/bypass.js`  | Instrumentation script run by `make frida-run` / `frida-log`.  |

Check what package was resolved:

```bash
make print-package
```

## Emulator image

The emulator always runs **inside a container** (`make up`). The only thing that
is not pulled from a registry is the image itself: Google used to host prebuilt
emulator containers, but that public registry
(`us-docker.pkg.dev/android-emulator-268719/...`) **stops at API 30 (Android 11)
and is no longer updated**. Apps with a higher `minSdkVersion` fail to install
there with `INSTALL_FAILED_OLDER_SDK` (thank you for making my life harder btw 👋).

So the image is **built once** from official Google system images using
[emu-docker](https://github.com/google/android-emulator-container-scripts), then
pushed to a registry and pulled like any other container image.

### Choosing the system image: x86_64 (default) vs arm64

> [!WARNING]
> TL;DR for this. Basically, to save you the trouble, only run ARM64 when you actually have the silicon for it. In older SDK versions, a usual x86_64 OS image was equipped with ARM-to-x86 translation for installed applications on the fly, but it's deprecated for newer images.
> In your APK split, try to retrieve the x86_64 version whenever possible, or try to install the application directly from the emulator (you will need a Google account for this).

The default is a **fast x86_64** image (`emulator:33-google-x64`, Android 13,
KVM-accelerated). This is the preferred path for almost everything, **including
apps whose APK set you were given as arm64** — because most Play Store apps also
publish an `x86_64` ABI split, and `base.apk` / density splits are ABI-neutral.
Install the app's **`split_config.x86_64.apk`** (instead of `arm64_v8a`) and it
runs natively. See [Installing an arm64-only app set](#installing-an-arm64-only-app-set).

Why not just run an arm64 image on this x86_64 host? Two independent walls:

| Approach on an x86_64 host        | Result                                                         |
| --------------------------------- | -------------------------------------------------------------- |
| `x86_64` image + ARM translation  | ARM-to-x86 translation was **dropped after API 31**. API ≥ 32 `x86_64` images are x86_64-only. |
| Real `arm64-v8a` image            | The emulator **refuses** it: *"Avd's CPU Architecture 'arm64' is not supported by the QEMU2 emulator on x86_64 host."* |

So an app that is **arm64-only** (no x86_64 split anywhere) **and** has
`minSdkVersion ≥ 32` cannot run on an x86_64 host at all — you need real arm64
silicon (a physical device over ADB, an Apple Silicon Mac, or an arm64 box with
`/dev/kvm`). A *cloud* arm VM usually won't help: the emulator needs
`/dev/kvm`, which cloud VMs rarely expose.

### Build once

```bash
make build-emulator        # default: x86_64 API 33, ~1.7GB download
```

Needs `python3`, `git`, `curl`, and Docker; it clones emu-docker into a temp dir,
creates a Python venv, accepts the Android SDK licenses, downloads the system
image + emulator, builds the image, and re-tags it to `EMULATOR_LOCAL_TAG`.
It builds under `/var/tmp` by default (a small `/tmp` tmpfs overflows mid-build);
override with `BUILD_TMPDIR=` if needed.

Build a different image (override the script's env vars; keep `EMULATOR_LOCAL_TAG`
in `config.mk` in sync with `IMAGE_TAG`):

```bash
# A different x86_64 API level. Codenames: S=31/32, T=33, U=34, V=35.
IMAGE_TAG=34-google-x64 IMAGE_SELECTOR='U google_apis x86_64$' \
  make build-emulator

# A real arm64 image -- ONLY usable on an arm64 host (fetch its zip by URL):
IMAGE_TAG=33-google-arm64 \
IMAGE_ZIP_URL='https://dl.google.com/android/repository/sys-img/google_apis/arm64-v8a-33_r17.zip' \
  make build-emulator
```

### Push once, pull everywhere

To avoid every machine rebuilding, push the built image to a registry and point
`EMULATOR_IMAGE` at it. Set in `config.mk`:

```make
EMULATOR_IMAGE ?= ghcr.io/<you>/panappticon-emulator:33-google-x64
```

Then:

```bash
docker login ghcr.io       # or your registry
make push-emulator         # tags the local build as EMULATOR_IMAGE and pushes it
```

On any other machine, no build is needed — `make up` pulls `EMULATOR_IMAGE` from
the registry (or run `make pull-emulator` explicitly).

> **Licensing note.** The built image bundles Google's Android emulator and
> system-image binaries, whose SDK terms restrict redistribution. Push to a
> **private** registry/repository (private GHCR package, private Docker Hub repo,
> or an internal registry) rather than a public one.

### Verify ARM support

After booting, confirm the emulator can run your app's ABI:

```bash
make up
make verify   # reports supported ABIs, ARM support, and the installed app's ABI
```

### Installing an arm64-only app set

If you were handed a split-APK set containing `split_config.arm64_v8a.apk`,
installing it on the x86_64 emulator fails with `INSTALL_FAILED_NO_MATCHING_ABIS`.
You almost never need an arm64 emulator for this — just get the app's **x86_64**
split for the **same version** and swap it in:

1. From APKMirror/APKPure (per-ABI bundles), or by letting the Play Store deliver
   it on a `google_apis_playstore` x86_64 image, obtain `split_config.x86_64.apk`.
2. In `apks/`, keep the ABI-neutral `base.apk` and density split, delete
   `split_config.arm64_v8a.apk`, and add `split_config.x86_64.apk`. All splits
   must share one `versionCode`.
3. `make install-app`.

Only if no x86_64 split exists *anywhere* and `minSdkVersion ≥ 32` do you need
real arm64 silicon (see the table above).

### Acquiring the x86_64 build from Google Play (forensic)

To get the authentic x86_64 splits from a *proper source* (Google's CDN,
developer-signed), install the app from the genuine Play Store on an x86_64
`google_apis_playstore` emulator, then pull the splits. The Play "Source Stamp"
in the pulled APKs is cryptographic proof they came from Google Play.

```bash
# 1. Build a Play-enabled x86_64 image (once):
IMAGE_TAG=33-google-playstore-x64 IMAGE_SELECTOR='T google_apis_playstore x86_64$' \
  BUILD_TMPDIR=/var/tmp make build-emulator

# 2. Run it as a standalone acquisition emulator. The flags matter:
#    -feature -Vulkan   avoids a qemu segfault (exit 139) under Play Services load
#    -dns-server ...     works around a virtio-wifi "no default route" case
docker run -d --name panapp-play --device /dev/kvm \
  -e ADBKEY="$(cat ~/.android/adbkey)" \
  -e EMULATOR_PARAMS="-dns-server 8.8.8.8,8.8.4.4 -feature -Vulkan" \
  -p 5555:5555 -p 8554:8554 emulator:33-google-playstore-x64

# 3. scrcpy -s localhost:5555 --no-audio
# If you want emulator audio, just trim the '--no-audio' from the command. It's there as a safety measure, since it can be buggy depending on the emulator image being used.
#    Sign into a THROWAWAY Google account, install the app from Play.

# 4. Pull the splits with a provenance manifest (SHA-256s + apksigner cert):
scripts/acquire-splits.sh com.duolingo apks localhost:5555

# 5. Tear down, then run the app on the rootable analysis lab:
docker rm -f panapp-play
make setup
```

Note: Play serves only the *current* version; for an exact older `versionCode`
use an archive (APKMirror) and verify the signing certificate instead. The
`google_apis_playstore` image is **not rootable**, so it is only an acquisition
vehicle — Frida runs on the rootable `google_apis` analysis image.

## Repository layout

```text
panAPPticon/
├── compose.yaml          # Emulator and toolbox services
├── Dockerfile.toolbox    # Analysis tools (adb, Frida, frida-tools, JADX, aapt)
├── config.mk             # App-specific configuration (edit this)
├── Makefile              # Setup and common commands
├── scripts/
│   ├── build-emulator-image.sh  # Build a newer emulator image via emu-docker
│   ├── acquire-splits.sh # Pull an app's splits + provenance manifest (forensic)
│   ├── frida-setup.sh    # Download + start the matching Frida server
│   └── verify-env.sh     # Environment checks
├── frida/
│   └── bypass.js         # Generic root/emulator/TLS-pinning/debug bypasses + tracer
└── apks/                 # Locally supplied APK(s) -- git-ignored, not committed
```

The four typical split APK files, placed in `apks/`:

```text
base.apk
split_config.<abi>.apk        # e.g. arm64_v8a
split_config.<lang>.apk       # e.g. en
split_config.<density>.apk    # e.g. xxhdpi
```

A single `base.apk` on its own is also fine — `make install-app` installs
every `*.apk` in `apks/` together with `adb install-multiple`.

The sibling `../app_runtime/` directory is mounted at `/runtime` inside the
toolbox and holds generated output (logcat captures, Frida logs, DEX/ZIP dumps,
JADX output). Run `make runtime-dirs` to create its subdirectories. It is not
part of this repository.

## Architecture

```text
Host
├── Docker / KVM
├── optional scrcpy
└── Docker Compose
    ├── emulator   (locally built; default arm64-v8a API 33 — see "Emulator image")
    └── toolbox    (adb, Frida, frida-tools, JADX, aapt, project scripts)
```

The emulator image is built locally (the default is a real `arm64-v8a` Android 13
image). The repository is bind-mounted into the toolbox at `/workspace`, so
anything written under `/workspace` appears directly in the host checkout. See
[Emulator image](#emulator-image) for the x86_64-vs-arm64 tradeoff and how to
build a different image.

## Common commands

```bash
make up            # Start the lab (emulator + toolbox), wait for health, connect ADB
make down          # Stop the lab
make status        # Container status
make shell         # Shell inside the toolbox
make install-app   # (Re)install the APK(s) from apks/
make setup-frida   # Download/start the matching Frida server on the device
make verify        # Verify the environment
make get-ui        # Mirror the emulator screen (needs host scrcpy)
```

Run and observe the target app:

```bash
make launch-app    # Launch it
make kill-app      # Force-stop it
make app-logs      # Stream its logcat
make capture-app   # Capture its logcat to a file under RUNTIME_DIR
make frida-run     # Launch it under Frida with FRIDA_SCRIPT
make frida-log     # frida-run, teeing output to a timestamped log file
```

`make help` lists everything.

## Frida

Frida client tools run inside the toolbox; the Frida server runs on the device
at `/data/local/tmp/custom_loader`. `scripts/frida-setup.sh` detects the device
ABI, downloads the matching server for the installed Frida version, and starts
it. Client and server versions are kept matched (pinned via `FRIDA_VERSION` in
[`Dockerfile.toolbox`](Dockerfile.toolbox)).

Verify Frida can see the app:

```bash
docker compose exec toolbox frida-ps -Uai
```

[`frida/bypass.js`](frida/bypass.js) provides reusable root/emulator/TLS-pinning/
debugger bypasses, surfaces the app's own `android.util.Log` output, and includes
an optional method tracer. To trace the app's own classes, set `TRACE = true` and
`TRACE_INCLUDE = ["<your.package.>"]` at the top of that file.

## JADX

JADX is installed in the toolbox image:

```bash
docker compose exec toolbox jadx \
  -d /runtime/jadx-output \
  /workspace/apks/base.apk
```

## Notes for Fedora / SELinux

The toolbox mounts the repository with `.:/workspace:z` and the runtime dir with
`../app_runtime:/runtime:Z`. The SELinux label option lets the containers access
the bind mounts. See
[Docker's SELinux bind-mount documentation](https://docs.docker.com/engine/storage/bind-mounts/#configure-the-selinux-label).

Without it, `make setup` can fail with a `Permission denied` on the APKs even
when they are world-readable, because SELinux also checks the mount labels.

After changing mount options, recreate only the toolbox so the running emulator
(whose `/data` lives in tmpfs) keeps its state:

```bash
docker compose up -d --no-deps --force-recreate toolbox
make setup
```

The Android emulator container may also need a narrow local SELinux policy
(QEMU `execheap`). If the emulator exits with code `139`, inspect recent AVC
denials with `sudo ausearch -m AVC,USER_AVC -ts recent`. Do **not** globally
disable SELinux.

## Scope

This environment is intended for **local, authorized** security research and
education. Analyse only applications you are permitted to test, and do not
interact with production services or remote infrastructure unless that is
explicitly within your project scope. No containers are started and no tests run
merely by viewing this repository or running `make help`.

## Future Features
Ability to choose between rooted and non-rooted images for testing and logging (Rooted and Non-rooted emulators represent separate images to be downloaded)

## Optional observability stack

A small, **separate** compose project ([`compose.observability.yaml`](compose.observability.yaml))
that provides the **independent, server-side time anchor** the on-device acquisition cannot:
it polls the *public* Duolingo profile endpoint on a schedule and records every response —
crucially the server `Date` header plus the public fields (`streak`, `totalXp`, `streakEnd`,
`hasRecentActivity15`) — into Postgres, with Grafana for visualisation. It has its own
lifecycle on purpose: the analysis lab (`compose.yaml`, emulator + toolbox) is heavy and runs
only during sessions, whereas this stack is meant to run **persistently** for multi-week
collection.

```
┌─ poller ──────────┐   polls https://www.duolingo.com/2017-06-30/users?username=…
│ python/duopoll.py │──────────────┐   (your own test accounts only; UA declares research)
└───────────────────┘              ▼
                          ┌─ db (postgres:16) ─┐        ┌─ grafana ─┐
                          │  table: polls      │◀───────│ dashboards │
                          │  TIMESTAMPTZ = UTC │        └───────────┘
                          └────────────────────┘
```

Three services:

- **`db`** — `postgres:16-alpine`, the poll store. Schema + seed in
  [`db/init/`](db/init) run once on first boot (`00_schema.sql`, `10_seed.sql`). The `polls`
  table keys every row by `sent_utc` / `server_date_utc` (both `TIMESTAMPTZ`, stored **UTC**;
  Grafana only *renders* in the browser's local zone). Bound to `127.0.0.1:5432`.
- **`grafana`** — `grafana/grafana:11.3.0`, provisioned datasource + dashboards from
  [`grafana/`](grafana). At `http://localhost:3000` (admin creds in `.env`).
- **`poller`** — [`python/duopoll.py`](python/duopoll.py) as a long-lived sidecar
  (`restart: unless-stopped` is the supervisor; its own loop is the scheduler). Targets and
  cadence come from `.env` (`POLL_TARGETS`, `POLL_INTERVAL`, `POLL_JITTER`); `--only-changes`
  keeps the table lean. Connects to `db:5432` over the compose network; the password is passed
  via `PGPASSWORD` so it stays out of `docker inspect`.

```bash
make obs-up        # start Postgres + Grafana + poller (regenerates the seed first)
make obs-down      # stop them (named volumes survive)
make obs-reset     # stop AND wipe the DB/Grafana volumes
make obs-status    # container status
make obs-logs      # follow all three; `make grafana-logs` for just Grafana
make snapshot      # regenerate db/init/10_seed.sql from the SQLite snapshot

make poll-user POLL_USER=<username>   # one-shot manual poll (server Date + public fields)
```

Config/credentials come from the project `.env` (copy `.env.example` and **change the
passwords**); `obs-up` creates one from the example if absent. Both services bind to
**loopback only**, and the stack pins its own subnet (`172.31.242.0/24`) so a host nftables
`forward` chain can allowlist exactly the poller's egress.

> [!NOTE]
> Why it matters for the forensics work: the on-device clock is itself the thing under test, so
> a timestamp read from the device can never self-validate. The poller's `server_date_utc` is an
> **external** clock — comparing the client-recorded `lastStreakUpdatedDateTime` against it is
> what makes a rolled-back device clock detectable. In the time-manipulation scenarios this stack
> caught a clock-back from the **public endpoint alone** (XP rose while `hasRecentActivity15`
> stayed false). See [`findings/`](findings) for the full evaluation. Poll **only your own test
> accounts**.