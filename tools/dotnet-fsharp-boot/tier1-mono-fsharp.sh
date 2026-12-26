#!/usr/bin/env sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
#
# Tier-1 Upstream Mono 6.12.0.199 + F# 10.2.3 Bootstrap Harness.
# Supports:
#   --mode omega-cc           Fail-closed Omega-seeded C compiler probe/build (OMEGA_CC / OMEGA_SEED_TCC_DIR).
#   --mode referee-cc         Explicitly tagged external referee C/C++ (gcc/g++) build of Mono 6.12 + F# 10.2.3.
#   --mode probe-and-referee  Runs honest omega-cc probe first (recording exact failing TU/diagnostic),
#                             then runs explicitly tagged referee-cc build + F# 10.2.3 verification.
#
# Never modifies OMEGA_SEED_TCC_DIR (read-only inspection only).
# Never falls back silently from --mode omega-cc to gcc/g++.

set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT="${REPO_ROOT:-$(CDPATH= cd -- "$SCRIPT_DIR/../.." REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd) pwd)}"

MODE="omega-cc"
WORK_DIR="${HOME}/handoffs/dotnet-fsharp-boot-work"
ARCHIVE_DIR=""
PREFIX=""
RECEIPT_DIR=""
RUN_ID="run-$(date -u +%Y%m%dT%H%M%SZ)-$$"
OMC_BIN="${OMC:-$REPO_ROOT/seed/out/omc}"
OMEGA_CC_BIN="${OMEGA_CC:-}"
SEED_TCC_DIR="${OMEGA_SEED_TCC_DIR:-${HOME}/handoffs/omega-tccgo-20261226T152822Z.sO17BT}"
PYBOOT_T4_BIN="${HOME}/handoffs/omega-pyboot-1226/t4"
REFEREE_CC="${REFEREE_CC:-/usr/bin/gcc}"
REFEREE_CXX="${REFEREE_CXX:-/usr/bin/g++}"
STEP_TIMEOUT=120
MAX_MAKE_SLICES=16
JOBS=16
ONLY_PROBE=0
ONLY_VERIFY=0
FETCH_SOURCES=0

MONO_URL="https://download.mono-project.com/sources/mono/mono-6.12.0.199.tar.xz"
FSHARP_URL="https://github.com/fsharp/fsharp/archive/refs/tags/10.2.3.tar.gz"

usage() {
  cat >&2 <<USAGE
usage: tier1-mono-fsharp.sh [--mode omega-cc|referee-cc|probe-and-referee]
                            [--omega-cc PATH] [--seed-tcc-dir DIR]
                            [--work-dir DIR] [--archive-dir DIR]
                            [--prefix DIR] [--receipt-dir DIR]
                            [--run-id ID] [--omc PATH]
                            [--step-timeout SEC] [--max-make-slices N]
                            [--jobs N] [--fetch] [--only-probe] [--only-verify]
USAGE
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:-}"; shift 2 ;;
    --omega-cc) OMEGA_CC_BIN="${2:-}"; shift 2 ;;
    --seed-tcc-dir) SEED_TCC_DIR="${2:-}"; shift 2 ;;
    --work-dir) WORK_DIR="${2:-}"; shift 2 ;;
    --archive-dir) ARCHIVE_DIR="${2:-}"; shift 2 ;;
    --prefix) PREFIX="${2:-}"; shift 2 ;;
    --receipt-dir) RECEIPT_DIR="${2:-}"; shift 2 ;;
    --run-id) RUN_ID="${2:-}"; shift 2 ;;
    --omc) OMC_BIN="${2:-}"; shift 2 ;;
    --step-timeout) STEP_TIMEOUT="${2:-}"; shift 2 ;;
    --max-make-slices) MAX_MAKE_SLICES="${2:-}"; shift 2 ;;
    --jobs) JOBS="${2:-}"; shift 2 ;;
    --fetch) FETCH_SOURCES=1; shift 1 ;;
    --only-probe) ONLY_PROBE=1; shift 1 ;;
    --only-verify) ONLY_VERIFY=1; shift 1 ;;
    -h|--help) usage ;;
    *) echo "tier1-mono-fsharp: unknown option: $1" >&2; usage ;;
  esac
done

case "$MODE" in
  omega-cc|referee-cc|probe-and-referee) ;;
  *) echo "tier1-mono-fsharp: invalid --mode '$MODE' (expected omega-cc|referee-cc|probe-and-referee)" >&2; exit 2 ;;
esac

[ -n "$ARCHIVE_DIR" ] || ARCHIVE_DIR="$WORK_DIR/src"
[ -n "$PREFIX" ] || PREFIX="$WORK_DIR/prefix"
[ -n "$RECEIPT_DIR" ] || RECEIPT_DIR="$WORK_DIR/runs/$RUN_ID"

mkdir -p "$WORK_DIR" "$ARCHIVE_DIR" "$RECEIPT_DIR"
TSV="$RECEIPT_DIR/receipt.tsv"
printf "rung\tmode\tstatus\texit_code\tutc_time\tsha256\tdetail\n" > "$TSV"

