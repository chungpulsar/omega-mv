#!/usr/bin/env sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
#
# Tier-2 .NET VMR (dotnet/dotnet) source-build handoff checker & planner.
# Validates Tier-1 (Mono 6.12 + F# 10.2.3) outputs and checks prerequisites for
# handing off into Microsoft's unified dotnet/dotnet VMR source-build once an
# Omega-seeded C++20 toolchain (Clang/LLVM or GCC) and sufficient disk space exist.

set -eu

PREFIX=""
VMR_DIR=""
RECEIPT_DIR=""
OMEGA_CXX_BIN="${OMEGA_CXX:-}"
LOCK_BIN=""
REQUIRE_READY=0
MIN_DISK_GIB=40

usage() {
  cat >&2 <<USAGE
usage: tier2-vmr-handoff.sh --prefix DIR [--vmr-dir DIR] [--omega-cxx PATH]
                            [--lock-bin PATH] [--receipt-dir DIR]
                            [--min-disk-gib N] [--require-ready]
USAGE
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) PREFIX="${2:-}"; shift 2 ;;
    --vmr-dir) VMR_DIR="${2:-}"; shift 2 ;;
    --omega-cxx) OMEGA_CXX_BIN="${2:-}"; shift 2 ;;
    --lock-bin) LOCK_BIN="${2:-}"; shift 2 ;;
    --receipt-dir) RECEIPT_DIR="${2:-}"; shift 2 ;;
    --min-disk-gib) MIN_DISK_GIB="${2:-}"; shift 2 ;;
    --require-ready) REQUIRE_READY=1; shift 1 ;;
    -h|--help) usage ;;
    *) echo "tier2-vmr-handoff: unknown option: $1" >&2; usage ;;
  esac
done

[ -n "$PREFIX" ] || { echo "tier2-vmr-handoff: --prefix is required" >&2; exit 2; }

hash_file() {
  f="$1"
  if [ -n "$LOCK_BIN" ] && [ -x "$LOCK_BIN" ]; then
    "$LOCK_BIN" hash "$f" | awk "{print \$1}"
  else
    sha256sum "$f" | awk "{print \$1}"
  fi
}

if [ -n "$RECEIPT_DIR" ]; then
  mkdir -p "$RECEIPT_DIR"
  TSV="$RECEIPT_DIR/tier2-handoff.tsv"
else
  TSV=""
fi

emit_row() {
  line="$1	$2	$3	$4"
  printf "%s\n" "$line"
  if [ -n "$TSV" ]; then
    printf "%s\n" "$line" >> "$TSV"
  fi
}

if [ -n "$TSV" ]; then
  printf "check\tstatus\tdetail\tsha256\n" > "$TSV"
fi
printf "check\tstatus\tdetail\tsha256\n"

BLOCKERS=0

# 1. Tier-1 Mono + mcs + F# 10.2.3 artifacts
MONO_BIN="$PREFIX/bin/mono"
MCS_BIN="$PREFIX/bin/mcs"
FSC_EXE="$PREFIX/lib/mono/fsharp/fsc.exe"
FSCORE_DLL="$PREFIX/lib/mono/fsharp/FSharp.Core.dll"

if [ -x "$MONO_BIN" ]; then
  mono_sha=$(hash_file "$MONO_BIN")
  mono_ver=$("$MONO_BIN" --version 2>&1 | head -n 1 | tr "\t" " ")
  emit_row "tier1_mono" "PASS" "$MONO_BIN ($mono_ver)" "$mono_sha"
else
  emit_row "tier1_mono" "BLOCKED_PREREQ" "missing executable $MONO_BIN" "-"
  BLOCKERS=$((BLOCKERS + 1))
fi

if [ -x "$MCS_BIN" ]; then
  mcs_sha=$(hash_file "$MCS_BIN")
  emit_row "tier1_mcs" "PASS" "$MCS_BIN" "$mcs_sha"
else
  emit_row "tier1_mcs" "BLOCKED_PREREQ" "missing executable $MCS_BIN" "-"
  BLOCKERS=$((BLOCKERS + 1))
fi

if [ -f "$FSC_EXE" ]; then
  fsc_sha=$(hash_file "$FSC_EXE")
  emit_row "tier1_fsc_exe" "PASS" "$FSC_EXE" "$fsc_sha"
else
  emit_row "tier1_fsc_exe" "BLOCKED_PREREQ" "missing $FSC_EXE" "-"
  BLOCKERS=$((BLOCKERS + 1))
fi

if [ -f "$FSCORE_DLL" ]; then
  fscore_sha=$(hash_file "$FSCORE_DLL")
  emit_row "tier1_fsharp_core_dll" "PASS" "$FSCORE_DLL" "$fscore_sha"
