# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Pure seeded-Omega build, birth, UXL, and release coordinators (seed/build/*.om).
# Birth the Omega compiler from seed-0 through pure-Omega seed/build/birth.om (seed0 -> hex1 ->
# asm2 -> om4 -> omc fixpoint -> diaggen -> 8-case size-record -> names-pass probes).
# No C compiler and no Python runs on this path.
.PHONY: omega-from-seed om-build-gate om-check-locks om-check-paths om-uxl om-layers om-release

OMC_BIN ?= seed/out/omc
OM_BUILD_DIR ?= build/om-coord

$(OM_BUILD_DIR):
	@mkdir -p $(OM_BUILD_DIR)

$(OM_BUILD_DIR)/om-birth: seed/build/common.om seed/build/birth.om $(OMC_BIN) | $(OM_BUILD_DIR)
	cat seed/build/common.om seed/build/birth.om | $(OMC_BIN) > $@.tmp.$$$$ && chmod 755 $@.tmp.$$$$ && mv -f $@.tmp.$$$$ $@

$(OM_BUILD_DIR)/om-release: seed/build/common.om seed/build/release.om $(OMC_BIN) | $(OM_BUILD_DIR)
	cat seed/build/common.om seed/build/release.om | $(OMC_BIN) > $@.tmp.$$$$ && chmod 755 $@.tmp.$$$$ && mv -f $@.tmp.$$$$ $@

$(OM_BUILD_DIR)/om-build-gate: seed/build/common.om seed/build/gate.om $(OMC_BIN) | $(OM_BUILD_DIR)
	cat seed/build/common.om seed/build/gate.om | $(OMC_BIN) > $@.tmp.$$$$ && chmod 755 $@.tmp.$$$$ && mv -f $@.tmp.$$$$ $@

omega-from-seed:
	sh seed/omega-from-seed.sh

om-build-gate: $(OM_BUILD_DIR)/om-build-gate
	rm -rf $(OM_BUILD_DIR)/gate-work
	./$(OM_BUILD_DIR)/om-build-gate $(OM_BUILD_DIR)/gate-work

om-check-locks: $(OM_BUILD_DIR)/om-release
	./$(OM_BUILD_DIR)/om-release check-locks

om-check-paths: $(OM_BUILD_DIR)/om-release
	./$(OM_BUILD_DIR)/om-release check-paths

om-uxl: $(OM_BUILD_DIR)/om-release
	rm -rf $(OM_BUILD_DIR)/uxl-work
	./$(OM_BUILD_DIR)/om-release uxl $(OM_BUILD_DIR)/uxl-work

om-layers: $(OM_BUILD_DIR)/om-release
	rm -rf $(OM_BUILD_DIR)/layers-work
	./$(OM_BUILD_DIR)/om-release layers $(OM_BUILD_DIR)/layers-work

OM_RELEASE_OUT ?= build/release-pkg
OM_RELEASE_VER ?= $(KIT_VERSION)
om-release: $(OM_BUILD_DIR)/om-release
	rm -rf $(OM_RELEASE_OUT)
	./$(OM_BUILD_DIR)/om-release package $(OM_RELEASE_OUT) $(OM_RELEASE_VER)
	./$(OM_BUILD_DIR)/om-release verify $(OM_RELEASE_OUT)

# One toolchain per host. The existing coordinators remain separately buildable.
OMPKG_GIT ?= $(HOME)/git/omegese.com.git
KIT_DIR ?= $(OUT_DIR)/toolchain
override KIT_VERSION := $(shell awk '$$1=="release_version"{print $$2}' si/release/CURRENT.tsv)
override KIT_PIN := $(shell cat tools/omega/ompkg.lock)
KIT_HOSTS := linux-aarch64 linux-x86_64 macos-arm64

.PHONY: om-toolchain test-toolchain om-release-all
om-release-all: om-release test-toolchain

