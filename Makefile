# Paths
LOCAL_DIR := $(shell pwd)
NIXOS_DIR := /etc/nixos

# Files to sync (explicit inclusion)
# TODO: Add other private-assets paths as needed
SYNC_PATHS := \
  flake.nix \
  flake.lock \
  hosts \
  modules \
  home \
  assets \
  private-assets/fonts \
  secrets

# Stock NixOS installers leave nix-command and flakes disabled.
# apply-host, build-host, and the other flake targets need both.
# Host configs enable the same features after the first switch.
export NIX_CONFIG := experimental-features = nix-command flakes

# Default Target
.DEFAULT_GOAL := help

# Check if TMPDIR exists and is accessible
ifeq ($(shell test -d "$(TMPDIR)" && echo yes || echo no),no)
  export TMPDIR := /tmp
endif

.PHONY: help check init-security scan-secrets check-all test test-observability demo rollback list-generations flake-update flake-restore apply-host sync-to-system reveal-secrets conceal init update add-private-assets add-gitops-veil snapshot-gitops check-unbound build-host postgres-package check-unbound-built prune-branches

help: ## Show this help message
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | \
	awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2}'

reveal-secrets: ## Reveal git-secret encrypted files
	@if command -v git-secret > /dev/null; then \
		if [ -f .gitsecret/paths/mapping.cfg ]; then \
			echo "Revealing secrets..."; \
			git secret reveal -f; \
			echo "Setting secure permissions on revealed files..."; \
			while IFS= read -r file; do \
				if [ -f "$$file" ] && [[ ! "$$file" =~ \.secret$$ ]]; then \
					sudo chmod 600 "$$file"; \
					echo "Set 600 permissions for $$file"; \
				fi; \
			done < <(find secrets -type f -not -name "*.secret"); \
		else \
			echo "No git-secret files found."; \
		fi \
	else \
		echo "git-secret not installed. Skipping secret revelation."; \
	fi

conceal: ## Remove revealed plaintexts from secrets/ (keeps .secret ciphertexts; skips orphan plaintexts)
	@if [ ! -d secrets ]; then \
		echo "No secrets/ directory; nothing to conceal."; \
	else \
		echo "Concealing revealed plaintexts in secrets/..."; \
		removed=0; skipped=0; \
		while IFS= read -r file; do \
			if [ -f "$$file.secret" ]; then \
				rm -f "$$file"; \
				echo "  concealed: $$file"; \
				removed=$$((removed + 1)); \
			else \
				echo "  SKIPPED (no .secret counterpart): $$file"; \
				skipped=$$((skipped + 1)); \
			fi; \
		done < <(find secrets -type f -not -name "*.secret"); \
		find secrets -mindepth 1 -type d -empty -delete 2>/dev/null || true; \
		echo "Concealed $$removed file(s); skipped $$skipped orphan plaintext(s)."; \
		if [ "$$skipped" -gt 0 ]; then \
			echo "Hint: 'git secret add secrets/<file>' to track an orphan plaintext, then 'git secret hide'."; \
		fi; \
	fi

flake-update: ## Update the flake
	sudo nix flake update
	@echo "Note: Use 'make flake-restore' to undo this update if needed"

flake-restore: ## Restore flake.lock to last committed version
	git restore flake.lock
	@echo "Restored flake.lock to last committed version"

check: ## Lint the configuration files using nixfmt and markdownlint
	find . -name '*.nix' \
	  -not -path './result*' \
	  -not -path './.git/*' \
	  -not -path './gitops-veil/*' \
	  -not -path './private-assets/*' \
	  -print0 | xargs -0 nixfmt --check
	markdownlint "**/*.md"
	markdownlint "**/*.md"

init-security: ## Initialize security tools
	git secret init
	detect-secrets scan > .secrets.baseline
	pre-commit install

scan-secrets: ## Scan for secrets in the codebase
	detect-secrets scan
	gitleaks detect --verbose --no-git

check-all: check scan-secrets ## Run all checks
	pre-commit run --all-files

test: ## Run all NixOS integration tests (requires kvm)
	nix flake check

test-observability: ## Run the observability stack integration test
	nix build .#checks.x86_64-linux.observability --print-build-logs

