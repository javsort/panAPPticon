include config.mk

# Make EMULATOR_IMAGE visible to `docker compose` (compose.yaml interpolates it).
export EMULATOR_IMAGE

# Toolbox / ADB plumbing derived from config.mk
TOOLBOX := docker compose exec -T toolbox
ADB     := $(TOOLBOX) adb -s $(EMULATOR_SERIAL)

# Observability stack (Postgres + Grafana) -- a separate compose project so it
# has its own lifecycle, independent of the emulator/toolbox lab.
COMPOSE_OBS := docker compose -f compose.observability.yaml

# Resolve the target package: an explicit PACKAGE wins; otherwise read it from
# the base APK via aapt inside the toolbox. The shell call only runs when PKG is
# actually expanded (install/launch/verify/... ), not for `make help`.
PKG = $(if $(strip $(PACKAGE)),$(strip $(PACKAGE)),$(shell $(TOOLBOX) sh -c "aapt dump badging /workspace/$(APK_DIR)/$(BASE_APK) 2>/dev/null" | sed -n "s/.*package: name='\([^']*\)'.*/\1/p"))

.DEFAULT_GOAL := help

.PHONY: help setup up down connect status shell verify runtime-dirs clear-logs
.PHONY: install-app print-package setup-frida build-emulator push-emulator pull-emulator
.PHONY: get-ui emulator-logs toolbox-logs app-logs capture-app
.PHONY: launch-app kill-app frida-run frida-log
.PHONY: device-state acquire capture-utc diff-dumps poll-user capture-queue
.PHONY: set-clock set-tz reset-time
.PHONY: obs-up obs-down obs-reset obs-status obs-logs grafana-logs db-logs db-shell snapshot

help:
	@echo "panAPPticon -- containerized Android app analysis lab"
	@echo
	@echo "Setup:"
	@echo "  build-emulator - Build the emulator image locally ($(EMULATOR_LOCAL_TAG)) via emu-docker"
	@echo "  push-emulator  - Tag + push the built image to EMULATOR_IMAGE's registry"
	@echo "  pull-emulator  - Pull EMULATOR_IMAGE from its registry"
	@echo "  setup          - One-shot: start lab, install APK(s), set up Frida, verify"
	@echo "  up             - Start the containerized lab (emulator + toolbox)"
	@echo "  down           - Stop the containerized lab"
	@echo "  connect        - Connect the emulator over ADB (toolbox + host)"
	@echo "  install-app    - Install every APK in \$$(APK_DIR) ($(APK_DIR))"
	@echo "  setup-frida    - Download/start the matching Frida server on the device"
	@echo "  verify         - Verify the environment"
	@echo "  runtime-dirs   - Create runtime output directories"
	@echo
	@echo "Inspect:"
	@echo "  status         - Show container status"
	@echo "  shell          - Open a shell in the toolbox"
	@echo "  print-package  - Show the resolved target package"
	@echo "  get-ui         - Mirror the emulator screen (host scrcpy)"
	@echo "  clear-logs     - Clear logcat"
	@echo
	@echo "Run / observe the target app:"
	@echo "  launch-app     - Launch the target app"
	@echo "  kill-app       - Force-stop the target app"
	@echo "  app-logs       - Stream logcat for the target app"
	@echo "  capture-app    - Capture target-app logcat to a file under \$$(RUNTIME_DIR)"
	@echo "  frida-run      - Launch the app under Frida with \$$(FRIDA_SCRIPT)"
	@echo "  frida-log      - frida-run, teeing output to a timestamped log file"
	@echo "  emulator-logs  - Follow emulator container logs"
	@echo "  toolbox-logs   - Follow toolbox container logs"
	@echo
	@echo "Scenario capture (forensic runs):"
	@echo "  device-state   - Show device clock / timezone / auto-time vs host (skew check)"
	@echo "  acquire        - Snapshot the app sandbox to \$$(RUNTIME_DIR)/dumps (LABEL=... to tag)"
	@echo "  capture-utc    - Full-window UTC logcat (main+crash+events) to a file (LABEL=...)"
	@echo "  diff-dumps     - Diff the two newest dumps through DIFF_NOISE (A=/B= to pin)"
	@echo "  capture-queue  - Carve the outbound sync queue (bodies + streak datetime) from a dump (DUMP=... to pin)"
	@echo "  poll-user      - Poll the public profile for a server time anchor (POLL_USER=$(POLL_USER))"
	@echo "  set-clock      - Offset device clock off true time for P2 (CLOCK_OFFSET='-1 hour')"
	@echo "  set-tz         - Change device timezone for P4, clock intact (ZONE=Etc/GMT+1)"
	@echo "  reset-time     - Restore honest clock + GMT timezone (run between scenario runs)"
	@echo
	@echo "Observability (Postgres + Grafana -- separate stack):"
	@echo "  obs-up         - Start Postgres + Grafana (Grafana on :3000 by default)"
	@echo "  obs-down       - Stop the stack (data survives in volumes)"
	@echo "  obs-reset      - Stop AND wipe DB/Grafana volumes (re-imports snapshot next up)"
	@echo "  obs-status     - Show observability container status"
	@echo "  obs-logs       - Follow Postgres + Grafana logs"
	@echo "  grafana-logs   - Follow Grafana logs       db-logs - Follow Postgres logs"
	@echo "  db-shell       - Open psql in the Postgres container"
	@echo "  snapshot       - Regenerate db/init/10_seed.sql from db/snap.db"
	@echo
	@echo "Config (override on the command line or in config.mk):"
	@echo "  EMULATOR_IMAGE=$(EMULATOR_IMAGE)"
	@echo "  PACKAGE=$(if $(strip $(PACKAGE)),$(PACKAGE),<auto-detect from $(APK_DIR)/$(BASE_APK)>)"
	@echo "  APK_DIR=$(APK_DIR)  RUNTIME_DIR=$(RUNTIME_DIR)  FRIDA_SCRIPT=$(FRIDA_SCRIPT)"

