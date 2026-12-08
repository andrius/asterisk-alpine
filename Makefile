.PHONY: help list build clean init-keys build-docker build-packages repo-index test-asterisk shell info validate
.PHONY: build-22 build-23 build-24 build-20 build-modern build-all build-full
.PHONY: build-16 build-18 build-22-cert build-14 build-1.8 build-1.6 build-git
.PHONY: shell-22 shell-23 shell-24 shell-20 shell-16 shell-18 shell-22-cert shell-1.8 shell-1.6 shell-git validate-22 validate-23 validate-24
.PHONY: test test-all test-22 test-23 test-24 test-20 test-18 test-16 test-22-cert test-1.8 test-1.6 test-git

# --- Target architecture (multi-arch builds) --------------------------------
# ARCH selects which Alpine arch to build/test. abuild inside the container
# keys off the container's platform, so we drive it via DOCKER_DEFAULT_PLATFORM.
ARCH ?= x86_64
ifeq ($(ARCH),aarch64)
  DOCKER_DEFAULT_PLATFORM := linux/arm64
else ifeq ($(ARCH),armv7)
  DOCKER_DEFAULT_PLATFORM := linux/arm/v7
else ifeq ($(ARCH),armhf)
  DOCKER_DEFAULT_PLATFORM := linux/arm/v6
else
  DOCKER_DEFAULT_PLATFORM := linux/amd64
endif
export DOCKER_DEFAULT_PLATFORM
# Emulated 32-bit arches validate binary + version only; native arches run the
# full daemon/CLI probe.
ifneq ($(filter armv7 armhf,$(ARCH)),)
  SMOKE_LEVEL := version
else
  SMOKE_LEVEL := full
endif

# --- Alpine base (stable from buildchain/alpine-bases.env, or edge canary) ---
# ALPINE_VERSION is the repo-dir form (e.g. v3.25 or edge); the Docker image tag
# is the same with a leading "v" stripped. Edge appends "-edge" to the builder
# and test-image names so the stable and edge trees coexist. Default: STABLE
# from buildchain/alpine-bases.env.
# ALPINE_TAG is exported: docker-compose.yml interpolates it into every builder
# service's ALPINE_VERSION build-arg, so `ALPINE_VERSION=v3.25 make build-23`
# (the discover-alpine validate path) builds the BUILDER on 3.25 too - the
# per-service literals used to pin it to 3.24 no matter what the env said.
include buildchain/alpine-bases.env
ALPINE_VERSION ?= $(STABLE)
ALPINE_TAG := $(ALPINE_VERSION:v%=%)
export ALPINE_TAG
ifeq ($(ALPINE_VERSION),edge)
  ALPINE_SUFFIX := -edge
else
  ALPINE_SUFFIX :=
endif

.PHONY: print-arch
print-arch:
	@echo "ARCH=$(ARCH) DOCKER_DEFAULT_PLATFORM=$(DOCKER_DEFAULT_PLATFORM) SMOKE_LEVEL=$(SMOKE_LEVEL)"

# pkgver for a line, read from its APKBUILD - the single source of truth. Every
# version shown in help / build / test echoes resolves through here, so a bump
# landed by discover-releases.yml (which edits only the APKBUILD) propagates to
# the whole Makefile with no hand-maintained literal to forget. The prior
# constants drifted: the 22-cert bump to 22.8.0.4 left test-22-cert at 22.8.0.3,
# so the smoke test installed a version that no longer matched the freshly built
# package and apk's solver picked the conflicting Alpine-main build instead.
# Same sed idiom as M0_PKGVER below.
pkgver-of = $(shell sed -n 's/^pkgver=//p' packages/$(1)/APKBUILD 2>/dev/null | head -1)

