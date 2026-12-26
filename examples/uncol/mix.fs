// SPDX-License-Identifier: MIT

let helper (x: uint64) (y: uint64) : uint64 =
    let a = (x * 3UL + y) ^^^ (x >>> 2)
    if a > 100UL then
        a - 17UL
    else
        a + 5UL

let mix (a: uint64) (b: uint64) (c: uint64) : uint64 =
    let mutable s = 0UL
    let mutable i = 0UL
    while i < c do
        s <- s + helper (a + i) (b ^^^ i)
        i <- i + 1UL
    s

let main () : int =
    int (mix 7UL 13UL 10UL &&& 255UL)
