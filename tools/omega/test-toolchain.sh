#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton
# Linux host acceptance. x86_64 via binfmt on ARM is emulation.
set -eu
src=$PWD
dir=$(cd "$1" && pwd)
version=$2
(cd "$dir" && sha256sum --quiet -c SHA256SUMS.txt)
w=$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXXXX")
trap 'rm -rf "$w"' EXIT
cd "$w"
mkdir home tmp
export HOME="$w/home" TMPDIR="$w/tmp" PATH=/usr/bin:/bin OMEGA_GPU=cpu
unset OMPKG_OMC OMC OMEGA_LIB OMEGA_SHARE
offline_build() {
  bwrap --unshare-all --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 --dev /dev --tmpfs /tmp --bind "$w" "$w" --chdir "$w" "$@"
}
printf 'tile\nop mxfp4_gemv\n' > input.tile
printf 'fn main to int\nret missing\nend\n' >bad.om
for host in linux-aarch64 linux-x86_64 macos-arm64; do
  case "$host" in
    linux-aarch64) cpu=aarch64; ext=; machine=183 ;;
    linux-x86_64) cpu=x86_64; ext=-x86_64; machine=62 ;;
    macos-arm64) cpu=macos-arm64; ext=-macos ;;
  esac
  export OMEGA_CPU="$cpu"
  p="$w/moved $host"
  mkdir "$p"
  tar xzf "$dir/omega-$version-$host.tar.gz" -C "$p"
  (cd "$p" && sha256sum --quiet -c SHA256SUMS)
  cmp "$p/bin/omc" "$src/seed/out/omc$ext"
  test "$(readlink "$p/bin/omgc")" = omc
  test "$(readlink "$p/bin/ompkg")" = omega-toolchain
  test "$(readlink "$p/bin/omc")" = "../lib/$cpu/omc"
  test -x "$p/bin/omc"
  cmp "$p/CURRENT.tsv" "$src/si/release/CURRENT.tsv"
  (cd "$src" && sha256sum --quiet -c "$p/RUNTIME-SOURCES.sha256")
  (cd "$p" && find . -type f ! -name SHA256SUMS -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | cmp - SHA256SUMS)
  test -x "$p/bin/ompkg" && test -x "$p/lib/$cpu/ompkg"
  if test "$host" = macos-arm64; then
    file "$p/lib/$cpu/ompkg" | grep 'Mach-O.*arm64'
    echo "macOS execution NOT_RUN"
    continue
  fi
  cli="$p/bin/omega-toolchain"
  "$cli" run "$src/si/packages/examples/hello.om" | grep -x 'omega 55'
  "$cli" tile --chip sm121 --cert "$host.cert" < input.tile | grep '^TILE_CHECK PASS '
  if "$cli" check bad.om; then exit 1; else test "$?" = 3; fi
  for part in reaction graph; do
    case "$part" in
      reaction) sample=rx_r10_omega ;;
      graph) sample=rx_capability_graph ;;
    esac
    cp "$src/tests/runtime/$sample.om" main.om
    printf 'name\tconsumer\nversion\t%s\nprefix\trx_\ncaps\tstdio\nentry\tmain.om\ndeps\tshared@%s,%s@%s\n' "$version" "$version" "$part" "$version" >omega.pkg
    offline_build "$cli" build . --out "$w/app"
    offline_build "$p/bin/ompkg" build . --out "$w/second"
    cmp app second
    rm second
    test "$(od -An -tu2 -j18 -N2 app | tr -d ' ')" = "$machine"
    ./app
    if test "$cpu" = aarch64; then
      bwrap --unshare-all --clearenv --ro-bind "$w/app" /app --chdir / /app
    fi
    mv app "$host-$part"
  done
  printf 'name\tconsumer\nversion\t%s\nprefix\trx_\ncaps\tstdio\nentry\tmain.om\ndeps\tshared@%s,reaction@%s,graph@%s\n' "$version" "$version" "$version" "$version" >omega.pkg
  offline_build "$cli" build . --out "$w/both"
  ./both
  rm both
  if test "$cpu" = aarch64; then
    offline_build "$cli" build . --target x86linux --out "$w/cross"
    test "$(od -An -tu2 -j18 -N2 cross | tr -d ' ')" = 62
    ./cross
  fi
  mv "$p/share/runtime/shared" "$p/absent"
  if offline_build "$cli" build . --out "$w/missing"; then exit 1; fi
  test ! -e missing
  if (cd "$p" && sha256sum --quiet -c SHA256SUMS 2>/dev/null); then exit 1; fi
done
cmp linux-aarch64.cert linux-x86_64.cert
echo "PASS relocated Linux kits, explicit machine IDs, offline project builds and missing dependency controls"