demo: ## Build and run the demo VM (observability stack showcase)
	@echo "Building demo VM..."
	nixos-rebuild build-vm --flake .#demo
	@# Check if disk image exists and warn about stale state
	@if [ -f demo.qcow2 ]; then \
		echo ""; \
		echo "ℹ️  Existing disk image found (demo.qcow2)"; \
		echo "   VM will reuse previous state. Run 'make demo-clean' for fresh start."; \
	fi
	@echo ""
	@echo "Starting demo VM with port forwarding (offset to avoid conflicts):"
	@echo "  Prometheus: http://localhost:19090"
	@echo "  Grafana:    http://localhost:13000"
	@echo "  Loki:       http://localhost:13100"
	@echo ""
	@echo "Login: demo / demo"
	@echo "Press Ctrl+A then X to exit QEMU"
	@echo ""
	./result/bin/run-demo-vm

demo-clean: ## Remove demo VM disk image (forces fresh start)
	@if [ -f demo.qcow2 ]; then \
		rm -f demo.qcow2; \
		echo "Removed demo.qcow2 - next 'make demo' will start fresh"; \
	else \
		echo "No demo.qcow2 found"; \
	fi

demo-stop: ## Stop any running demo VM (finds process listening on demo ports)
	@pid=$$(lsof -ti :19090 2>/dev/null | head -1); \
	if [ -n "$$pid" ]; then \
		echo "Found process on port 19090 (PID $$pid), stopping..."; \
		kill $$pid 2>/dev/null || true; \
		sleep 1; \
		echo "Demo VM stopped"; \
	else \
		echo "No demo VM detected (port 19090 not in use)"; \
	fi

demo-fresh: demo-stop demo-clean ## Stop, clean, and run demo VM with fresh state
	@$(MAKE) demo

demo-status: ## Show demo VM status and diagnostics
	@echo "Demo VM Status"
	@echo "=============="
	@pid=$$(lsof -ti :19090 2>/dev/null | head -1); \
	if [ -n "$$pid" ]; then \
		echo "VM: Running (process on port 19090: PID $$pid)"; \
		echo ""; \
		echo "Port forwarding (from host):"; \
		echo "  Prometheus: http://localhost:19090"; \
		echo "  Grafana:    http://localhost:13000"; \
		echo "  Loki:       http://localhost:13100"; \
	else \
		echo "VM: Not running (port 19090 not in use)"; \
	fi
	@echo ""
	@if [ -f demo.qcow2 ]; then \
		echo "Disk image: demo.qcow2 ($$(du -h demo.qcow2 | cut -f1))"; \
		echo "  Last modified: $$(stat -c '%y' demo.qcow2 | cut -d. -f1)"; \
	else \
		echo "Disk image: None (will be created on first run)"; \
	fi
	@echo ""
	@if [ -L result ]; then \
		echo "Build: $$(readlink result)"; \
	else \
		echo "Build: Not built (run 'make demo' first)"; \
	fi

rollback: ## Rollback to the previous generation
	sudo nixos-rebuild switch --rollback
	@echo "System rolled back to previous generation"

prune-branches: ## Delete local branches already contained in origin/master
	git fetch --prune origin
	@current=$$(git branch --show-current); \
	git for-each-ref --merged origin/master --format '%(refname:short)' refs/heads | \
	while IFS= read -r branch; do \
		if [ -z "$$branch" ] || [ "$$branch" = master ] || [ "$$branch" = "$$current" ]; then \
			continue; \
		fi; \
		git branch -d "$$branch" || echo "left $$branch in place"; \
	done

list-generations: ## List recent system generations
	sudo nix-env --list-generations --profile /nix/var/nix/profiles/system | tail -n 10

