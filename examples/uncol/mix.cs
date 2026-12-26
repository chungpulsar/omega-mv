// SPDX-License-Identifier: MIT

class Program {
    static ulong helper(ulong x, ulong y) {
        ulong a = (x * 3 + y) ^ (x >> 2);
        if (a > 100) {
            return a - 17;
        } else {
            return a + 5;
        }
    }

    static ulong mix(ulong a, ulong b, ulong c) {
        ulong s = 0;
        for (ulong i = 0; i < c; i++) {
            s = s + helper(a + i, b ^ i);
        }
        return s;
    }

    static int Main() {
        return (int)(mix(7, 13, 10) & 255);
    }
}
