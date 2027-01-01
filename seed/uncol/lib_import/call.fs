// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton
[<DllImport("libab.so")>]
extern uint64 f1(uint64 a)
[<DllImport("libab.so")>]
extern uint64 f4(uint64 a, uint64 b, uint64 c, uint64 d)
[<DllImport("libab.so", EntryPoint="f6")>]
extern uint64 six(uint64 a, uint64 b, uint64 c, uint64 d, uint64 e, uint64 f)
[<DllImport("libab.so")>]
extern float mix(int32 a, float32 b, uint64 c, float d, sbyte e, float32 f)

let main () : int =
    let a = f1(5UL)
    let b = f4(1UL, 2UL, 3UL, 4UL)
    let c = six(1UL, 2UL, 3UL, 4UL, 5UL, 6UL)
    int (a + b + c)