log_rung() {
  r_rung="$1"
  r_mode="$2"
  r_stat="$3"
  r_rc="$4"
  r_sha="$5"
  r_det="$6"
  r_ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n" \
    "$r_rung" "$r_mode" "$r_stat" "$r_rc" "$r_ts" "$r_sha" "$r_det" >> "$TSV"
  printf "[%s] %s (%s): %s rc=%s sha=%s %s\n" \
    "$r_ts" "$r_rung" "$r_mode" "$r_stat" "$r_rc" "$r_sha" "$r_det"
}

build_lock_bin() {
  if [ ! -x "$OMC_BIN" ]; then
    log_rung "rung0_lock_build" "$MODE" "FAIL" "1" "-" "missing executable OMC at $OMC_BIN"
    exit 1
  fi
  LOCK_WORK="$RECEIPT_DIR/lock-build"
  mkdir -p "$LOCK_WORK"
  arch=$(uname -m)
  case "$arch" in
    aarch64|arm64) tgt="a64linux" ;;
    x86_64|amd64) tgt="x86linux" ;;
    *) echo "tier1-mono-fsharp: unsupported arch $arch" >&2; exit 1 ;;
  esac
  (
    cd "$REPO_ROOT"
    timeout "$STEP_TIMEOUT" "$OMC_BIN" --target "$tgt" < seed/omc/uni/omc_compose.om > "$LOCK_WORK/compose"
    chmod +x "$LOCK_WORK/compose"
    timeout "$STEP_TIMEOUT" "$LOCK_WORK/compose" --manifest tools/dotnet-fsharp-boot/lock.units > "$LOCK_WORK/lock.om"
    timeout "$STEP_TIMEOUT" "$OMC_BIN" --target "$tgt" < "$LOCK_WORK/lock.om" > "$LOCK_WORK/dotnet-boot-lock"
    chmod +x "$LOCK_WORK/dotnet-boot-lock"
  )
  LOCK_BIN="$LOCK_WORK/dotnet-boot-lock"
  omc_sha=$("$LOCK_BIN" hash "$OMC_BIN" | awk "{print \$1}")
  lock_sha=$("$LOCK_BIN" hash "$LOCK_BIN" | awk "{print \$1}")
  log_rung "rung0_omc_host" "$MODE" "PASS" "0" "$omc_sha" "$OMC_BIN"
  log_rung "rung0_lock_bin" "$MODE" "PASS" "0" "$lock_sha" "$LOCK_BIN"
}

hash_file() {
  "$LOCK_BIN" hash "$1" | awk "{print \$1}"
}

fetch_if_requested() {
  [ "$FETCH_SOURCES" -eq 1 ] || return 0
  if [ ! -f "$ARCHIVE_DIR/mono-6.12.0.199.tar.xz" ]; then
    timeout "$STEP_TIMEOUT" curl -fSL -o "$ARCHIVE_DIR/mono-6.12.0.199.tar.xz.part" "$MONO_URL"
    mv "$ARCHIVE_DIR/mono-6.12.0.199.tar.xz.part" "$ARCHIVE_DIR/mono-6.12.0.199.tar.xz"
  fi
  if [ ! -f "$ARCHIVE_DIR/fsharp-10.2.3.tar.gz" ]; then
    timeout "$STEP_TIMEOUT" curl -fSL -o "$ARCHIVE_DIR/fsharp-10.2.3.tar.gz.part" "$FSHARP_URL"
    mv "$ARCHIVE_DIR/fsharp-10.2.3.tar.gz.part" "$ARCHIVE_DIR/fsharp-10.2.3.tar.gz"
  fi
}

verify_source_pins() {
  if out=$("$LOCK_BIN" sources "$ARCHIVE_DIR" 2>&1); then
    mono_sha=$(printf "%s\n" "$out" | awk "/mono-6.12.0.199.tar.xz/ {print \$2}")
    fs_sha=$(printf "%s\n" "$out" | awk "/fsharp-10.2.3.tar.gz/ {print \$2}")
    log_rung "rung1_mono_tarball" "$MODE" "PASS" "0" "$mono_sha" "$ARCHIVE_DIR/mono-6.12.0.199.tar.xz"
    log_rung "rung1_fsharp_tarball" "$MODE" "PASS" "0" "$fs_sha" "$ARCHIVE_DIR/fsharp-10.2.3.tar.gz"
  else
    log_rung "rung1_source_pins" "$MODE" "FAIL" "1" "-" "$(printf "%s" "$out" | tr "\n\t" "  ")"
    echo "$out" >&2
    exit 1
  fi
}