# Copies SYNC_PATHS onto /etc/nixos. That directory is not a git
# checkout. With no REV, the source is this working tree, so
# untracked files under the synced paths are included. REV=<commit>
# exports that commit's tracked paths into a temporary tree and
# syncs that instead, leaving this checkout in place. Revealed
# secrets still come from this workspace. private-assets is archived
# from the submodule commit that REV records. build-host and direct
# `nix build .#...` evaluate this git worktree and omit untracked files.
sync-to-system: reveal-secrets ## Sync the worktree, or REV, to /etc/nixos
	@set -o pipefail; \
	source_dir="."; \
	stage=""; \
	cleanup() { if [ -n "$$stage" ]; then rm -rf "$$stage"; fi; }; \
	trap cleanup EXIT; \
	if [ -n "$(REV)" ]; then \
		commit=$$(git rev-parse --verify "$(REV)^{commit}") || exit 1; \
		short=$$(git rev-parse --short "$$commit"); \
		echo "Sync source: commit $$commit"; \
		echo "  $$(git log -1 --format=%s "$$commit")"; \
		echo "  This checkout stays on $$(git rev-parse --abbrev-ref HEAD)."; \
		echo "  Revealed secrets come from this workspace."; \
		if [ "$(APPLY_CONFIRMED)" != "1" ]; then \
			read -p "Sync $$short onto $(NIXOS_DIR)? [y/N] " confirm; \
			if [ "$$confirm" != "y" ] && [ "$$confirm" != "Y" ]; then \
				echo "Aborted."; \
				exit 1; \
			fi; \
		fi; \
		stage=$$(mktemp -d); \
		source_dir="$$stage"; \
		archive_paths=""; \
		for path in flake.nix flake.lock hosts modules home assets; do \
			if git cat-file -e "$$commit:$$path" 2>/dev/null; then \
				archive_paths="$$archive_paths $$path"; \
			else \
				echo "Warning: $$path does not exist at $$short; skipping"; \
			fi; \
		done; \
		if [ -n "$$archive_paths" ]; then \
			git archive --format=tar "$$commit" -- $$archive_paths | tar -x -C "$$stage" || exit 1; \
		fi; \
		if git cat-file -e "$$commit:private-assets" 2>/dev/null; then \
			font_rev=$$(git rev-parse "$$commit:private-assets"); \
			if [ ! -d private-assets ]; then \
				echo "Error: private-assets is not checked out; $$short records $$font_rev."; \
				exit 1; \
			fi; \
			if ! git -C private-assets cat-file -e "$$font_rev^{commit}" 2>/dev/null; then \
				echo "Error: private-assets commit $$font_rev is not available locally."; \
				exit 1; \
			fi; \
			mkdir -p "$$stage/private-assets"; \
			git -C private-assets archive --format=tar "$$font_rev" fonts | tar -x -C "$$stage/private-assets" || exit 1; \
		else \
			echo "Warning: private-assets/fonts does not exist at $$short; skipping"; \
		fi; \
		if [ -d secrets ]; then \
			mkdir -p "$$stage/secrets"; \
			rsync -a --exclude '*.secret' secrets/ "$$stage/secrets/" || exit 1; \
		fi; \
	else \
		sha=$$(git rev-parse --short HEAD); \
		if [ -n "$$(git status --porcelain -- $(SYNC_PATHS))" ]; then \
			state="dirty"; \
		else \
			state="clean"; \
		fi; \
		echo "Sync source: working tree at $$sha ($$state)"; \
		echo "  Untracked files under the synced paths are included."; \
	fi; \
	echo "Preparing to sync changes to $(NIXOS_DIR)..."; \
	success=true; \
	for path in $(SYNC_PATHS); do \
		echo "Syncing $$path..."; \
		if [ -e "$$source_dir/$$path" ]; then \
			if [ -d "$$source_dir/$$path" ]; then \
				sudo mkdir -p "$(NIXOS_DIR)/$$path" && \
				sudo rsync -a --delete --exclude '*.secret' "$$source_dir/$$path/" "$(NIXOS_DIR)/$$path" || success=false; \
			else \
				sudo mkdir -p "$(NIXOS_DIR)/$$(dirname $$path)" && \
				sudo rsync -a --delete --exclude '*.secret' "$$source_dir/$$path" "$(NIXOS_DIR)/$$path" || success=false; \
			fi; \
		else \
			echo "Warning: $$path does not exist; skipping"; \
		fi; \
	done; \
	if [ "$$success" = true ]; then \
		echo "Sync completed successfully."; \
	else \
		echo "Error: Sync failed."; \
		exit 1; \
	fi

