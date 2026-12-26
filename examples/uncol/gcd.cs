// SPDX-License-Identifier: MIT

class Program {
    static ulong gcd(ulong a, ulong b) {
        while (b != 0) {
            ulong t = a % b;
            a = b;
            b = t;
        }
        return a;
    }

    static int Main() {
        return (int)(gcd(1071, 462) & 255);
    }
}