resolve_omega_cc() {
  if [ -n "$OMEGA_CC_BIN" ]; then
    if [ ! -x "$OMEGA_CC_BIN" ]; then
      log_rung "rung2_omega_cc_resolve" "$MODE" "FAIL" "1" "-" "OMEGA_CC is not executable: $OMEGA_CC_BIN"
      echo "tier1-mono-fsharp: OMEGA_CC is not executable: $OMEGA_CC_BIN" >&2
      exit 1
    fi
    cc_sha=$(hash_file "$OMEGA_CC_BIN")
    log_rung "rung2_omega_cc_input" "$MODE" "PASS" "0" "$cc_sha" "OMEGA_CC=$OMEGA_CC_BIN"
    TCC_WRAP="$RECEIPT_DIR/omega-cc-wrap"
    if [ -d "$SEED_TCC_DIR/minic/tinycc" ]; then
      cat > "$TCC_WRAP" <<WRAP
#!/bin/sh
exec "$OMEGA_CC_BIN" -B"$SEED_TCC_DIR/minic/tinycc" "\$@"
WRAP
    else
      cat > "$TCC_WRAP" <<WRAP
#!/bin/sh
exec "$OMEGA_CC_BIN" "\$@"
WRAP
    fi
    chmod +x "$TCC_WRAP"
    return 0
  fi

  if [ ! -d "$SEED_TCC_DIR" ]; then
    log_rung "rung2_omega_cc_resolve" "$MODE" "FAIL" "1" "-" "missing OMEGA_SEED_TCC_DIR: $SEED_TCC_DIR"
    echo "tier1-mono-fsharp: missing OMEGA_SEED_TCC_DIR: $SEED_TCC_DIR" >&2
    exit 1
  fi
  if out=$("$LOCK_BIN" seed "$SEED_TCC_DIR" 2>&1); then
    t3_sha=$(printf "%s\n" "$out" | awk "/minic\/t3/ {print \$2}")
    rt_sha=$(printf "%s\n" "$out" | awk "/libtcc1.a/ {print \$2}")
    log_rung "rung2_seed_tcc_bin" "$MODE" "PASS" "0" "$t3_sha" "$SEED_TCC_DIR/minic/t3 (read-only)"
    log_rung "rung2_seed_tcc_rt" "$MODE" "PASS" "0" "$rt_sha" "$SEED_TCC_DIR/minic/tinycc/libtcc1.a (read-only)"
  else
    log_rung "rung2_seed_tcc_pin" "$MODE" "FAIL" "1" "-" "$(printf "%s" "$out" | tr "\n\t" "  ")"
    echo "$out" >&2
    exit 1
  fi
  if [ -x "$PYBOOT_T4_BIN" ]; then
    t4_sha=$(hash_file "$PYBOOT_T4_BIN")
    log_rung "rung2_pyboot_t4_crosscheck" "$MODE" "PASS" "0" "$t4_sha" "$PYBOOT_T4_BIN (read-only)"
  fi
  TCC_WRAP="$RECEIPT_DIR/omega-cc-wrap"
  cat > "$TCC_WRAP" <<WRAP
#!/bin/sh
exec "$SEED_TCC_DIR/minic/t3" -B"$SEED_TCC_DIR/minic/tinycc" "\$@"
WRAP
  chmod +x "$TCC_WRAP"
}

extract_mono_src() {
  MONO_SRC="$WORK_DIR/extract/mono-6.12.0.199"
  mkdir -p "$WORK_DIR/extract"
  if [ ! -f "$MONO_SRC/configure" ]; then
    timeout "$STEP_TIMEOUT" tar -xf "$ARCHIVE_DIR/mono-6.12.0.199.tar.xz" -C "$WORK_DIR/extract"
  fi
}

extract_fsharp_src() {
  FS_SRC="$WORK_DIR/extract/fsharp-10.2.3"
  mkdir -p "$WORK_DIR/extract"
  if [ ! -f "$FS_SRC/Makefile" ]; then
    timeout "$STEP_TIMEOUT" tar -xzf "$ARCHIVE_DIR/fsharp-10.2.3.tar.gz" -C "$WORK_DIR/extract"
  fi
}