# Prompts, then syncs, then switches. REV applies that commit without
# checking it out. With no REV, the synced /etc/nixos tree is the
# working tree.
apply-host: ## Apply HOST from the worktree, or from REV (nh os switch)
	@if [ -z "$(HOST)" ]; then \
		echo "Error: HOST variable not set. Usage: make apply-host HOST=skaia"; \
		echo "       make apply-host HOST=skaia REV=<commit>"; \
		exit 1; \
	fi
	@CURRENT_HOST=$$(hostname); \
	if [ -n "$(REV)" ]; then \
		commit=$$(git rev-parse --verify "$(REV)^{commit}") || exit 1; \
		echo ""; \
		echo "Revision: $$commit"; \
		echo "  $$(git log -1 --format=%s "$$commit")"; \
		echo "Host config: $(HOST)"; \
		echo "This machine: $$CURRENT_HOST"; \
		echo "The working tree is not synced."; \
		echo ""; \
		read -p "Apply this revision to $(HOST)? [y/N] " confirm; \
		if [ "$$confirm" != "y" ] && [ "$$confirm" != "Y" ]; then \
			echo "Aborted."; \
			exit 1; \
		fi; \
	elif [ "$$CURRENT_HOST" != "$(HOST)" ]; then \
		sha=$$(git rev-parse --short HEAD); \
		echo ""; \
		echo "⚠️  WARNING: Hostname mismatch!"; \
		echo "   Current host: $$CURRENT_HOST"; \
		echo "   Target config: $(HOST)"; \
		echo "   Working tree: $$sha"; \
		echo ""; \
		read -p "Are you sure you want to apply $(HOST) config to $$CURRENT_HOST? [y/N] " confirm; \
		if [ "$$confirm" != "y" ] && [ "$$confirm" != "Y" ]; then \
			echo "Aborted."; \
			exit 1; \
		fi; \
	fi
	@$(MAKE) sync-to-system REV='$(REV)' APPLY_CONFIRMED=1
# Sync authenticated sudo. The credential cache (timestamp_timeout,
# default 5 minutes) expires during a long build, and the activation
# prompt then dies after passwd_timeout. Refresh that ticket until nh
# exits so the switch does not ask again.
	@keepalive_pid=""; \
	cleanup() { \
		if [ -n "$$keepalive_pid" ]; then \
			kill "$$keepalive_pid" 2>/dev/null || true; \
		fi; \
	}; \
	trap cleanup EXIT; \
	( while sudo -n true >/dev/null 2>&1; do sleep 60; done ) & \
	keepalive_pid=$$!; \
	if command -v nh >/dev/null 2>&1; then \
		nh os switch $(NIXOS_DIR) -H $(HOST); \
	else \
		echo "nh is not installed yet; using nixpkgs#nh for this switch."; \
		nix shell nixpkgs#nh -c nh os switch $(NIXOS_DIR) -H $(HOST); \
	fi

# Restored targets
init: init-security ## Initialize repository
	git lfs install
	git lfs pull

update: ## Update submodules to latest
	git submodule update --remote
	git lfs pull

# Submodule targets
add-private-assets: ## Initialize private-assets submodule (fonts, etc.)
	@if git config -f .gitmodules --get-regexp '^submodule\.private-assets\.url' >/dev/null 2>&1; then \
		echo "Submodule 'private-assets' already configured; initializing/updating..."; \
		git submodule update --init --recursive private-assets; \
	else \
		echo "Adding submodule 'private-assets'..."; \
		git submodule add git@github.com:othercriteria/private-assets.git private-assets; \
		git submodule update --init --recursive private-assets; \
	fi
	@git lfs pull --include "private-assets/**"

add-gitops-veil: ## Initialize gitops-veil submodule (veil cluster GitOps)
	@if git config -f .gitmodules --get-regexp '^submodule\.gitops-veil\.url' >/dev/null 2>&1; then \
		echo "Submodule 'gitops-veil' already configured; initializing/updating..."; \
		git submodule update --init --recursive gitops-veil; \
	else \
		echo "Adding submodule 'gitops-veil'..."; \
		git submodule add git@github.com:othercriteria/gitops-veil.git gitops-veil; \
		git submodule update --init --recursive gitops-veil; \
	fi

