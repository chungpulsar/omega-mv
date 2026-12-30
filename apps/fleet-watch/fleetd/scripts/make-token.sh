#!/bin/sh
# Makes the owner's token for fleetd, once. The token stays in this file and is never printed.
set -eu
umask 077
dir="$HOME/.config/omega-fleet"
mkdir -p "$dir"
chmod 700 "$dir"
if [ -e "$dir/token" ] && [ "${1:-}" != "--new" ]; then
  echo "token: already there, left as it is (use --new to replace it)"
else
  od -An -tx1 -N32 /dev/urandom | tr -d ' \n' > "$dir/token.tmp"
  [ "$(wc -c < "$dir/token.tmp" | tr -d ' ')" = 64 ] || { rm -f "$dir/token.tmp"; echo "token: not made" >&2; exit 1; }
  mv -f "$dir/token.tmp" "$dir/token"
  echo "token: made"
fi
# For curl: curl -H "@$HOME/.config/omega-fleet/header" http://127.0.0.1:18500/api/v1/graph
{ printf 'Authorization: Bearer '; cat "$dir/token"; echo; } > "$dir/header.tmp"
mv -f "$dir/header.tmp" "$dir/header"