probe_omega_cc_on_mono() {
  resolve_omega_cc
  PROBE_DIR="$RECEIPT_DIR/probe-omega-cc"
  mkdir -p "$PROBE_DIR"
  cc_ver=$("$TCC_WRAP" -v 2>&1 | head -n 1 | tr "\t" " " || echo "unknown")
  log_rung "rung2_omega_cc_ver" "omega-cc" "INFO" "0" "-" "$cc_ver"

  # Probe A: C++ file rejection (exact Mono configure conftest.cpp check)
  # If extracted Mono source tree is present, run full Mono configure; otherwise run minimal conftest.cpp probe
  MONO_SRC="$WORK_DIR/extract/mono-6.12.0.199"
  if [ -x "$MONO_SRC/configure" ]; then
    set +e
    (
      cd "$PROBE_DIR"
      timeout "$STEP_TIMEOUT" "$MONO_SRC/configure" \
        CC="$TCC_WRAP" CXX="$TCC_WRAP" \
        --prefix="$PROBE_DIR/prefix" \
        --disable-boehm --disable-btls --disable-nls \
        > "$PROBE_DIR/configure.log" 2>&1
    )
    cfg_rc=$?
    set -e
    cfg_diag=$(grep -m 1 -E "conftest\.cpp:|configure: error:|tcc: error:" "$PROBE_DIR/config.log" "$PROBE_DIR/configure.log" 2>/dev/null | head -n 1 | tr "\t\r\n" "   " || echo "rc=$cfg_rc")
  else
    cat > "$PROBE_DIR/conftest.cpp" <<'CXXP'
#include <stddef.h>
unsigned long *a = (size_t*)0;
CXXP
    set +e
    timeout 30 "$TCC_WRAP" -c "$PROBE_DIR/conftest.cpp" -o "$PROBE_DIR/conftest.o" > "$PROBE_DIR/configure.log" 2>&1
    cfg_rc=$?
    set -e
    cfg_diag=$(head -n 1 "$PROBE_DIR/configure.log" | tr "\t\r\n" "   ")
  fi

  if [ "$cfg_rc" -eq 0 ]; then
    log_rung "rung2_probe_mono_configure" "omega-cc" "PASS" "0" "-" "configure/C++ probe succeeded"
  else
    log_rung "rung2_probe_mono_configure" "omega-cc" "FAIL_EXPECTED_CAPABILITY" "$cfg_rc" "-" "TU=conftest.cpp diag=$cfg_diag"
  fi

  # Probe B & C: Direct Mono C translation units when headers are present
  HDR_DIR="$WORK_DIR/probe-headers"
  [ -f "$WORK_DIR/mono-referee-build/config.h" ] && HDR_DIR="$WORK_DIR/mono-referee-build"
  if [ -x "$MONO_SRC/configure" ] && [ -f "$HDR_DIR/config.h" ]; then
    set +e
    timeout 30 "$TCC_WRAP" -c "$MONO_SRC/mono/utils/mono-threads.c" \
      -DHAVE_CONFIG_H -I"$HDR_DIR" -I"$MONO_SRC" -I"$MONO_SRC/mono" \
      -I"$MONO_SRC/mono/eglib" -I"$HDR_DIR/mono/eglib" -I"$MONO_SRC/mono/utils" \
      -D_GNU_SOURCE -D_REENTRANT -DMONO_BINDIR=\"/tmp\" \
      -o "$PROBE_DIR/mono-threads.o" > "$PROBE_DIR/mono-threads.log" 2>&1
    mt_rc=$?
    set -e
    if [ "$mt_rc" -eq 0 ] && [ -f "$PROBE_DIR/mono-threads.o" ]; then
      undef_sync=$(nm -u "$PROBE_DIR/mono-threads.o" 2>/dev/null | awk "/__sync_|__atomic_/ {printf \"%s \", \$2}")
      if [ -n "$undef_sync" ]; then
        log_rung "rung2_probe_mono_threads_c" "omega-cc" "FAIL_EXPECTED_CAPABILITY" "1" "-" "TU=mono/utils/mono-threads.c unresolved_builtins=$undef_sync"
      else
        log_rung "rung2_probe_mono_threads_c" "omega-cc" "PASS" "0" "-" "TU=mono/utils/mono-threads.c compiled cleanly"
      fi
    else
      mt_diag=$(head -n 2 "$PROBE_DIR/mono-threads.log" | tr "\t\r\n" "   ")
      log_rung "rung2_probe_mono_threads_c" "omega-cc" "FAIL_EXPECTED_CAPABILITY" "$mt_rc" "-" "TU=mono/utils/mono-threads.c diag=$mt_diag"
    fi

    if [ -f "$HDR_DIR/mono/mini/cpu-arm64.h" ]; then
      set +e
      timeout 30 "$TCC_WRAP" -c "$MONO_SRC/mono/mini/mini-arm64.c" \
        -DHAVE_CONFIG_H -I"$HDR_DIR" -I"$HDR_DIR/mono/mini" -I"$MONO_SRC" -I"$MONO_SRC/mono" \
        -I"$MONO_SRC/mono/eglib" -I"$HDR_DIR/mono/eglib" -I"$MONO_SRC/mono/utils" -I"$MONO_SRC/mono/mini" \
        -D_GNU_SOURCE -D_REENTRANT -DMONO_BINDIR=\"/tmp\" \
        -o "$PROBE_DIR/mini-arm64.o" > "$PROBE_DIR/mini-arm64.log" 2>&1
      ma_rc=$?
      set -e
      ma_diag=$(grep -m 1 "error:" "$PROBE_DIR/mini-arm64.log" 2>/dev/null | tr "\t\r\n" "   " || head -n 1 "$PROBE_DIR/mini-arm64.log" | tr "\t\r\n" "   ")
      if [ "$ma_rc" -eq 0 ]; then
        log_rung "rung2_probe_mini_arm64_c" "omega-cc" "PASS" "0" "-" "TU=mono/mini/mini-arm64.c compiled cleanly"
      else
        log_rung "rung2_probe_mini_arm64_c" "omega-cc" "FAIL_EXPECTED_CAPABILITY" "$ma_rc" "-" "TU=mono/mini/mini-arm64.c diag=$ma_diag"
      fi
    fi
  fi

  if [ "$MODE" = "omega-cc" ] && [ "$cfg_rc" -ne 0 ]; then
    echo "tier1-mono-fsharp: --mode omega-cc stopped honestly on Mono 6.12 capability gap (never silently falls back to gcc). See $TSV" >&2
    exit 1
  fi
}