om-toolchain:
	@set -eu; test -n "$(KIT_VERSION)"; test -n "$(KIT_PIN)"; \
	sha256sum --quiet -c "$$(awk '$$1=="release_sums"{print $$2}' si/release/CURRENT.tsv)"; \
	mkdir -p "$(KIT_DIR)"; w=$$(mktemp -d "$(KIT_DIR)/stage.XXXXXXXX"); \
	trap 'rm -rf "$$w"' EXIT; \
	git --git-dir="$(OMPKG_GIT)" archive -o "$$w/source.tar" "$(KIT_PIN)" pkg/cli LICENSE NOTICE; \
	mkdir "$$w/site"; tar xf "$$w/source.tar" -C "$$w/site"; \
	OMPKG_OMC="$(CURDIR)/seed/out/omc" OMEGESE_BUILD_DIR="$$w/manager" bash "$$w/site/pkg/cli/build_ompkg.sh"; \
	cat seed/build/common.om tools/omega/build.om > "$$w/build.om"; \
	seed/out/omc < "$$w/build.om" > "$$w/builder"; chmod +x "$$w/builder"; \
	"$$w/builder" "$$w/base"; \
	dep="$$w/base/share/runtime"; \
	"$$w/builder" --module "$$dep/shared" shared "$(KIT_VERSION)" $(RX_SHARED); \
	"$$w/builder" --module "$$dep/reaction" reaction "$(KIT_VERSION)" $(RX_REACTION); \
	"$$w/builder" --module "$$dep/graph" graph "$(KIT_VERSION)" $(RX_GRAPH); \
	for host in $(KIT_HOSTS); do \
	  case $$host in linux-aarch64) cpu=aarch64; ext=;; linux-x86_64) cpu=x86_64; ext=-x86_64;; macos-arm64) cpu=macos-arm64; ext=-macos;; esac; \
	  p="$$w/$$host"; mkdir -p "$$p/bin" "$$p/lib/$$cpu" "$$p/share"; \
	  if test "$$cpu" = macos-arm64; then \
	    cp seed/out/omc-macos "$$p/lib/$$cpu/omc"; cp -R "$$dep" "$$w/base/share/seed" "$$p/share/"; \
	  else cp -R "$$w/base/lib/$$cpu/." "$$p/lib/$$cpu/"; cp -R "$$w/base/share/." "$$p/share/"; fi; \
	  cmp "seed/out/omc$$ext" "$$p/lib/$$cpu/omc"; \
	  cp "$$w/manager/ompkg$$ext" "$$p/lib/$$cpu/ompkg"; \
	  cp bin/omega "$$p/bin/omega-toolchain"; \
	  cp "$$w/base/MANIFEST.tsv" "$$p/BASE-BUILD.tsv"; \
	  sha256sum $(RX_SHARED) $(RX_REACTION) $(RX_GRAPH) > "$$p/RUNTIME-SOURCES.sha256"; \
	  ln -s "../lib/$$cpu/omc" "$$p/bin/omc"; ln -s omc "$$p/bin/omgc"; ln -s omega-toolchain "$$p/bin/ompkg"; \
	  cp docs/OMEGA-PACKAGE.md LICENSE NOTICE si/release/CURRENT.tsv tools/omega/ompkg.lock "$$p/"; \
	  cp "$$w/site/LICENSE" "$$p/LICENSE.ompkg"; cp "$$w/site/NOTICE" "$$p/NOTICE.ompkg"; \
	  (cd "$$p"; find . -type f ! -name SHA256SUMS -print0 | LC_ALL=C sort -z | xargs -0 sha256sum > SHA256SUMS; sha256sum --quiet -c SHA256SUMS); \
	  name="omega-$(KIT_VERSION)-$$host.tar.gz"; \
	  tar --sort=name --owner=0 --group=0 --numeric-owner --mode='u+rwX,go+rX,go-w' --mtime=@0 -C "$$p" -cf "$$w/kit.tar" .; \
	  gzip -n -9 < "$$w/kit.tar" > "$$w/$$name"; \
	done; \
	(cd "$$w"; sha256sum omega-*.tar.gz > SHA256SUMS.txt); \
	mv "$$w"/omega-*.tar.gz "$$w/SHA256SUMS.txt" "$(KIT_DIR)/"

test-toolchain: om-toolchain
	sh tools/omega/test-toolchain.sh "$(KIT_DIR)" "$(KIT_VERSION)"
