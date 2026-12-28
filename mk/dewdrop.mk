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
	examples="$$PWD/examples/uncol"; workloads="$$PWD/bench/dew_vs_omega/workloads"; omc=$$(realpath "$${OMC:-seed/out/$$binary}"); test -x "$$omc"; cd "$$DEW_ROOT"; \
	set --; \
	while IFS= read -r src || test -n "$$src"; do \
		case "$$src" in ''|'#'*) continue;; /*|*..*|*[!A-Za-z0-9_./-]*) exit 2;; esac; \
		test -f "self_host/$$src"; set -- "$$@" "self_host/$$src"; \
	done < self_host/sources.txt; \
	test "$$#" -gt 0; echo "sources=$$#"; \
	sha256sum "$$seed" "$$link" "$$omc" "$$workloads"/*.dew "$$examples"/*.dew self_host/sources.txt "$$@" > "$$out/inputs.sha256"; \
	"$$omc" --mode dew --dew-backend "$$seed" --target "$$host" "$$@" > "$$out/seed.o"; \
	"$$link" --compiler-host --target "$$arch" --os linux --compiler "$$seed" "$$out/seed.o" -o "$$out/dewdrop"; \
	"$$omc" --mode dew --dew-backend "$$out/dewdrop" --target "$$host" "$$@" > "$$out/rebuilt.o"; \
	test -s "$$out/rebuilt.o"; cmp "$$out/seed.o" "$$out/rebuilt.o"; \
	for src in "$$workloads"/*.dew "$$examples"/*.dew; do \
		name=$$(basename "$$(dirname "$$src")")-$$(basename "$$src" .dew); \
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

# Reproduce the Linux x86-64 release offline. The reference is compared only.
# The external checkout is a trusted build input, including native_link.py.
.PHONY: test-dew-bootstrap
test-dew-bootstrap:
	@set -eu; \
	: "$${OMC:?set OMC to the candidate compiler}" "$${DEW_ROOT:?set DEW_ROOT to a clean Dewdrop checkout}" "$${DEW_SEED:?set DEW_SEED to the previous host compiler}" "$${DEW_REFERENCE:?set DEW_REFERENCE to the expected Linux x86-64 compiler}"; \
	case "$$(uname -sm)" in \
	  'Linux aarch64') arch=aarch64; host=a64linux; strip=x86_64-linux-gnu-strip; runner=qemu-x86_64;; \
	  'Linux x86_64') arch=x86_64; host=x86linux; strip=strip; runner=;; \
	  *) echo 'NOT_RUN unsupported host' >&2; exit 3;; \
	esac; \
	mkdir -p "$(OUT_DIR)"; \
	out=$$(mktemp -d "$$(cd "$(OUT_DIR)" && pwd)/dew-bootstrap.XXXXXXXX"); \
	omc=$$(realpath "$$OMC"); seed=$$(realpath "$$DEW_SEED"); ref=$$(realpath "$$DEW_REFERENCE"); \
	test -x "$$omc"; test -x "$$seed"; test -s "$$ref"; \
	if cmp -s "$$seed" "$$ref"; then echo 'Refusing target as seed' >&2; exit 2; fi; \
	test -z "$$(git -C "$$DEW_ROOT" status --porcelain)" || exit 2; \
	git -C "$$DEW_ROOT" rev-parse HEAD > "$$out/revision"; \
	git -C "$$DEW_ROOT" archive --format=tar "$$(cat "$$out/revision")" > "$$out/src.tar"; \
	mkdir "$$out/source"; tar -xf "$$out/src.tar" -C "$$out/source"; \
	export DEW_ROOT="$$out/source"; cd "$$DEW_ROOT"; \
	echo "output=$$out host=$$arch runner=$${runner:-native}"; cat "$$out/revision"; \
	sha256sum "$$omc" "$$seed" "$$ref" "$$out/src.tar" > "$$out/inputs.sha256"; \
	cat "$$out/inputs.sha256"; \
	set --; \
	while IFS= read -r src || test -n "$$src"; do \
		case "$$src" in ''|'#'*) continue;; /*|*..*|*[!A-Za-z0-9_./-]*) exit 2;; esac; \
		test -f "$$src"; set -- "$$@" "$$src"; \
	done < tooling/cli/sources_link.txt; \
	printf "%s\n" "$$@" > "$$out/link-inputs"; \
	test "$$#" -gt 0; \
	set --; \
	while IFS= read -r src || test -n "$$src"; do \
		case "$$src" in ''|'#'*) continue;; /*|*..*|*[!A-Za-z0-9_./-]*) exit 2;; esac; \
		test -f "self_host/$$src"; set -- "$$@" "self_host/$$src"; \
	done < self_host/sources.txt; \
	test "$$#" -gt 0; echo "self_host sources=$$#"; \
	"$$omc" --mode dew --dew-backend "$$seed" --target "$$host" "$$@" > "$$out/stage1.o"; \
	python3 scripts/native_link.py --bootstrap-linux "$$arch" "$$out/stage1.o" "$$out/stage1" --compiler "$$seed" --compiler-host; \
	( set --; while IFS= read -r src; do set -- "$$@" "$$src"; done < "$$out/link-inputs"; \
	  "$$omc" --mode dew --dew-backend "$$out/stage1" --target "$$host" "$$@" > "$$out/link-seed.o"; \
	  python3 scripts/native_link.py --bootstrap-linux "$$arch" "$$out/link-seed.o" "$$out/link-seed" --compiler "$$out/stage1" ); \
	"$$omc" --mode dew --dew-backend "$$out/stage1" --target "$$host" "$$@" > "$$out/stage2.o"; \
	python3 scripts/native_link.py --bootstrap-linux "$$arch" "$$out/stage2.o" "$$out/stage2" --compiler "$$out/stage1" --compiler-host; \
	"$$omc" --mode dew --dew-backend "$$out/stage2" --target x86linux "$$@" > "$$out/compiler.o"; \
	for src do cat "$$src"; echo; done > "$$out/joined.dew"; \
	"$$omc" --mode dew --dew-backend "$$out/stage2" --target x86linux "$$out/joined.dew" > "$$out/joined.o"; \
	cmp "$$out/compiler.o" "$$out/joined.o"; \
	mkdir "$$out/individual"; \
	for src do \
		direct=0; via=0; \
		"$$out/stage2" --target x86_64 --os linux "$$src" > "$$out/individual/direct.o" 2> "$$out/individual/direct.err" || direct=$$?; \
		"$$omc" --mode dew --dew-backend "$$out/stage2" --target x86linux "$$src" > "$$out/individual/omc.o" 2> "$$out/individual/omc.err" || via=$$?; \
		printf '%s\t%s\t%s\n' "$$direct" "$$via" "$$src" >> "$$out/individual.tsv"; \
		test "$$direct" -le 1; test "$$direct" = "$$via"; \
		cmp "$$out/individual/direct.o" "$$out/individual/omc.o"; \
		grep -q '^omc: using explicit upstream Dew backend' "$$out/individual/omc.err"; \
		tail -n +2 "$$out/individual/omc.err" | cmp - "$$out/individual/direct.err"; \
	done; \
	"$$out/link-seed" --compiler-host --target x86_64 --os linux --compiler "$$out/stage2" "$$out/compiler.o" -o "$$out/unstripped"; \
	"$$strip" -s --strip-section-headers --remove-section=.eh_frame --remove-section=.eh_frame_hdr --remove-section=.comment -o "$$out/dewdrop" "$$out/unstripped"; \
	$$runner "$$out/dewdrop" --target x86_64 --os linux "$$@" > "$$out/rebuilt.o"; \
	cmp "$$out/compiler.o" "$$out/rebuilt.o"; \
	sha256sum -c --quiet "$$out/inputs.sha256"; \
	sha256sum "$$out"/stage? "$$out"/*.o "$$out/dewdrop"; \
	cmp "$$ref" "$$out/dewdrop"; \
	echo 'PASS upstream Dewdrop x86-64 executable matches reference byte for byte'