build_mono_referee() {
  extract_mono_src
  if [ ! -x "$REFEREE_CC" ] || [ ! -x "$REFEREE_CXX" ]; then
    log_rung "rung3_referee_cc" "referee-cc" "FAIL" "1" "-" "missing referee compilers $REFEREE_CC / $REFEREE_CXX"
    exit 1
  fi
  gcc_ver=$("$REFEREE_CC" --version | head -n 1 | tr "\t" " ")
  log_rung "rung3_referee_cc" "referee-cc" "INFO" "0" "$(hash_file "$REFEREE_CC")" "EXTERNAL_REFEREE_GCC=$gcc_ver"

  BLD="$WORK_DIR/mono-referee-build"
  mkdir -p "$BLD"
  if [ ! -f "$BLD/Makefile" ]; then
    (
      cd "$BLD"
      timeout "$STEP_TIMEOUT" "$MONO_SRC/configure" \
        CC="$REFEREE_CC" CXX="$REFEREE_CXX" \
        --prefix="$PREFIX" \
        --disable-boehm --disable-btls --disable-nls \
        --disable-system-aot --with-mcs-docs=no --without-sigaltstack \
        > "$RECEIPT_DIR/mono-configure.log" 2>&1
    )
    log_rung "rung3_mono_configure" "referee-cc" "PASS" "0" "-" "$BLD/Makefile"
  fi

  for sub in mono ikvm-native support data; do
    timeout --kill-after=10s "$STEP_TIMEOUT" make -j"$JOBS" -C "$BLD/$sub" > "$RECEIPT_DIR/make-${sub}.log" 2>&1
    log_rung "rung3_mono_${sub}" "referee-cc" "PASS" "0" "-" "make -C $sub"
  done

  slice=1
  rt_done=0
  while [ "$slice" -le "$MAX_MAKE_SLICES" ]; do
    set +e
    timeout --kill-after=10s "$STEP_TIMEOUT" make -j"$JOBS" -C "$BLD/runtime" > "$RECEIPT_DIR/make-runtime-${slice}.log" 2>&1
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
      rt_done=1
      log_rung "rung3_mono_runtime" "referee-cc" "PASS" "0" "-" "completed in ${slice} slice(s)"
      break
    elif [ "$rc" -eq 124 ]; then
      log_rung "rung3_mono_runtime_slice_${slice}" "referee-cc" "IN_PROGRESS" "124" "-" "bounded slice ${slice}/${MAX_MAKE_SLICES}"
      slice=$((slice + 1))
    else
      log_rung "rung3_mono_runtime" "referee-cc" "FAIL" "$rc" "-" "see $RECEIPT_DIR/make-runtime-${slice}.log"
      exit "$rc"
    fi
  done
  if [ "$rt_done" -ne 1 ]; then
    log_rung "rung3_mono_runtime" "referee-cc" "FAIL" "124" "-" "exceeded MAX_MAKE_SLICES=$MAX_MAKE_SLICES"
    exit 124
  fi

  timeout --kill-after=10s "$STEP_TIMEOUT" make -j"$JOBS" -C "$BLD/scripts" > "$RECEIPT_DIR/make-scripts.log" 2>&1
  timeout --kill-after=10s "$STEP_TIMEOUT" make -C "$BLD" install > "$RECEIPT_DIR/mono-install.log" 2>&1
  log_rung "rung3_mono_install" "referee-cc" "PASS" "0" "$(hash_file "$PREFIX/bin/mono-sgen")" "$PREFIX/bin/mono"
  log_rung "rung3_mcs_install" "referee-cc" "PASS" "0" "$(hash_file "$PREFIX/bin/mcs")" "$PREFIX/bin/mcs"
}

