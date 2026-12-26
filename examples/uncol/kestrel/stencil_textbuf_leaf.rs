// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Tern leaf compute kernel extracted from stencil-textbuf (lib/textbuf/src/lines.rs).

const BYTE_LF: u8 = 10;
const BYTE_CR: u8 = 13;

#[repr(C)]
pub struct Point {
    pub line: u32,
    pub col: u32,
}

fn is_break_byte(b: u8) -> bool {
    b == BYTE_LF || b == BYTE_CR
}

fn count_breaks_prefix(bytes: &[u8], limit: u64) -> u64 {
    let mut n = limit;
    if n > (bytes.len() as u64) {
        n = bytes.len() as u64;
    }
    let mut cnt: u64 = 0;
    let mut i: u64 = 0;
    while i < n {
        let b = bytes[i as usize];
        if b == BYTE_LF {
            cnt = cnt + 1;
            i = i + 1;
        } else if b == BYTE_CR {
            cnt = cnt + 1;
            if (i + 1) < n && bytes[(i + 1) as usize] == BYTE_LF {
                i = i + 2;
            } else {
                i = i + 1;
            }
        } else {
            i = i + 1;
        }
    }
    cnt
}

fn count_before(bytes: &[u8], at: u64) -> u64 {
    let split = at > 0 && at < (bytes.len() as u64) && bytes[(at - 1) as usize] == BYTE_CR && bytes[at as usize] == BYTE_LF;
    let base = count_breaks_prefix(bytes, at);
    if split {
        base - 1
    } else {
        base
    }
}

fn nth_break_end(bytes: &[u8], n: u64) -> i64 {
    if n == 0 {
        return 0;
    }
    let len = bytes.len() as u64;
    let mut seen: u64 = 0;
    let mut i: u64 = 0;
    while i < len {
        let b = bytes[i as usize];
        if b == BYTE_LF {
            seen = seen + 1;
            i = i + 1;
            if seen == n {
                return i as i64;
            }
        } else if b == BYTE_CR {
            seen = seen + 1;
            if (i + 1) < len && bytes[(i + 1) as usize] == BYTE_LF {
                i = i + 2;
            } else {
                i = i + 1;
            }
            if seen == n {
                return i as i64;
            }
        } else {
            i = i + 1;
        }
    }
    -1
}

fn offset_to_point(bytes: &[u8], at: u64) -> Point {
    let line = count_before(bytes, at);
    let line_start = nth_break_end(bytes, line) as u64;
    Point {
        line: line as u32,
        col: (at - line_start) as u32,
    }
}

#[no_mangle]
pub extern "C" fn kestrel_textbuf_point_pack(at: u64) -> u64 {
    let doc = b"ab\ncd\r\nef\rgh";
    let pt = offset_to_point(doc, at);
    ((pt.line as u64) << 32) | (pt.col as u64)
}

#[no_mangle]
pub extern "C" fn kestrel_textbuf_checksum() -> u64 {
    let doc = b"ab\ncd\r\nef\rgh";
    let mut acc: u64 = count_breaks_prefix(doc, doc.len() as u64);
    for at in 0..=12 {
        let p = kestrel_textbuf_point_pack(at as u64);
        acc = (acc * 131).wrapping_add(p);
    }
    let mut bflag: u64 = 0;
    if is_break_byte(10) && is_break_byte(13) && !is_break_byte(65) {
        bflag = 1;
    }
    let e4 = nth_break_end(doc, 4) as u64;
    acc ^ (e4 & 255) ^ (bflag << 56)
}