# ---------------------------------------------------------------------------
# Emulator image: build once, push to a registry, pull everywhere.
# (Google's prebuilt images stop at API 30, so we build our own.)
# ---------------------------------------------------------------------------
build-emulator:
	@IMAGE_TAG="$(patsubst emulator:%,%,$(EMULATOR_LOCAL_TAG))" \
		./scripts/build-emulator-image.sh

push-emulator:
	@if [ "$(EMULATOR_IMAGE)" = "$(EMULATOR_LOCAL_TAG)" ]; then \
		echo "[!] EMULATOR_IMAGE equals the local tag ($(EMULATOR_LOCAL_TAG))."; \
		echo "    Set EMULATOR_IMAGE to a registry path in config.mk first,"; \
		echo "    e.g. ghcr.io/<you>/panappticon-emulator:33-google-x64, then 'docker login'."; \
		exit 1; \
	fi
	@echo "[+] Tagging $(EMULATOR_LOCAL_TAG) -> $(EMULATOR_IMAGE)"
	@docker tag $(EMULATOR_LOCAL_TAG) $(EMULATOR_IMAGE)
	@echo "[+] Pushing $(EMULATOR_IMAGE) (make sure you ran 'docker login')..."
	@docker push $(EMULATOR_IMAGE)
	@echo "[+] Pushed. Other machines now get it with 'make up' (or 'make pull-emulator')."

pull-emulator:
	@echo "[+] Pulling $(EMULATOR_IMAGE)..."
	@docker pull $(EMULATOR_IMAGE)

# ---------------------------------------------------------------------------
# Lifecycle
# ---------------------------------------------------------------------------
setup: runtime-dirs
	@$(MAKE) up
	@$(MAKE) install-app
	@$(MAKE) setup-frida
	@$(MAKE) verify
	@echo
	@echo "[+] Environment ready."

up:
	@echo "[+] Starting containerized lab..."
	@docker compose up -d
	@echo "[+] Waiting for emulator health..."
	@until [ "$$(docker inspect -f '{{.State.Health.Status}}' $$(docker compose ps -q emulator) 2>/dev/null)" = "healthy" ]; do \
		sleep 2; \
	done
	@$(MAKE) connect
	@echo "[+] Lab ready."

connect:
	@echo "[+] Connecting toolbox ADB..."
	@docker compose exec -T toolbox adb connect $(EMULATOR_SERIAL) >/dev/null
	@echo "[+] Connecting host ADB..."
	@adb connect localhost:5555
	@adb devices
	@echo "[+] ADB connected."

down:
	@echo "[+] Stopping lab..."
	@docker compose down

status:
	@docker compose ps

shell:
	@docker compose exec toolbox bash