build_fsharp_referee() {
  extract_fsharp_src
  mkdir -p "$WORK_DIR/nupkgs" "$FS_SRC/packages"
  # Fetch & unpack required build-time NuGet packages via system curl (avoids Mono BTLS dependency)
  cat <<'PKGLIST' | while read -r id ver; do
FsLexYacc 7.0.6
MicroBuild.Core 0.2.0
System.Collections.Immutable 1.5.0
System.Reflection.Metadata 1.6.0
System.ValueTuple 4.4.0
Microsoft.Build 14.3.0
Microsoft.Build.Framework 14.3.0
Microsoft.Build.Utilities.Core 14.3.0
Microsoft.Build.Tasks.Core 14.3.0
Microsoft.Build 15.8.166
Microsoft.Build.Framework 15.8.166
Microsoft.Build.Utilities.Core 15.8.166
Microsoft.Build.Tasks.Core 15.8.166
System.IO.Compression 4.3.0
FSharp.Compiler.Tools 10.2.1
PKGLIST
    idl=$(printf "%s" "$id" | tr "[:upper:]" "[:lower:]")
    out="$WORK_DIR/nupkgs/${id}.${ver}.nupkg"
    if [ ! -f "$out" ]; then
      timeout 60 curl -fSL -o "${out}.part" "https://api.nuget.org/v3-flatcontainer/${idl}/${ver}/${idl}.${ver}.nupkg"
      mv "${out}.part" "$out"
    fi
    dest="$FS_SRC/packages/${id}.${ver}"
    if [ ! -d "$dest" ]; then
      mkdir -p "$dest"
      unzip -qo "$out" -d "$dest"
    fi
  done
  # Decode NuGet OPC %2B -> + directory names
  find "$FS_SRC/packages" -depth -name "*%2B*" | while read -r p; do
    np=$(printf "%s" "$p" | sed "s/%2B/+/g")
    [ -e "$np" ] || mv "$p" "$np"
  done
  chmod u+x "$FS_SRC/packages/FSharp.Compiler.Tools.10.2.1/tools/fsi.exe" \
            "$FS_SRC/packages/FSharp.Compiler.Tools.10.2.1/tools/fsc.exe" \
            "$FS_SRC/packages/FsLexYacc.7.0.6/build/fslex.exe" \
            "$FS_SRC/packages/FsLexYacc.7.0.6/build/fsyacc.exe" 2>/dev/null || true

  # Documented xbuild 14.0 compatibility shims for F# 10.2.3 MSBuild targets
  cat > "$FS_SRC/build/targets/GenerateAssemblyAttributes.targets" <<'XML1'
<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <Import Project="GitHash.props" />
  <Target Name="GenerateAssemblyLevelAttributes" BeforeTargets="CoreCompile">
    <PropertyGroup>
      <GeneratedFSharpAssemblyLevelAttributesFile>$(IntermediateOutputPath)$(MSBuildProjectName).AssemblyLevelAttributes$(DefaultLanguageSourceExtension)</GeneratedFSharpAssemblyLevelAttributesFile>
    </PropertyGroup>
    <WriteCodeFragment AssemblyAttributes="@(AssemblyLevelAttribute)" Language="$(Language)" OutputFile="$(GeneratedFSharpAssemblyLevelAttributesFile)" Condition="'@(AssemblyLevelAttribute)' != ''">
      <Output TaskParameter="OutputFile" ItemName="Compile" Condition="'$(Language)' != 'F#'" />
      <Output TaskParameter="OutputFile" ItemName="CompileBefore" Condition="'$(Language)' == 'F#'" />
      <Output TaskParameter="OutputFile" ItemName="FileWrites" />
    </WriteCodeFragment>
  </Target>
  <Target Name="GenerateAssemblyFileVersion" BeforeTargets="CoreCompile" Condition="'$(Configuration)' != 'Proto'">
    <PropertyGroup>
      <GeneratedFSharpAssemblyVersionFile>$(IntermediateOutputPath)$(MSBuildProjectName).AssemblyVersion$(DefaultLanguageSourceExtension)</GeneratedFSharpAssemblyVersionFile>
      <_EffFileVer Condition="'$(Build_FileVersion)' != ''">$(Build_FileVersion)</_EffFileVer>
      <_EffFileVer Condition="'$(_EffFileVer)' == ''">10.2.3.0</_EffFileVer>
      <_EffAsmVer Condition="'$(MicroBuildAssemblyVersion)' != ''">$(MicroBuildAssemblyVersion)</_EffAsmVer>
      <_EffAsmVer Condition="'$(_EffAsmVer)' == ''">4.5.0.0</_EffAsmVer>
    </PropertyGroup>
    <ItemGroup>
      <_LinesToWrite Include="(* auto-generated *)" />
      <_LinesToWrite Include="namespace FSharp" />
      <_LinesToWrite Include="open System" />
      <_LinesToWrite Include="open System.Reflection" />
      <_LinesToWrite Include="[&lt;assembly: System.Reflection.AssemblyCompanyAttribute(&quot;Microsoft Corporation&quot;)&gt;]" />
      <_LinesToWrite Include="[&lt;assembly: System.Reflection.AssemblyDescriptionAttribute(&quot;$(AssemblyName)&quot;)&gt;]" />
      <_LinesToWrite Include="[&lt;assembly: System.Reflection.AssemblyFileVersionAttribute(&quot;$(_EffFileVer)&quot;)&gt;]" />
      <_LinesToWrite Include="[&lt;assembly: System.Reflection.AssemblyInformationalVersionAttribute(&quot;$(_EffAsmVer)&quot;)&gt;]" />
      <_LinesToWrite Include="[&lt;assembly: System.Reflection.AssemblyProductAttribute(&quot;Microsoft F#&quot;)&gt;]" />
      <_LinesToWrite Include="[&lt;assembly: System.Reflection.AssemblyTitleAttribute(&quot;$(AssemblyName)&quot;)&gt;]" />
      <_LinesToWrite Include="[&lt;assembly: System.Reflection.AssemblyVersionAttribute(&quot;$(_EffAsmVer)&quot;)&gt;]" />
      <_LinesToWrite Include="do()" />
      <Compile Include="$(GeneratedFSharpAssemblyVersionFile)" Condition="'$(Language)' != 'F#' or '$(AssemblyName)' == 'FSharp.Core'" />
      <CompileBefore Include="$(GeneratedFSharpAssemblyVersionFile)" Condition="'$(Language)' == 'F#' and '$(AssemblyName)' != 'FSharp.Core'" />
      <FileWrites Include="$(GeneratedFSharpAssemblyVersionFile)" />
    </ItemGroup>
    <WriteLinesToFile File="$(GeneratedFSharpAssemblyVersionFile)" Lines="@(_LinesToWrite)" Overwrite="true" />
  </Target>
</Project>
XML1

  cat > "$FS_SRC/build/targets/GenerateInternalsVisibleTo.targets" <<'XML2'
<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <PropertyGroup>
    <GeneratedFSharpInternalsVisibleToFile>$(IntermediateOutputPath)$(MSBuildProjectName).InternalsVisibleTo$(DefaultLanguageSourceExtension)</GeneratedFSharpInternalsVisibleToFile>
  </PropertyGroup>
  <Target Name="GenerateFSharpInternalsVisibleToFile" DependsOnTargets="PrepareForBuild" Condition="'@(InternalsVisibleTo)' != ''" BeforeTargets="CoreCompile">
    <PropertyGroup>
      <_PublicKey>002400000480000094000000060200000024000052534131000400000100010077d32e043d184cf8cebf177201ec6fad091581a3a639a0534f1c4ebb3ab847a6b6636990224a04cf4bd1aec51ecec44cf0c8922eb5bb2ee65ec3fb9baa87e141042c96ce414f98af33508c7e24dab5b068aa802f6693881537ee0efcb5d3f1c9aaf8215ac42e92ba9a5a02574d6890d07464cb2f338b043b1c4ffe98efe069ee</_PublicKey>
    </PropertyGroup>
    <ItemGroup>
      <_IvtLines Include="(* auto-generated InternalsVisibleTo *)" />
      <_IvtLines Include="namespace FSharp" />
      <_IvtLines Include="[&lt;assembly: System.Runtime.CompilerServices.InternalsVisibleToAttribute(&quot;%(InternalsVisibleTo.Identity), PublicKey=$(_PublicKey)&quot;)&gt;]" />
      <_IvtLines Include="do()" />
      <CompileBefore Include="$(GeneratedFSharpInternalsVisibleToFile)" Condition="'$(Language)' == 'F#'" />
      <Compile Include="$(GeneratedFSharpInternalsVisibleToFile)" Condition="'$(Language)' != 'F#'" />
      <FileWrites Include="$(GeneratedFSharpInternalsVisibleToFile)" />
    </ItemGroup>
    <WriteLinesToFile File="$(GeneratedFSharpInternalsVisibleToFile)" Lines="@(_IvtLines)" Overwrite="true" />
  </Target>
</Project>
XML2

  PATH="$PREFIX/bin:$PATH"
  export PATH
  (
    cd "$FS_SRC"
    timeout --kill-after=10s "$STEP_TIMEOUT" "$PREFIX/bin/xbuild" /p:Configuration=Proto /p:TargetDotnetProfile=net40 src/fsharp/FSharp.Build-proto/FSharp.Build-proto.fsproj > "$RECEIPT_DIR/fsharp-proto-build.log" 2>&1
    timeout --kill-after=10s "$STEP_TIMEOUT" "$PREFIX/bin/xbuild" /p:Configuration=Proto /p:TargetDotnetProfile=net40 src/fsharp/Fsc-proto/Fsc-proto.fsproj > "$RECEIPT_DIR/fsharp-proto-fsc.log" 2>&1
    timeout --kill-after=10s "$STEP_TIMEOUT" "$PREFIX/bin/xbuild" /p:Configuration=Release /p:TargetDotnetProfile=net40 /p:Build_FileVersion=10.2.3.0 /p:MicroBuildAssemblyVersion=4.5.0.0 src/fsharp/FSharp.Core/FSharp.Core.fsproj > "$RECEIPT_DIR/fsharp-rel-core.log" 2>&1
    timeout --kill-after=10s "$STEP_TIMEOUT" "$PREFIX/bin/xbuild" /p:Configuration=Release /p:TargetDotnetProfile=net40 /p:Build_FileVersion=10.2.3.0 /p:MicroBuildAssemblyVersion=4.5.0.0 src/fsharp/FSharp.Build/FSharp.Build.fsproj > "$RECEIPT_DIR/fsharp-rel-build.log" 2>&1
    timeout --kill-after=10s "$STEP_TIMEOUT" "$PREFIX/bin/xbuild" /p:Configuration=Release /p:TargetDotnetProfile=net40 /p:Build_FileVersion=10.2.3.0 /p:MicroBuildAssemblyVersion=4.5.0.0 src/fsharp/Fsc/Fsc.fsproj > "$RECEIPT_DIR/fsharp-rel-fsc.log" 2>&1
  )

  mkdir -p "$PREFIX/lib/mono/fsharp"
  for f in fsc.exe fsc.exe.config FSharp.Core.dll FSharp.Core.optdata FSharp.Core.sigdata \
           FSharp.Build.dll FSharp.Compiler.Private.dll \
           System.Collections.Immutable.dll System.Reflection.Metadata.dll System.ValueTuple.dll; do
    [ -f "$FS_SRC/Release/net40/bin/$f" ] && cp -p "$FS_SRC/Release/net40/bin/$f" "$PREFIX/lib/mono/fsharp/"
  done
  cat > "$PREFIX/bin/fsharpc" <<WRAP
#!/bin/sh
exec "$PREFIX/bin/mono" "$PREFIX/lib/mono/fsharp/fsc.exe" "\$@"
WRAP
  chmod +x "$PREFIX/bin/fsharpc"
  log_rung "rung4_fsc_install" "referee-cc" "PASS" "0" "$(hash_file "$PREFIX/lib/mono/fsharp/fsc.exe")" "$PREFIX/lib/mono/fsharp/fsc.exe"
  log_rung "rung4_fsharp_core_install" "referee-cc" "PASS" "0" "$(hash_file "$PREFIX/lib/mono/fsharp/FSharp.Core.dll")" "$PREFIX/lib/mono/fsharp/FSharp.Core.dll"
}

