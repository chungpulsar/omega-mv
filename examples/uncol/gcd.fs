// SPDX-License-Identifier: MIT

let gcd (a: uint64) (b: uint64) : uint64 =
    let mutable a = a
    let mutable b = b
    while b <> 0UL do
        let t = a % b
        a <- b
        b <- t
    a

let main () : int =
    int (gcd 1071UL 462UL &&& 255UL)
