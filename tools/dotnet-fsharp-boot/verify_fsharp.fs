// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Deterministic F# 10.2.3 + Mono 6.12 verification program (algebraic types,
// recursion, pattern matching, higher-order folds, checked arithmetic).

module VerifyFSharp

type Expr =
    | Lit of int64
    | Add of Expr * Expr
    | Mul of Expr * Expr
    | Neg of Expr

let rec eval (e: Expr) : int64 =
    match e with
    | Lit n -> n
    | Add (a, b) -> eval a + eval b
    | Mul (a, b) -> eval a * eval b
    | Neg x -> -(eval x)

let rec fib (n: int) : int64 =
    let rec loop k a b =
        if k <= 0 then a else loop (k - 1) b (a + b)
    loop n 0L 1L

let fnv1a32 (values: int64 list) : uint32 =
    let step (h: uint32) (v: int64) =
        let x = uint32 (v &&& 0xFFFFFFFFL)
        (h ^^^ x) * 16777619u
    List.fold step 2166136261u values

[<EntryPoint>]
let main _argv =
    let expr = Add (Mul (Lit 6L, Lit 7L), Neg (Lit 2L))
    let rExpr = eval expr
    let rFib20 = fib 20
    let squares = [ for i in 1L .. 10L -> i * i ]
    let rSumSq = List.sum squares
    let digest = fnv1a32 [ rExpr; rFib20; rSumSq ]
    printfn "FSHARP_VERIFY expr=%d fib20=%d sumsq10=%d fnv32=%08x" rExpr rFib20 rSumSq digest
    if rExpr = 40L && rFib20 = 6765L && rSumSq = 385L && digest = 0x1c2faa1du then
        0
    else
        printfn "FSHARP_VERIFY_MISMATCH"
        1
