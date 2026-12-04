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
	@scrcpy -s localhost:5555 --no-audio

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
