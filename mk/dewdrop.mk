# SPDX-License-Identifier: MIT
# Explicit upstream integration. Never selected by omc or the default build.
# Provide a trusted matching Dewdrop source tree and extracted release directory.
.PHONY: test-dew-upstream-self-host test-dew-native
test-dew-native:
	@sh seed/uncol/test_uncol_dew.sh

test-dew-upstream-self-host:
	@set -eu; \
	: "$${DEW_ROOT:?set DEW_ROOT to the Dewdrop checkout}" "$${DEW_BIN:?set DEW_BIN to the upstream binary directory}"; \
	case "$$(uname -sm)" in 'Linux aarch64') arch=aarch64; host=a64linux; binary=omc;; 'Linux x86_64') arch=x86_64; host=x86linux; binary=omc-x86_64;; *) echo 'NOT_RUN: use a Linux ARM64 or x86_64 host' >&2; exit 3;; esac; \
	DEW_ROOT=$$(cd "$$DEW_ROOT" && pwd); export DEW_ROOT; \
	bin=$$(cd "$$DEW_BIN" && pwd); \
	seed="$$bin/dewdrop"; link="$$bin/dewlink"; \
	test -x "$$seed" && test -x "$$link" || exit 3; \
	mkdir -p "$(OUT_DIR)"; \
	out=$$(mktemp -d "$$(cd "$(OUT_DIR)" && pwd)/dew-upstream.XXXXXXXX"); \
	echo "backend=upstream-dewdrop host=$$arch output=$$out"; \
	workloads="$$PWD/bench/dew_vs_omega/workloads"; omc=$$(realpath "$${OMC:-seed/out/$$binary}"); test -x "$$omc"; cd "$$DEW_ROOT"; \
	set --; \
	while IFS= read -r src || test -n "$$src"; do \
		case "$$src" in ''|'#'*) continue;; /*|*..*|*[!A-Za-z0-9_./-]*) exit 2;; esac; \
		test -f "self_host/$$src"; set -- "$$@" "self_host/$$src"; \
	done < self_host/sources.txt; \
	test "$$#" -gt 0; echo "sources=$$#"; \
	sha256sum "$$seed" "$$link" "$$omc" "$$workloads"/*.dew self_host/sources.txt "$$@" > "$$out/inputs.sha256"; \
	"$$seed" --target "$$arch" --os linux "$$@" > "$$out/seed.o"; \
	"$$link" --compiler-host --target "$$arch" --os linux --compiler "$$seed" "$$out/seed.o" -o "$$out/dewdrop"; \
	"$$out/dewdrop" --target "$$arch" --os linux "$$@" > "$$out/rebuilt.o"; \
	test -s "$$out/rebuilt.o"; cmp "$$out/seed.o" "$$out/rebuilt.o"; \
	for src in "$$workloads"/*.dew; do \
		name=$$(basename "$$src" .dew); \
		"$$omc" --target "$$host" "$$src" --out "$$out/$$name.omega"; \
		expected=0; "$$out/$$name.omega" || expected=$$?; \
		"$$out/dewdrop" --target "$$arch" --os linux "$$src" > "$$out/$$name.o"; \
		"$$link" --target "$$arch" --os linux --compiler "$$out/dewdrop" "$$out/$$name.o" -o "$$out/$$name"; \
		rc=0; "$$out/$$name" || rc=$$?; echo "$$name upstream=$$rc omega=$$expected"; \
		test "$$rc" -eq "$$expected"; \
	done; \
	sha256sum -c --quiet "$$out/inputs.sha256"; \
	sha256sum "$$out/dewdrop" "$$out/seed.o" "$$out/rebuilt.o"; \
	echo 'PASS upstream Dewdrop self-host'

# Test the edited compiler without replacing the installed or shipped compiler.
.PHONY: test-dew-compat
test-dew-compat:
	@set -eu; \
	case "$$(uname -sm)" in \
	  'Linux aarch64') host=a64linux; seed=seed/out/omc;; \
	  'Linux x86_64') host=x86linux; seed=seed/out/omc-x86_64;; \
	  *) echo 'NOT_RUN: unsupported host' >&2; exit 3;; \
	esac; \
	sha256sum -c "$$seed.sha256"; \
	mkdir -p "$(OUT_DIR)"; \
	dir=$$(mktemp -d "$$(cd "$(OUT_DIR)" && pwd)/dew-compat.XXXXXXXX"); \
	"$$seed" --target "$$host" --out "$$dir/compose" < seed/omc/uni/omc_compose.om; \
	"$$dir/compose" --manifest seed/omc/uni/omc-uni.units --target "$$host" --out "$$dir/compiler.om"; \
	"$$seed" --target "$$host" --out "$$dir/omc" < "$$dir/compiler.om"; \
	"$$dir/omc" --target "$$host" --out "$$dir/rebuild" < "$$dir/compiler.om"; \
	cmp "$$dir/omc" "$$dir/rebuild"; sha256sum "$$dir/omc"; \
	$(MAKE) OMC="$$dir/omc" test-dew-native; \
	$(MAKE) OMC="$$dir/omc" OUT_DIR="$$dir" test-dew-upstream-self-host