snapshot-gitops: ## Sync public GitOps manifests to flux-snapshot/ (illustrative)
	@if [ ! -d gitops-veil/public ]; then \
		echo "Error: gitops-veil/public/ not found. Run 'make add-gitops-veil' first."; \
		exit 1; \
	fi
	@echo "Pre-snapshot sensitive-content scan..."
	@suspect=$$(grep -rlE 'sops:|-----BEGIN [A-Z ]*PRIVATE KEY-----|^kind:[[:space:]]*Secret[[:space:]]*$$' gitops-veil/public/ 2>/dev/null || true); \
	bad=""; \
	for f in $$suspect; do \
		if ! grep -qE 'snapshot-gitops:[[:space:]]*safe' "$$f"; then \
			bad="$$bad $$f"; \
		fi; \
	done; \
	if [ -n "$$bad" ]; then \
		echo "Refusing to snapshot: gitops-veil/public/ contains files that look sensitive:"; \
		for f in $$bad; do echo "  $$f"; done; \
		echo ""; \
		echo "If a file is intentionally safe (e.g. a Secret-shaped carrier with no"; \
		echo "credentials), add a top-of-file marker comment:"; \
		echo "  # snapshot-gitops: safe -- <brief reason>"; \
		echo "Otherwise move sensitive files to gitops-veil/private/ (which is NOT snapshotted)."; \
		exit 1; \
	fi
	@echo "Pre-snapshot scan: clean."
	@echo "Syncing gitops-veil/public/ to flux-snapshot/veil/public/..."
	@mkdir -p flux-snapshot/veil
	@rsync -a --delete gitops-veil/public/ flux-snapshot/veil/public/
	@echo "Snapshot complete. Remember: flux-snapshot/ is illustrative, not authoritative."

# Evaluates this git worktree. Edits to tracked files are included;
# untracked files are not. apply-host is the path that sees them.
build-host: ## Build system closure for HOST without switching (nh os build)
	@if [ -z "$(HOST)" ]; then \
		echo "Error: HOST variable not set. Usage: make build-host HOST=skaia"; \
		exit 1; \
	fi
	@CURRENT_HOST=$$(hostname); \
	if [ "$$CURRENT_HOST" != "$(HOST)" ]; then \
		echo "Note: Building $(HOST) config on $$CURRENT_HOST (cross-host build)"; \
	fi
	@if command -v nh >/dev/null 2>&1; then \
		nh os build . -H $(HOST); \
	else \
		echo "nh is not installed yet; using nixpkgs#nh for this build."; \
		nix shell nixpkgs#nh -c nh os build . -H $(HOST); \
	fi
	@echo "Built $(HOST) -> ./result"
	@echo "Running system unchanged. Activate with: make apply-host HOST=$(HOST)"

postgres-package: ## Print HOST's PostgreSQL finalPackage path (no switch)
	@if [ -z "$(HOST)" ]; then \
		echo "Error: HOST variable not set. Usage: make postgres-package HOST=skaia"; \
		exit 1; \
	fi
	@nix build --no-link --print-out-paths \
	  '.#nixosConfigurations.$(HOST).config.services.postgresql.finalPackage'

check-unbound: ## Validate generated unbound.conf with unbound-checkconf (HOST=skaia)
	@if [ -z "$(HOST)" ]; then HOST=skaia; fi; \
	OUT=$$(nix build --no-link --print-out-paths '.#nixosConfigurations.'$$HOST'.config.environment.etc."unbound/unbound.conf".source') && \
	nix shell nixpkgs#unbound -c unbound-checkconf $$OUT && \
	echo "unbound-checkconf passed for $$HOST"

check-unbound-built: ## Validate unbound.conf from a built closure (after build-host)
	@if [ -z "$(HOST)" ]; then HOST=skaia; fi; \
	if [ ! -e result ]; then \
		echo "Build first: make build-host HOST=$$HOST"; exit 1; \
	fi; \
	CFG=result/etc/unbound/unbound.conf; \
	if [ ! -f $$CFG ]; then \
		echo "No unbound.conf found in build output"; exit 1; \
	fi; \
	nix shell nixpkgs#unbound -c unbound-checkconf $$CFG; \
	echo "unbound-checkconf passed for built system $$HOST"