# ---------------------------------------------------------------------------
# App install (single APK or split APKs -- every *.apk in APK_DIR)
# ---------------------------------------------------------------------------
install-app:
	@echo "[+] Installing APK(s) from $(APK_DIR)/ ..."
	@$(TOOLBOX) sh -c 'set -e; \
		apks=$$(ls /workspace/$(APK_DIR)/*.apk 2>/dev/null); \
		if [ -z "$$apks" ]; then \
			echo "[!] No APKs found in $(APK_DIR)/. Drop base.apk (and any split_config.*.apk) there." >&2; \
			exit 1; \
		fi; \
		echo "[+] Installing:"; for a in $$apks; do echo "      $$a"; done; \
		adb -s $(EMULATOR_SERIAL) install-multiple -r $$apks'

print-package:
	@echo "$(PKG)"

setup-frida:
	@echo "[+] Setting up Frida..."
	@$(TOOLBOX) ./scripts/frida-setup.sh

verify:
	@echo "[+] Verifying environment..."
	@$(TOOLBOX) ./scripts/verify-env.sh "$(PKG)"

# ---------------------------------------------------------------------------
# Runtime output + logs
# ---------------------------------------------------------------------------
runtime-dirs:
	@mkdir -p $(RUNTIME_DIR)/logcat
	@mkdir -p $(RUNTIME_DIR)/frida
	@mkdir -p $(RUNTIME_DIR)/dumps
	@mkdir -p $(RUNTIME_DIR)/jadx-output

clear-logs:
	@$(ADB) logcat -c

# ---------------------------------------------------------------------------
# Interaction (lab must be running)
# ---------------------------------------------------------------------------
get-ui:
	@echo "[+] Mirroring emulator screen..."
	@scrcpy -s localhost:5555

get-ui-server:
	@echo "[+] Mirroring emulator screen (server only)..."
	@scrcpy -s 145.100.104.236:5555 --no-audio

emulator-logs:
	@echo "[+] Following emulator logs..."
	@docker compose logs -f emulator

toolbox-logs:
	@echo "[+] Following toolbox logs..."
	@docker compose logs -f toolbox

launch-app:
	@$(TOOLBOX) sh -lc 'PKG="$(PKG)"; S="$(EMULATOR_SERIAL)"; \
		if ! adb -s "$$S" shell pm path "$$PKG" >/dev/null 2>&1; then \
			echo "[!] $$PKG is not installed."; \
			echo "    The emulator /data is on a persistent volume (emulator-data), so it"; \
			echo "    survives restarts; only 'docker compose down -v' wipes the app + Frida."; \
			echo "    Run: make install-app   (then make setup-frida), or make setup."; \
			exit 1; \
		fi; \
		CMP=$$(adb -s "$$S" shell cmd package resolve-activity --brief -c android.intent.category.LAUNCHER "$$PKG" | tr -d "\r" | tail -1); \
		if echo "$$CMP" | grep -q "/"; then \
			echo "[+] Launching $$CMP"; \
			adb -s "$$S" shell am start -n "$$CMP"; \
		else \
			echo "[+] Launching $$PKG (monkey fallback)"; \
			adb -s "$$S" shell monkey -p "$$PKG" -c android.intent.category.LAUNCHER 1; \
		fi'

kill-app:
	@echo "[+] Force-stopping $(PKG)..."
	@$(ADB) shell am force-stop $(PKG)

app-logs:
	@echo "[+] Streaming logcat for $(PKG)..."
	@$(TOOLBOX) sh -lc 'PKG="$(PKG)"; \
		PID=$$(adb -s $(EMULATOR_SERIAL) shell pidof "$$PKG" | tr -d "\r"); \
		echo "[+] $$PKG PID: $$PID"; \
		adb -s $(EMULATOR_SERIAL) logcat --pid="$$PID" -v threadtime'

capture-app: runtime-dirs
	@$(TOOLBOX) sh -lc 'PKG="$(PKG)"; \
		PID=$$(adb -s $(EMULATOR_SERIAL) shell pidof "$$PKG" | tr -d "\r"); \
		FILE=/runtime/logcat/$$PKG-$$(date +%Y%m%d-%H%M%S).log; \
		echo "[+] Writing to $$FILE"; \
		adb -s $(EMULATOR_SERIAL) logcat --pid="$$PID" -v threadtime | tee "$$FILE"'