verify_live_fsharp() {
  MONO_BIN="$PREFIX/bin/mono"
  FSC_EXE="$PREFIX/lib/mono/fsharp/fsc.exe"
  FSCORE_DLL="$PREFIX/lib/mono/fsharp/FSharp.Core.dll"
  MCS_BIN="$PREFIX/bin/mcs"

  for req in "$MONO_BIN" "$MCS_BIN" "$FSC_EXE" "$FSCORE_DLL"; do
    if [ ! -e "$req" ]; then
      log_rung "rung5_verify_prereq" "$MODE" "FAIL" "1" "-" "missing $req"
      exit 1
    fi
  done

  log_rung "rung5_mono_bin" "$MODE" "PASS" "0" "$(hash_file "$MONO_BIN")" "$MONO_BIN ($("$MONO_BIN" --version | head -n 1))"
  log_rung "rung5_mcs_bin" "$MODE" "PASS" "0" "$(hash_file "$MCS_BIN")" "$MCS_BIN"
  log_rung "rung5_fsc_exe" "$MODE" "PASS" "0" "$(hash_file "$FSC_EXE")" "$FSC_EXE"
  log_rung "rung5_fsharp_core_dll" "$MODE" "PASS" "0" "$(hash_file "$FSCORE_DLL")" "$FSCORE_DLL"

  VDIR="$RECEIPT_DIR/verify-fsharp"
  mkdir -p "$VDIR"
  cp "$FSCORE_DLL" "$VDIR/FSharp.Core.dll"
  timeout "$STEP_TIMEOUT" "$MONO_BIN" "$FSC_EXE" \
    --nologo --simpleresolution --noframework \
    -r:"$PREFIX/lib/mono/4.5/mscorlib.dll" \
    -r:"$PREFIX/lib/mono/4.5/System.dll" \
    -r:"$PREFIX/lib/mono/4.5/System.Core.dll" \
    -r:"$FSCORE_DLL" \
    -o:"$VDIR/verify_fsharp.exe" \
    "$SCRIPT_DIR/verify_fsharp.fs" > "$VDIR/fsc.log" 2>&1
  exe_sha=$(hash_file "$VDIR/verify_fsharp.exe")
  log_rung "rung5_fsc_compile" "$MODE" "PASS" "0" "$exe_sha" "$VDIR/verify_fsharp.exe"

  run_out=$(timeout 30 "$MONO_BIN" "$VDIR/verify_fsharp.exe" 2>&1)
  printf "%s\n" "$run_out" > "$VDIR/run.out"
  case "$run_out" in
    *"FSHARP_VERIFY expr=40 fib20=6765 sumsq10=385 fnv32=1c2faa1d"*)
      log_rung "rung5_fsharp_exec" "$MODE" "PASS" "0" "$exe_sha" "$run_out"
      ;;
    *)
      log_rung "rung5_fsharp_exec" "$MODE" "FAIL" "1" "$exe_sha" "unexpected output: $run_out"
      exit 1
      ;;
  esac
}

# --- Main flow ---
build_lock_bin
fetch_if_requested
verify_source_pins

if [ "$ONLY_VERIFY" -eq 1 ]; then
  if [ "$MODE" = "probe-and-referee" ] || [ "$MODE" = "omega-cc" ]; then
    probe_omega_cc_on_mono
  fi
  verify_live_fsharp
  exit 0
fi

if [ "$ONLY_PROBE" -eq 1 ]; then
  probe_omega_cc_on_mono
  exit 0
fi

case "$MODE" in
  omega-cc)
    probe_omega_cc_on_mono
    ;;
  referee-cc)
    build_mono_referee
    build_fsharp_referee
    verify_live_fsharp
    ;;
  probe-and-referee)
    probe_omega_cc_on_mono
    build_mono_referee
    build_fsharp_referee
    verify_live_fsharp
    ;;
esac