# Default target
help:
	@echo "Asterisk Alpine Linux Buildchain - multi-version matrix"
	@echo "========================================================="
	@echo ""
	@echo "Build a single Asterisk line:"
	@echo "  make build-22        Asterisk $(call pkgver-of,22) (LTS)      on Alpine $(ALPINE_VERSION)"
	@echo "  make build-23        Asterisk $(call pkgver-of,23) (current) on Alpine $(ALPINE_VERSION)"
	@echo "  make build-24        Asterisk $(call pkgver-of,24) (next LTS, release candidates until GA) on Alpine $(ALPINE_VERSION)"
	@echo "  make build-20        Asterisk $(call pkgver-of,20) (LTS)     on Alpine $(ALPINE_VERSION)"
	@echo ""
	@echo "Build a tier:"
	@echo "  make build-modern    20 + 22 + 22-cert + 23 + 24 (fast)"
	@echo "  make build-full      20 + 22 + 22-cert + 23 + 24 + 18 + 16 + git"
	@echo "  make build-all       alias for build-full"
	@echo ""
	@echo "Build a single line (per-line targets):"
	@echo "  make build-16        Asterisk $(call pkgver-of,16) on Alpine $(ALPINE_VERSION)"
	@echo "  make build-18        Asterisk $(call pkgver-of,18) on Alpine $(ALPINE_VERSION)"
	@echo "  make build-22-cert   Asterisk $(call pkgver-of,22-cert) (certified) on Alpine $(ALPINE_VERSION)"
	@echo "  make build-git       Asterisk master snapshot on Alpine $(ALPINE_VERSION)"
	@echo "  make build-14        Asterisk $(call pkgver-of,14) (frontier, builds green)"
	@echo "  make build-1.8 build-1.6   ancient lines (x86_64 only)"
	@echo ""
	@echo "Republish the repo index after builds:"
	@echo "  make repo-index-22   index the $(ALPINE_VERSION)/main/$(ARCH) tree"
	@echo ""
	@echo "Inspect / develop:"
	@echo "  make list            show the build matrix from buildchain/versions.mk"
	@echo "  make shell-22        shell into the 22.x builder"
	@echo "  make validate-22     abuild sanitycheck the 22.x APKBUILD"
	@echo "  make info            show built package counts"
	@echo ""
	@echo "Single-line convenience path (defaults to line 20; set M0_LINE=<line>):"
	@echo "  make build           docker + keys + packages + index for one line"
	@echo "  make init-keys  build-docker  build-packages  repo-index"
	@echo "  make test-asterisk  shell  clean  clean-all"
	@echo ""

# Show the build matrix
list:
	@echo "Asterisk × Alpine build matrix (buildchain/versions.mk):"
	@echo ""
	@grep -vE '^\s*#|^\s*$$' buildchain/versions.mk | awk -F'[[:space:]]+' 'NF>=5 { r=""; for(i=5;i<=NF;i++) r=r(i>5?" ":"")$$i; printf "  %-7s %-20s alpine %-5s %-7s %s\n", $$1, $$2, $$3, $$4, r }'
	@echo ""
	@echo "Lines present in packages/: $$(ls -d packages/*/ 2>/dev/null | sed 's|packages/||;s|/||' | tr '\n' ' ')"

# ============================================================================
# Matrix build targets
# ============================================================================

# Internal: ensure signing keys exist before any build.
init-keys:
	@echo "Initializing signing keys..."
	@if [ ! -f keys/packages@asterisk-alpine.rsa ]; then \
		chmod +x scripts/init-keys.sh && \
		docker compose run --rm builder-20 sh /home/builder/scripts/init-keys.sh; \
	else \
		echo "✅ Keys already exist"; \
	fi

# --- Asterisk 22.x (LTS) ---
build-22: init-keys
	@echo "Building Asterisk $(call pkgver-of,22) on Alpine $(ALPINE_VERSION)..."
	@chmod +x scripts/build.sh
	@chmod +x scripts/build-repo-index.sh
	docker compose build builder-22$(ALPINE_SUFFIX)
	docker compose run --rm -e REPODEST=/home/builder/packages/$(ALPINE_VERSION) builder-22$(ALPINE_SUFFIX) sh /home/builder/scripts/build.sh
	@echo "✅ Asterisk $(call pkgver-of,22) packages built"
	@$(MAKE) --no-print-directory repo-index-22

shell-22:
	docker compose run --rm builder-22 /bin/sh

validate-22:
	docker compose run --rm builder-22 sh -c "cd /home/builder/main/asterisk && abuild sanitycheck"

# --- Asterisk 23.x (current) ---
build-23: init-keys
	@echo "Building Asterisk $(call pkgver-of,23) on Alpine $(ALPINE_VERSION)..."
	@chmod +x scripts/build.sh
	@chmod +x scripts/build-repo-index.sh
	docker compose build builder-23$(ALPINE_SUFFIX)
	docker compose run --rm -e REPODEST=/home/builder/packages/$(ALPINE_VERSION) builder-23$(ALPINE_SUFFIX) sh /home/builder/scripts/build.sh
	@echo "✅ Asterisk $(call pkgver-of,23) packages built"
	@$(MAKE) --no-print-directory repo-index-22

shell-23:
	docker compose run --rm builder-23 /bin/sh

validate-23:
	docker compose run --rm builder-23 sh -c "cd /home/builder/main/asterisk && abuild sanitycheck"