frida-run:
	@echo "[+] Launching $(PKG) under Frida with $(FRIDA_SCRIPT)..."
	@$(TOOLBOX) frida -U -f $(PKG) -l /workspace/$(FRIDA_SCRIPT)

frida-log: runtime-dirs
	@echo "[+] Launching $(PKG) under Frida (logging to $(RUNTIME_DIR)/frida)..."
	@LOGFILE="$(RUNTIME_DIR)/frida/frida-$$(date +%Y%m%d-%H%M%S).log"; \
		docker compose exec -T toolbox frida -U -f $(PKG) \
		-l /workspace/$(FRIDA_SCRIPT) 2>&1 | tee "$$LOGFILE"

# ---------------------------------------------------------------------------
# Scenario capture: reusable steps for the forensic runs (baseline + P1..P5).
# All device-side; host-side value extraction stays a separate step because the
# pulled files are root-owned -- but `acquire` chmods the copy world-readable so
# that step no longer needs sudo.
# ---------------------------------------------------------------------------

# Device clock / timezone / auto-time, next to host time -- the skew check.
device-state:
	@$(TOOLBOX) sh -lc 'S="$(EMULATOR_SERIAL)"; \
		echo "host_utc       : $$(date -u)"; \
		echo "device_utc     : $$(adb -s $$S shell date -u | tr -d "\r")"; \
		echo "device_epoch   : $$(adb -s $$S shell date -u +%s | tr -d "\r")"; \
		echo "auto_time      : $$(adb -s $$S shell settings get global auto_time | tr -d "\r")"; \
		echo "auto_time_zone : $$(adb -s $$S shell settings get global auto_time_zone | tr -d "\r")"; \
		echo "timezone       : $$(adb -s $$S shell getprop persist.sys.timezone | tr -d "\r")"'

# Snapshot the app sandbox: listing + sha256 manifest + a full pull.
# `make acquire LABEL=p1-before` tags the dump dir. The pulled copy is chmodded
# world-readable so later jq/sqlite reads need no sudo (the sha256 manifest is
# taken from the device, before the chmod, so provenance is unaffected).
acquire: runtime-dirs
	@$(TOOLBOX) sh -lc 'set -e; PKG="$(PKG)"; S="$(EMULATOR_SERIAL)"; \
		adb -s "$$S" root >/dev/null 2>&1 || true; adb -s "$$S" wait-for-device >/dev/null 2>&1 || true; \
		L="$(if $(strip $(LABEL)),$(strip $(LABEL))-,)"; \
		D=/runtime/dumps/$(DUMP_PREFIX)-$${L}$$(date -u +%Y%m%d-%H%M%S); mkdir -p "$$D"; \
		echo "[+] Acquiring $$PKG -> $$D"; \
		adb -s "$$S" shell "ls -laR /data/data/$$PKG" > "$$D/listing.txt"; \
		adb -s "$$S" shell "find /data/data/$$PKG -type f -exec sha256sum {} +" > "$$D/sha256.txt"; \
		adb -s "$$S" pull -a /data/data/$$PKG "$$D/data" >/dev/null; \
		chmod -R a+rX "$$D" 2>/dev/null || true; \
		echo "[+] Done: $$D ($$(wc -l < "$$D/sha256.txt") files)"'

# Full-window logcat in UTC (main+crash+events), NOT pid-filtered, so app launch
# through post-lesson sync is all in frame. Ctrl-C to stop. `LABEL=...` tags it.
capture-utc: runtime-dirs
	@$(TOOLBOX) sh -lc 'PKG="$(PKG)"; S="$(EMULATOR_SERIAL)"; \
		L="$(if $(strip $(LABEL)),$(strip $(LABEL))-,)"; \
		F=/runtime/logcat/$$PKG-$${L}$$(date -u +%Y%m%d-%H%M%S)-UTC.log; \
		echo "[+] Capturing UTC logcat (main+crash+events) -> $$F   [Ctrl-C to stop]"; \
		adb -s "$$S" logcat -b main,crash,events -v threadtime,UTC | tee "$$F"'

