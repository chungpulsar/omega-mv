# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# AIEN Prime Drag Race (bench/prime_race/): implementation-side protocol + conventional CPU baseline.
# Pure seeded OM-2 standalone module under bench/prime_race/. Picked up by `-include mk/*.mk`;
# not part of `all` or `test`. No C, no physics, no GPU, no libraries.
#
# prime-race-cpu        builds bench/prime_race/build/cpu_{base,fast,faithful,wheel30} via seed/out/omc
# prime-race-host-test  answers, labels and memory of all four entries (bench/prime_race/build.sh test)
ifndef PRIME_RACE_MK
PRIME_RACE_MK := 1
.PHONY: prime-race-cpu prime-race-host-test
PR_DIR = bench/prime_race
PR_BUILD = $(PR_DIR)/build
PR_OMC ?= seed/out/omc
PR_ENTRIES = base fast faithful wheel30

$(PR_BUILD)/cpu_%: $(PR_DIR)/cpu_%.om $(PR_DIR)/prime_race_impl.om $(PR_DIR)/cpu_base_main.om $(PR_DIR)/build.sh $(PR_OMC)
	@mkdir -p $(PR_BUILD)
	OMC=$(abspath $(PR_OMC)) bash $(PR_DIR)/build.sh $* $@
prime-race-cpu: $(PR_ENTRIES:%=$(PR_BUILD)/cpu_%)

prime-race-host-test: $(PR_OMC)
	OMC=$(abspath $(PR_OMC)) bash $(PR_DIR)/build.sh test
endif
