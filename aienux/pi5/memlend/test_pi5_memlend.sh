#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# All implementation and mutation subjects are seeded OM-2. QEMU devices,
# firmware, FIFOs, disassembly and the shell are test instruments only.
set -euo pipefail
cd "$(dirname "$0")/../../.."
root=$PWD
here=aienux/pi5/memlend
src=protocol/memlend/src
mkdir -p build/memlend
run=$(mktemp -d "$PWD/build/memlend/check.XXXXXXXX")
export TMPDIR=$run
pids=()
cleanup() {
  for pid in "${pids[@]}"; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
}
trap cleanup EXIT
trap 'exit 2' INT TERM
echo "Evidence $run"
date -u
uname -sm
git rev-parse HEAD
git status --short -- aienux/memlend "$here" aienux/spark/memlend.om aienux/units.tsv "$src"
sha256sum -c seed/out/omc.sha256
sha256sum ./seed/out/omc "$here"/*.sh aienux/units.tsv | tee "$run/sources.sha256"
for f in aienux/memlend/*.om "$here"/*.om aienux/spark/memlend.om "$src"/memlend_{linux,macos}_rt.om; do
  report=$(omega-inspector scan --strict --json "$f")
  grep -q '"verdict":"CLEAN"' <<< "$report"
  printf 'CLEAN %s\n' "$f"
done
grep -E '^(memlend_host|pi5_memlend|spark_memlend) ' aienux/units.tsv |
  sed -E 's/^[^ ]+ (@run )?//' | tr ' ' '\n' | sort -u |
  xargs sha256sum > "$run/inputs.sha256"
sha256sum "$src/memlend_server.om" "$src"/memlend_{linux,macos}_rt.om "$here"/*.om \
  aienux/pi5/dory2/m2/src/pi5_pe_gicv2.om >> "$run/inputs.sha256"

compile() {
  timeout -k 5 90 ./seed/out/omc < "$1" > "$2"
  chmod +x "$2"
}
host() {
  local parts
  parts=$(grep '^memlend_host @run ' aienux/units.tsv | cut -d' ' -f3-)
  cat $parts > "$run/host.om"
  compile "$run/host.om" "$run/host"
  timeout 15 "$run/host"
}
host

# A mutant must compile successfully and fail at the intended assertion.
# No files in the worktree are mutated.
mutant() {
  local name=$1 expected=$2 pattern=$3 got=0
  sed "$pattern" "$run/host.om" > "$run/$name.om"
  if cmp -s "$run/host.om" "$run/$name.om"; then exit 1; fi
  compile "$run/$name.om" "$run/$name"
  timeout 15 "$run/$name" || got=$?
  if [[ $got != "$expected" ]]; then
    echo "FAIL $name rc=$got expected=$expected" >&2
    exit 1
  fi
  echo "KILLED $name rc=$got"
}
mutant mac 13 's/ret bm_reply ML_ST_AUTH_DENY 0 0 0 0/ret bm_reply ML_ST_OK 0 0 0 0/'
mutant stale 34 's/or eq size 0 ne gen get Bgen i/eq size 0/'
mutant bounds 30 's/if gt n sub size off/if gt n size/'
mutant cas 26 's/ret bm_reply ML_ST_CAS_MISMATCH sid/ret bm_reply ML_ST_OK sid/'
mutant vendor 10 's/if ne vid 7776/if eq vid 0/'
mutant duplicate 54 's/if eq seq get Bserial i/if eq seq 0/'
echo "Rule 24 PASS"
# Recompose and rerun clean sources after the isolated mutations.
host
# Adapt the host test's stream fd only. STAT must not try to read the
# packed Hailo metadata as a body. macOS here is an emission check.
{
  cat si/directives/om2.om "$src/memlend_core.om"
  sed -E 's/= recv fd ml_rxhdr (.*) 0$/= read fd ml_rxhdr \1/' "$src/memlend_linux_rt.om"
  cat "$here/stat_client.om"
} > "$run/stat.om"
compile "$run/stat.om" "$run/stat"
"$run/host" stat | timeout 10 "$run/stat"
{
  echo 'target a64macos'
  cat si/directives/om2.om "$src"/memlend_{core,macos_rt}.om "$here/stat_client.om"
} > "$run/mac.om"
compile "$run/mac.om" "$run/mac"
file "$run/mac" | grep -Ei 'Mach-O.*arm64'
echo "Hailo STAT Linux PASS, Mac codegen PASS"

for board in pi5 spark; do
  for rep in a b; do
    sh "$here/build-efi.sh" "$run/$board-$rep.efi" "$board"
  done
  cmp "$run/$board-a.efi" "$run/$board-b.efi"
done
echo "Deterministic PE32+ ARM64 PASS"
# Use the existing Linux server op handlers, MAC, message framing, and
# mmap-backed slab allocator. Bind the stream to QEMU's guestfwd pipes.
{
  cat si/directives/om2.om "$src/memlend_core.om"
  sed -E '/^fn main /,$d; s/= send fd (.*) 16384$/= write 1 \1/; s/= recv fd (.*) 0$/= read fd \1/' "$src/memlend_server.om"
  cat "$here/peer.om"
} > "$run/peer.om"
compile "$run/peer.om" "$run/peer"
sha256sum "$run"/{host.om,host,peer.om,peer,stat.om,stat,mac.om,mac}
bios=${BIOS:-/usr/share/qemu-efi-aarch64/QEMU_EFI.fd}
sha256sum "$bios"
timeout 60 qemu-system-aarch64 --version
common=(-M virt,gic-version=2 -cpu cortex-a76 -m 768 -display none -no-reboot
        -bios "$bios" -device virtio-blk-device,drive=d0 -device virtio-gpu-pci,romfile=
        -device qemu-xhci,id=keys -device usb-kbd,bus=keys.0)
boot() {
  local node=$1 mac=$2
  shift 2
  mkfifo "$node.mon"
  timeout -k 5 90 qemu-system-aarch64 "${common[@]}" -monitor stdio \
    -serial "file:$node.log" -drive "if=none,id=d0,format=raw,readonly=on,file=fat:ro:$node" \
    -device "virtio-net-pci,netdev=n0,mac=52:54:00:00:00:$mac,romfile=" "$@" \
    <>"$node.mon" >"$node.monitor" 2>"$node.err" &
  pids+=("$!")
}
stage() {
  local node=$1
  mkdir -p "$node/EFI/BOOT"
  cp "$run/$node-a.efi" "$node/EFI/BOOT/BOOTAA64.EFI"
  head -c 16 /dev/zero > "$node/OMML.CFG"
}
ready() {
  local node=$1
  for _ in {1..350}; do
    if grep -q 'LENDER READY' "$node.log" 2>/dev/null; then break; fi
    if grep -Eq 'FAIL code|Exception|Synchronous Abort' "$node.log" 2>/dev/null; then break; fi
    sleep .2
  done
  cat "$node.err" "$node.log"
  for marker in 'GOP detected' 'EFI_PCI_IO_PROTOCOL probe complete' 'AllocatePages RAM arena ready' \
    'RAM ALLOC PUT GET CAS YIELD UDP Ethernet loopback CA PEER_LIST PASS' \
    'AUTH_DENY STALE_GEN BOUNDS CAS_MISMATCH VID_REJECT PASS' \
    'SNP Ethernet initialized' 'LENDER READY UDP+TCP port 14318'; do
    grep -Fq "$marker" "$node.log"
  done
  grep -Eq 'SUMMARY: HAILO NOT_FOUND PCI=[1-9][0-9]* RP1=0' "$node.log"
  if grep -Eq 'FAIL|Exception|Borrower unavailable' "$node.log"; then exit 1; fi
}
borrowed() {
  grep -Fq "$2 peer STAT PEER_REG PEER_LIST ALLOC PUT GET CAS YIELD STALE_GEN PASS" "$1.log"
  grep -Eq 'SNP TX=[1-9][0-9]* RX=[1-9][0-9]* TX_errors=0' "$1.log"
}
finish() {
  local pid
  for node in "$@"; do
    printf 'sendkey spc\n' 1<> "$node.mon"
    for _ in {1..60}; do
      if grep -q 'FreePages complete' "$node.log"; then break; fi
      sleep .2
    done
    grep -F 'Local yield' "$node.log"
    grep -F 'RAM erased and FreePages complete' "$node.log"
    printf 'quit\n' 1<> "$node.mon"
  done
  for pid in "${pids[@]}"; do wait "$pid"; done
  pids=()
}

# Two independent UEFI machines on an isolated Ethernet link. Each QEMU
# filter exports whole frames, including ARP. No host port, TAP or bridge.
pair() {
  local transport=$1 server=$2 client=$3
  mkdir "$run/$transport"
  cd "$run/$transport"
  stage pi5
  stage spark
  if [[ $transport == UDP ]]; then
    printf '\xc0\xa8\x01\xc0\xc0\xa8\x01\x6c\x37\xee\x00' >> pi5/OMML.CFG
    printf '\xc0\xa8\x01\x6c\xc0\xa8\x01\xc0\x37\xee\x02' >> spark/OMML.CFG
  fi
  mkfifo srx.in srx.out stx.in stx.out crx.out ctx.in
  ln -s stx.out crx.in
  ln -s srx.in ctx.out
  local filters=(-netdev user,id=n0,restrict=on
    -object filter-redirector,id=f1,netdev=n0,queue=tx,indev=rin
    -object filter-redirector,id=f2,netdev=n0,queue=rx,outdev=rout)
  boot "$server" 01 -chardev pipe,id=rin,path=srx -chardev pipe,id=rout,path=stx "${filters[@]}"
  ready "$server"
  boot "$client" 02 -chardev pipe,id=rin,path=crx -chardev pipe,id=rout,path=ctx "${filters[@]}"
  ready "$client"
  borrowed "$client" "$transport"
  finish "$client" "$server"
  echo "EMULATOR_VERIFIED $client -> $server $transport PASS"
}
pair TCP spark pi5
pair UDP pi5 spark
mkdir "$run/slirp"
cd "$run/slirp"
stage pi5
printf '\x0a\x00\x02\x0f\x0a\x00\x02\x64\x37\xee\x01' >> pi5/OMML.CFG
mkfifo link.in link.out
timeout 90 "$run/peer" <link.out >link.in 2>peer.log &
pids+=("$!")
boot pi5 03 -netdev user,id=n0,restrict=on,guestfwd=tcp:10.0.2.100:14318-pipe:link
ready pi5
borrowed pi5 TCP
grep -F 'HOST_PEER registration, released slab and stale GET confirmed' peer.log
finish pi5
cd "$root"
sha256sum --quiet -c "$run/inputs.sha256" "$run/sources.sha256"
echo "EMULATOR_VERIFIED pi5 -> host TCP guestfwd PASS"
echo "PI5_SILICON=NOT_RUN SPARK_SILICON=NOT_RUN"
date -u
