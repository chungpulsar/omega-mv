<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Bazinga Coordination Helper (`tools/bazinga-coord/`)

Prevents duplicate AGY and Codex worktrees on the same `(repo, subsystem)` by maintaining a deterministic TSV claim ledger paired with the live local Bazinga (`zinga serve`) coordination store on port `8850`.

## Files

- `bazinga_claim.om` (Pure-OM-2, `omc --mode om2`): claim/dedup checker over deterministic TSV rows (`repo\tsubsystem\tbranch\tagent\tstatus\tupdated_utc`).
- `gate-bazinga-coord.sh`: compiles `bazinga_claim.om` twice (byte-identical check), runs `omega-inspector --strict`, exercises `claim`/`check`/`list`/`release`, verifies live `zinga verify` + `zinga sync` against `127.0.0.1:8850`, and kills 2 source mutants.

## Commands

```sh
./seed/out/omc --mode om2 --out /tmp/bazinga_claim < tools/bazinga-coord/bazinga_claim.om
chmod +x /tmp/bazinga_claim

/tmp/bazinga_claim list    <ledger.tsv>
/tmp/bazinga_claim check   <ledger.tsv> <repo> <subsystem>
/tmp/bazinga_claim claim   <ledger.tsv> <repo> <subsystem> <branch> <agent> <updated_utc>
/tmp/bazinga_claim release <ledger.tsv> <repo> <subsystem> <branch> <updated_utc>
```

Exit codes: `0` = OK/CLEAR, `2` = USAGE, `10` = `CLAIM_CONFLICT`, `11` = `RELEASE_MISS`, `12` = `IO_ERR`, `13` = `OVERFLOW`.

## Local Service (`aien-supervise`)

Store path: `~/.local/state/bazinga-coord/store` (keys under `~/.local/state/bazinga-coord/keys`, mode `700`; never commit private keys).
Unit file: `~/.config/aien-supervise/services/bazinga-coord.svc`:

```text
exec /usr/bin/setpriv --no-new-privs /home/drakestapleton/.local/bin/zinga serve /home/drakestapleton/.local/state/bazinga-coord/store 8850
dir /home/drakestapleton/.local/state/bazinga-coord
restart always
backoff 1 60
umask 0077
env HOME=/home/drakestapleton USER=drakestapleton LOGNAME=drakestapleton LANG=C.UTF-8
env PATH=/home/drakestapleton/.local/bin:/usr/local/bin:/usr/bin:/bin
```

Note: the prebuilt `/home/drakestapleton/.local/bin/zinga` (Dec 14 build) currently binds `0.0.0.0:8850` rather than `127.0.0.1:8850`. Clients connect on `127.0.0.1:8850`.