# --- Asterisk 24.x (next LTS; release candidates until GA) ---
build-24: init-keys
	@echo "Building Asterisk $(call pkgver-of,24) on Alpine $(ALPINE_VERSION)..."
	@chmod +x scripts/build.sh
	@chmod +x scripts/build-repo-index.sh
	docker compose build builder-24$(ALPINE_SUFFIX)
	docker compose run --rm -e REPODEST=/home/builder/packages/$(ALPINE_VERSION) builder-24$(ALPINE_SUFFIX) sh /home/builder/scripts/build.sh
	@echo "✅ Asterisk $(call pkgver-of,24) packages built"
	@$(MAKE) --no-print-directory repo-index-22

shell-24:
	docker compose run --rm builder-24 /bin/sh

validate-24:
	docker compose run --rm builder-24 sh -c "cd /home/builder/main/asterisk && abuild sanitycheck"

# --- Green lines (14/16/18/20/22-cert/1.6/1.8) ---
build-20 build-18 build-16 build-22-cert build-14 build-1.8 build-1.6: init-keys
	@echo "Building Asterisk line $(@:build-%=%) on Alpine $(ALPINE_VERSION)..."
	@chmod +x scripts/build.sh scripts/build-repo-index.sh
	docker compose build builder-$(@:build-%=%)$(ALPINE_SUFFIX)
	docker compose run --rm -e REPODEST=/home/builder/packages/$(ALPINE_VERSION) builder-$(@:build-%=%)$(ALPINE_SUFFIX) sh /home/builder/scripts/build.sh
	@$(MAKE) --no-print-directory repo-index-22
	@echo "✅ line $(@:build-%=%) packages built"

# --- Asterisk git (master snapshot): refresh _gitrev/pkgver, then build ---
build-git: init-keys
	@echo "Snapshotting Asterisk master into packages/git/APKBUILD..."
	@chmod +x scripts/git-snapshot.sh scripts/build.sh scripts/build-repo-index.sh
	./scripts/git-snapshot.sh packages/git/APKBUILD
	docker compose build builder-git$(ALPINE_SUFFIX)
	docker compose run --rm -e REPODEST=/home/builder/packages/$(ALPINE_VERSION) builder-git$(ALPINE_SUFFIX) sh /home/builder/scripts/build.sh
	@$(MAKE) --no-print-directory repo-index-22
	@echo "✅ Asterisk git packages built"

shell-18 shell-16 shell-22-cert shell-1.8 shell-1.6 shell-git:
	docker compose run --rm builder-$(@:shell-%=%) /bin/sh

# --- Tier groupings ---
build-modern: build-20 build-22 build-22-cert build-23 build-24
build-full:   build-24 build-23 build-22 build-22-cert build-20 build-18 build-16 build-git
build-all:    build-full

# ============================================================================
# Repository indexing (per Alpine base)
# ============================================================================

repo-index-22:
	@echo "Indexing repository ($(ALPINE_VERSION))..."
	docker compose run --rm -e ALPINE_VERSION=$(ALPINE_VERSION) -e ARCH=$(ARCH) builder-22$(ALPINE_SUFFIX) \
		sh /home/builder/scripts/build-repo-index.sh
	@echo "✅ $(ALPINE_VERSION) repo index created"

# ============================================================================
# Single-line convenience path (one line end to end; default 20)
# ============================================================================

# --- Single-line convenience path --------------------------------------------
# Kept from the original single-package layout, where `build` was the only entry
# point. It drives one line through the same steps the per-line targets use, so
# `make build` still works; prefer `build-<line>` when you know which line you
# want. Override the line with M0_LINE=<line>.
#
# The version is read from that line's APKBUILD rather than written here - the
# previous hardcoded strings ("Alpine 3.22", "Asterisk 20.11.1") outlived the
# layout they described and became actively misleading.
M0_LINE   ?= 20
M0_PKGVER := $(shell sed -n 's/^pkgver=//p' packages/$(M0_LINE)/APKBUILD 2>/dev/null | head -1)

build: build-docker init-keys build-packages repo-index
	@echo ""
	@echo "✅ Complete build finished!"
	@echo ""

build-docker:
	@echo "Building Docker builder image (line $(M0_LINE), Alpine $(ALPINE_TAG))..."
	docker compose build builder-$(M0_LINE)
	@echo "✅ Builder image ready"

build-packages:
	@echo "Building Asterisk $(M0_PKGVER) packages (line $(M0_LINE))..."
	@chmod +x scripts/build.sh
	docker compose run --rm builder-$(M0_LINE) sh /home/builder/scripts/build.sh
	@echo "✅ Packages built"

repo-index:
	@echo "Generating repository index ($(ALPINE_VERSION))..."
	@chmod +x scripts/build-repo-index.sh
	docker compose run --rm -e ALPINE_VERSION=$(ALPINE_VERSION) builder-$(M0_LINE) \
		sh /home/builder/scripts/build-repo-index.sh
	@echo "✅ Repository index created"

# ============================================================================
# Tests: install a built version from the repo, start it, verify version + run
# ============================================================================

