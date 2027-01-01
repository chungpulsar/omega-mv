// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton
class Call {
    [DllImport("libab.so")]
    static extern ulong f2(ulong a, ulong b);
    [DllImport("libab.so")]
    static extern ulong f3(ulong a, ulong b, ulong c);
    [DllImport("libab.so")]
    static extern ulong f5(ulong a, ulong b, ulong c, ulong d, ulong e);
    static int Main() {
        ulong a = f2(1UL, 2UL);
        ulong b = f3(1UL, 2UL, 3UL);
        ulong c = f5(1UL, 2UL, 3UL, 4UL, 5UL);
        return (int)(a + b + c);
    }
}