# Diff the two newest dumps (or A=/B= to pin) through DIFF_NOISE, with the
# raw-resources lesson blobs filtered out -- the user-data change signal.
diff-dumps:
	@cd $(RUNTIME_DIR)/dumps; \
		A="$(if $(strip $(A)),$(strip $(A)),$$(ls -1dt $(DUMP_PREFIX)-*/ | sed -n 2p))"; \
		B="$(if $(strip $(B)),$(strip $(B)),$$(ls -1dt $(DUMP_PREFIX)-*/ | sed -n 1p))"; \
		A="$${A%/}"; B="$${B%/}"; \
		echo "[+] A(before)=$$A   B(after)=$$B"; \
		ta=$$(mktemp); tb=$$(mktemp); \
		grep -vE "$(DIFF_NOISE)" "$$A/sha256.txt" | grep -v raw-resources | awk '{print $$2,$$1}' | sort > "$$ta"; \
		grep -vE "$(DIFF_NOISE)" "$$B/sha256.txt" | grep -v raw-resources | awk '{print $$2,$$1}' | sort > "$$tb"; \
		diff "$$ta" "$$tb" || true; \
		rm -f "$$ta" "$$tb"

# Carve the outbound sync queue from a dump. Committed rows are usually empty (the
# POST flushes fast), but the WAL frames retain the request bodies + the
# xp-summaries update, incl. lastStreakUpdatedDateTime (time + zoneOffset) -- the
# time-anchor payload. Pin a dir with DUMP=<name>, else the newest. Counts run on a
# throwaway copy; the carve reads the PRISTINE -wal (sqlite RW would checkpoint it
# away), so the dump stays intact for re-runs. Needs host sqlite3 + strings.
capture-queue:
	@cd $(RUNTIME_DIR)/dumps; \
		D="$(if $(strip $(DUMP)),$(strip $(DUMP)),$$(ls -1dt $(DUMP_PREFIX)-*/ | sed -n 1p))"; \
		D="$${D%/}"; Q="$$D/data/databases"; \
		echo "[+] queue carve <- $$D"; \
		tmp=$$(mktemp -d); \
		for b in queued-requests pending-updates; do \
			[ -f "$$Q/$$b" ] || continue; \
			cp "$$Q/$$b"* "$$tmp/" 2>/dev/null; \
			echo "=== $$b committed rows (WAL-applied):"; \
			for t in $$(sqlite3 "$$tmp/$$b" "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'android_%';" 2>/dev/null); do \
				printf '    %-30s %s\n' "$$t" "$$(sqlite3 "$$tmp/$$b" "SELECT COUNT(*) FROM $$t;" 2>/dev/null)"; \
			done; \
		done; \
		rm -rf "$$tmp"; \
		echo "=== outbound requests (carved from pristine queued-requests-wal):"; \
		strings -n 4 "$$Q"/queued-requests-wal 2>/dev/null | grep -aE 'https?://|"experimentId"|"userId"' | sort -u | head -40; \
		echo "=== xp-summaries streak datetime (decoded from pristine pending-updates-wal):"; \
		python3 -I $(CURDIR)/scripts/decode-streak-dt.py "$$Q"/pending-updates-wal 2>/dev/null || \
		  strings -n 2 "$$Q"/pending-updates-wal 2>/dev/null | grep -aE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]|zoneOffset|lastStreakUpdatedDateTime' | sort -u | head -40

# Poll the public profile for the server-side time anchor (Date header) + streak.
poll-user:
	@H=$$(mktemp); J=$$(mktemp); \
		curl -sS -D "$$H" -o "$$J" \
			-H 'User-Agent: ccf-uva-duolingo-poller/1.0 (research on own test accounts)' \
			"$(POLL_ENDPOINT)$(POLL_USER)"; \
		echo "[+] $(POLL_USER)  server Date: $$(grep -i '^date:' "$$H" | tr -d '\r')"; \
		jq '.users[0]|{streak,totalXp,streakStart:.streakData.currentStreak.startDate,streakEnd:.streakData.currentStreak.endDate,active15:.hasRecentActivity15}' "$$J"; \
		rm -f "$$H" "$$J"

# Set the device clock off true time (P2). CLOCK_OFFSET is any `date -d` expression;
# default "-1 hour". Disables auto_time first. Revert with `make reset-time`.
set-clock:
	@$(TOOLBOX) sh -lc 'S="$(EMULATOR_SERIAL)"; adb -s $$S root >/dev/null 2>&1; \
		O="$(if $(strip $(CLOCK_OFFSET)),$(CLOCK_OFFSET),-1 hour)"; \
		adb -s $$S shell settings put global auto_time 0 >/dev/null; \
		T=$$(date -u -d "$$O" +%m%d%H%M%Y.%S); \
		adb -s $$S shell "date -u $$T" >/dev/null; \
		echo "[+] device clock ($$O) -> $$(adb -s $$S shell date -u | tr -d "\r")"'

