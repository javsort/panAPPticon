# Why the current emulator can't run a signed-in Duolingo

_Last updated: 2026-12-03_

## TL;DR

Duolingo **installs and launches fine** on the current emulator. What fails is
**Google sign-in** (and any Google Play Integrity / Play Services flow), because
the emulator image ships an **outdated Google Play Services and no Play Store**,
and a **rooted** image can't be Play-certified. Reinstalling the Duolingo APK does
**not** fix this — the problem is in Google's components, not the app.

## The setup

- **Image:** `google_apis` x86_64, API 33 (Android 13), built via `emu-docker`
  (see `scripts/build-emulator-image.sh`, selector `T google_apis x86_64`).
- **Rootable:** yes — this is why the lab uses it (frida-server needs root).
- **Google Play Services (`com.google.android.gms`):** present, `versionCode=231818047` (v23.18).
- **Google Play Store (`com.android.vending`):** **not present.** `google_apis`
  images ship GMS but no store; only `google_apis_playstore` images include it.
- **Internet:** working (ICMP + DNS to google.com succeed from inside the guest).

## The evidence (logcat: `com.duolingo-20261130-135014.log`)

The app process (`com.duolingo`, pid 8040) started, rendered UI, and ran for
~3.5 minutes with **no crash, no `FATAL`, no `INSTALL_FAILED`**. The failures are
all environmental:

| Line | Message | Meaning |
|------|---------|---------|
| 262 | `GooglePlayServicesUtil: Google Play services out of date for com.duolingo. Requires 252400000 but found 231818047` | GMS is **v23.18**, Duolingo needs **≥ v25.24**. |
| 263 | `ConnectionResult{statusCode=SERVICE_VERSION_UPDATE_REQUIRED}` | App can't use Play Services until GMS updates. |
| 129–132 / 331–334 | `Play Integrity … CANNOT_BIND_TO_SERVICE … "old Play Store version installed"` | No/old Play Store → Integrity API can't bind. |
| 272–275 | `androidx.credentials.playservices … CredentialProviderBeginSignInController.fromGmsException` | The **Google sign-in** path fails for the same reason. |
| 43 | `InstallTracker … referrer FEATURE_NOT_SUPPORTED` | Install-referrer needs the Play Store. |

## Root cause

1. **GMS is too old.** On a `google_apis` image, Play Services is frozen at
   whatever shipped in the system image (v23.18 here). It can't self-update
   because there's **no Play Store** to update it, and Duolingo hard-requires a
   newer version.
2. **No Play Store.** So there's no way to install/update Google components the
   normal way, and no store account flow.
3. **Google sign-in requires a *certified* device.** Even if we hand-install a
   Play Store and newer GMS, Google account sign-in checks Play Protect
   certification. A rooted / hand-modified `google_apis` emulator is **not
   certified**, so Google refuses the login ("device isn't certified"). The only
   workaround (registering the GSF Android ID at `google.com/android/uncertified`)
   is unreliable on API 33.

## The fundamental tension

| Requirement | Needs | Conflicts with |
|-------------|-------|----------------|
| frida-server (dynamic analysis) | `adb root` → `google_apis` image | — |
| Google sign-in + current GMS | certified device → `google_apis_playstore` image | not rootable, so no frida-server |

You generally **cannot have guaranteed Google sign-in *and* adb-root on the same
emulator.** That is the core reason this image "doesn't work" for a signed-in
session.

## Directions (to decide on the next branch)

- **Play image + frida-gadget:** run `google_apis_playstore` (sign-in + GMS
  auto-update work out of the box); instrument via frida-gadget (patch the APK)
  instead of frida-server. No root needed.
- **Keep this image, add Play manually:** `adb root` + `-writable-system`, push
  Phonesky/GMS into `/system`, update Play Services, register GSF ID as certified.
  Keeps root, but sign-in may still fail certification and changes are wiped on
  container recreate.
- **Two-emulator split:** sign in / capture on the Play image, do rooted Frida
  analysis on `google_apis` (the README's documented acquisition model). A live
  signed-in session doesn't transfer cleanly between them.

_Not yet decided — see the next branch._
