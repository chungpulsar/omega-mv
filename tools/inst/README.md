<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# inst: short instructions in codebook ids 041-099

One bounded instruction, written as words from a fixed list and sent as three digits per word. It is for an agent
outside our own that cannot read the shared record. Our own agents keep using the record plus a one-digit wake.

```sh
sh tools/codebook/build.sh && sh tools/inst/build.sh
CB=tools/codebook/codebook-v2.tsv
printf 'inst find ticket ushort 0x 0 1 f end\n'        | build/inst/inst enc $CB   # 041043068022024025026040005
printf '041042070065043071044066072005\n' | build/inst/inst dec $CB
#   inst draft campaign tweet find engineer follow account network end
python3 tools/inst/test.py ; sh tools/words/mutate.sh inst
```

- **Words.** `codebook-v2.tsv` is codebook v1, byte for byte, plus 50 rows: `041` opens an instruction, `042-064` are
  verbs, `065-085` objects, `086-090` modifiers. `091-099` are free. `codebook ext` checks that v1 is a prefix.
- **Grammar.** `inst (verb (object | modifier | number)*)+ end`, at most 31 words. A number is `ushort 0x` and three hex
  digits, or `ulong 0x` and four. The first design (DRA-504) wrote one verb, but its own example has three, so a message
  may hold several.
- **Refusals.** `ERR syntax`, `ERR len`, `ERR digit`, `ERR long`, `ERR unknown N`, `ERR grammar N`, with N the position of
  the first bad word. Nothing is guessed, and free English is not translated.
- **No authority.** `stop` here is a word in a request. Codebook v2 has its own hash, so lines signed under v1 stay v1.

The word list is new: only five verbs and five objects of the 2026-11-09 proposal survive in its notes. Its measured token
savings belong to that list and were not measured again for this one.