else
  emit_row "tier1_fsharp_core_dll" "BLOCKED_PREREQ" "missing $FSCORE_DLL" "-"
  BLOCKERS=$((BLOCKERS + 1))
fi

# 2. Omega-seeded C++20 compiler check (required by CoreCLR / Roslyn native / LLVM / VMR)
if [ -n "$OMEGA_CXX_BIN" ] && [ -x "$OMEGA_CXX_BIN" ]; then
  tmp_dir=$(mktemp -d)
  cat > "$tmp_dir/probe_cxx20.cpp" <<CXXPROBE
#include <concepts>
template <typename T>
concept Integral = std::integral<T>;
template <Integral T>
consteval T add_one(T x) { return x + 1; }
int main() { return add_one(0) == 1 ? 0 : 1; }
CXXPROBE
  if timeout 30 "$OMEGA_CXX_BIN" -std=c++20 "$tmp_dir/probe_cxx20.cpp" -o "$tmp_dir/probe_cxx20" >/dev/null 2>&1 \
     && timeout 10 "$tmp_dir/probe_cxx20" >/dev/null 2>&1; then
    cxx_sha=$(hash_file "$OMEGA_CXX_BIN")
    emit_row "tier2_omega_cxx20" "PASS" "$OMEGA_CXX_BIN (-std=c++20 concepts+consteval OK)" "$cxx_sha"
  else
    emit_row "tier2_omega_cxx20" "BLOCKED_PREREQ" "$OMEGA_CXX_BIN failed C++20 concepts/consteval probe" "-"
    BLOCKERS=$((BLOCKERS + 1))
  fi
  rm -rf "$tmp_dir"
else
  emit_row "tier2_omega_cxx20" "BLOCKED_PREREQ" "OMEGA_CXX unset or non-executable (CoreCLR/VMR requires Omega-seeded C++20 compiler)" "-"
  BLOCKERS=$((BLOCKERS + 1))
fi

# 3. Native build tools for VMR source-build
for tool in cmake ninja make git pkg-config; do
  if p=$(command -v "$tool" 2>/dev/null); then
    emit_row "host_tool_$tool" "PASS" "$p" "-"
  else
    emit_row "host_tool_$tool" "BLOCKED_PREREQ" "missing $tool" "-"
    BLOCKERS=$((BLOCKERS + 1))
  fi
done

# 4. Disk headroom check (full dotnet/dotnet VMR source-build needs >= 40 GiB free)
check_path="$PREFIX"
[ -d "$check_path" ] || check_path="$(dirname "$PREFIX")"
[ -d "$check_path" ] || check_path="$HOME"
avail_kb=$(df -Pk "$check_path" | awk "NR==2 {print \$4}")
avail_gib=$((avail_kb / 1048576))
if [ "$avail_gib" -ge "$MIN_DISK_GIB" ]; then
  emit_row "disk_headroom" "PASS" "${avail_gib} GiB free >= ${MIN_DISK_GIB} GiB" "-"
else
  emit_row "disk_headroom" "BLOCKED_PREREQ" "${avail_gib} GiB free < ${MIN_DISK_GIB} GiB required for VMR source-build" "-"
  BLOCKERS=$((BLOCKERS + 1))
fi

# 5. Optional VMR checkout inspection
if [ -n "$VMR_DIR" ]; then
  if [ -x "$VMR_DIR/prep-source-build.sh" ] && [ -x "$VMR_DIR/build.sh" ]; then
    vmr_rev=$(git -C "$VMR_DIR" rev-parse HEAD 2>/dev/null || echo "untracked")
    emit_row "vmr_checkout" "PASS" "$VMR_DIR @ $vmr_rev" "-"
  else
    emit_row "vmr_checkout" "BLOCKED_PREREQ" "$VMR_DIR missing prep-source-build.sh or build.sh" "-"
    BLOCKERS=$((BLOCKERS + 1))
  fi
else
  emit_row "vmr_checkout" "NOT_RUN" "no --vmr-dir provided (clone https://github.com/dotnet/dotnet at target release tag)" "-"
fi

if [ "$BLOCKERS" -eq 0 ]; then
  emit_row "tier2_handoff_verdict" "READY" "all Tier-1 and Tier-2 prerequisites verified" "-"
  exit 0
else
  emit_row "tier2_handoff_verdict" "BLOCKED_PREREQ" "$BLOCKERS prerequisite(s) unmet; see README.md for Tier-2 VMR source-build sequence" "-"
  if [ "$REQUIRE_READY" -eq 1 ]; then
    exit 1
  fi
  exit 0
fi