# Internal: build the test image once (version-agnostic; the version is read
# from ASTERISK_VERSION env at run time).
test-image:
	@docker build -t asterisk-alpine-test$(ALPINE_SUFFIX) -f docker/test.Dockerfile --build-arg ALPINE_VERSION=$(ALPINE_TAG) . 2>&1 | tail -1

# Run the test for one version. Args: VER=<pkgver> [RELAXED=1 for certified]
define _run_test
	@echo ""
	@echo "═══ test asterisk $(1) [$(ALPINE_VERSION)] ═══"
	@docker run --rm \
		-v $(CURDIR)/repository/$(ALPINE_VERSION)/main:/repo:ro \
		-v $(CURDIR)/keys:/keys:ro \
		-e ASTERISK_VERSION=$(1) \
		-e SMOKE_LEVEL=$(SMOKE_LEVEL) \
		$(if $(2),-e RELAXED=1,) \
		asterisk-alpine-test$(ALPINE_SUFFIX)
endef

test: test-image
	@echo "Run 'make test-all' to test every green version, or 'make test-<line>'."

test-all: test-image
	@echo "Running tests against all green versions..."
	@$(MAKE) --no-print-directory test-24 test-23 test-22 test-22-cert test-20 test-18 test-16 test-1.8 test-1.6 test-git

# Versions resolve through pkgver-of (defined above) so the smoke test tracks
# discover-releases bumps without a hand-maintained literal here.
test-24:       test-image ; $(call _run_test,$(call pkgver-of,24))
test-23:       test-image ; $(call _run_test,$(call pkgver-of,23))
test-22:       test-image ; $(call _run_test,$(call pkgver-of,22))
test-22-cert:  test-image ; $(call _run_test,$(call pkgver-of,22-cert),relaxed)
test-20:       test-image ; $(call _run_test,$(call pkgver-of,20))
test-18:       test-image ; $(call _run_test,$(call pkgver-of,18))
test-16:       test-image ; $(call _run_test,$(call pkgver-of,16))
test-1.8:       test-image ; $(call _run_test,$(call pkgver-of,1.8),relaxed)
test-1.6:       test-image ; $(call _run_test,$(call pkgver-of,1.6),relaxed)

# git pkgver is dynamic (set by git-snapshot.sh at build time); read it at
# parse time so 'make test-git' works as its own invocation after build-git.
GIT_PKGVER := $(shell grep '^pkgver=' packages/git/APKBUILD 2>/dev/null | cut -d= -f2)
test-git:       test-image ; $(call _run_test,$(GIT_PKGVER),relaxed)

# Legacy runtime container (M0)
test-asterisk:
	@echo "Building and starting Asterisk test container..."
	docker compose --profile runtime build asterisk
	docker compose --profile runtime up asterisk

repo-server:
	@echo "Starting repository server at http://localhost:8080"
	docker compose --profile repository up -d repository

shell:
	docker compose run --rm builder-20 /bin/sh

clean:
	@echo "Cleaning build artifacts..."
	@rm -rf packages/22/src packages/22/pkg
	@rm -rf packages/23/src packages/23/pkg
	@rm -rf packages/24/src packages/24/pkg
	@rm -rf packages/$(M0_LINE)/src packages/$(M0_LINE)/pkg
	@docker compose run --rm builder-$(M0_LINE) \
		sh -c "cd /home/builder/main/asterisk && abuild clean cleanpkg" || true
	@echo "✅ Build artifacts cleaned"

clean-all: clean
	@echo "Cleaning all generated files including keys..."
	@find repository -name '*.apk' -delete 2>/dev/null || true
	@find repository -name 'APKINDEX.tar.gz' -delete 2>/dev/null || true
	@echo "WARNING: Removing signing keys!"
	@rm -rf keys/*
	@echo "✅ Everything cleaned"

info:
	@echo "Package Information"
	@echo "==================="
	@echo ""
	@for line in 22 23 asterisk; do \
		if [ -f packages/$$line/APKBUILD ]; then \
			echo "Line [$$line]:"; \
			echo "  pkgver: $$(grep '^pkgver=' packages/$$line/APKBUILD | cut -d= -f2)"; \
			echo "  subpackages: $$(grep -c '\$$pkgname' packages/$$line/APKBUILD)"; \
		fi; \
	done
	@echo ""
	@echo "Built packages in repository/:"
	@find repository -name "asterisk*.apk" -type f 2>/dev/null | wc -l || echo "0"

validate:
	@echo "Validating APKBUILD (line $(M0_LINE))..."
	docker compose run --rm builder-$(M0_LINE) sh -c "cd /home/builder/main/asterisk && abuild sanitycheck"
	@echo "✅ APKBUILD is valid"