# Set the device timezone (P4); the clock/instant is left untouched. ZONE default
# Etc/GMT+1 (= UTC-1; Etc/GMT-1 = UTC+1). Disables auto_time_zone. NOTE: on the
# emulator, re-enabling auto_time_zone does NOT restore the zone (no network tz
# provider) -- use `make reset-time`, which sets GMT explicitly.
set-tz:
	@$(TOOLBOX) sh -lc 'S="$(EMULATOR_SERIAL)"; adb -s $$S root >/dev/null 2>&1; \
		Z="$(if $(strip $(ZONE)),$(strip $(ZONE)),Etc/GMT+1)"; \
		adb -s $$S shell settings put global auto_time_zone 0 >/dev/null; \
		adb -s $$S shell service call alarm 3 s16 "$$Z" >/dev/null; \
		echo "[+] device timezone -> $$(adb -s $$S shell getprop persist.sys.timezone | tr -d "\r")"'

# Restore honest time between runs: set GMT explicitly (auto_time_zone alone will not
# on the emulator) and turn auto_time/auto_time_zone back on so the clock re-syncs.
reset-time:
	@$(TOOLBOX) sh -lc 'S="$(EMULATOR_SERIAL)"; adb -s $$S root >/dev/null 2>&1; \
		adb -s $$S shell service call alarm 3 s16 GMT >/dev/null; \
		adb -s $$S shell settings put global auto_time_zone 1 >/dev/null; \
		adb -s $$S shell settings put global auto_time 1 >/dev/null; \
		echo "[+] reset: tz=$$(adb -s $$S shell getprop persist.sys.timezone | tr -d "\r") auto_time=$$(adb -s $$S shell settings get global auto_time | tr -d "\r") auto_tz=$$(adb -s $$S shell settings get global auto_time_zone | tr -d "\r")"'

# ---------------------------------------------------------------------------
# Observability stack: Postgres (poll store) + Grafana.
# Separate compose project (compose.observability.yaml) with its own lifecycle.
# ---------------------------------------------------------------------------

# Regenerate the Postgres seed from the SQLite snapshot. Run before the FIRST
# `obs-up` (or after snap.db grows + `obs-reset`) to refresh imported data.
snapshot:
	@echo "[+] Exporting db/snap.db -> db/init/10_seed.sql ..."
	@python3 scripts/export-snapshot.py

obs-up: snapshot
	@if [ ! -f .env ]; then \
		echo "[!] No .env found -- copying .env.example (CHANGE THE PASSWORDS)."; \
		cp .env.example .env; \
	fi
	@echo "[+] Starting Postgres + Grafana + poller..."
	@$(COMPOSE_OBS) up -d --build
	@echo "[+] Waiting for Postgres health..."
	@until [ "$$($(COMPOSE_OBS) ps -q db | xargs -r docker inspect -f '{{.State.Health.Status}}' 2>/dev/null)" = "healthy" ]; do \
		sleep 2; \
	done
	@PORT=$$(grep -E '^GRAFANA_PORT=' .env 2>/dev/null | cut -d= -f2); PORT=$${PORT:-3000}; \
		echo "[+] Up. Grafana: http://localhost:$$PORT  (dashboard: panAPPticon / target activity)"

obs-down:
	@echo "[+] Stopping observability stack (volumes kept)..."
	@$(COMPOSE_OBS) down

obs-reset:
	@echo "[!] Stopping observability stack AND wiping DB/Grafana volumes..."
	@$(COMPOSE_OBS) down -v
	@echo "[+] Done. Next 'make obs-up' re-imports the snapshot from scratch."

obs-status:
	@$(COMPOSE_OBS) ps

obs-logs:
	@$(COMPOSE_OBS) logs -f

grafana-logs:
	@$(COMPOSE_OBS) logs -f grafana

db-logs:
	@$(COMPOSE_OBS) logs -f db

db-shell:
	@$(COMPOSE_OBS) exec db sh -lc 'psql -U "$$POSTGRES_USER" -d "$$POSTGRES_DB"'
