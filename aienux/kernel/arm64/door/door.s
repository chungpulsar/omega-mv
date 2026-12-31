; SPDX-License-Identifier: MIT
; Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
; door.s: the doorway between the Aienux kernel and one program. Written in asm2 language.
; x0 = context, 64 words: 0..30 program x0..x30, 31 its stack, 32 pc, 33 state, 34 ESR, 35 FAR, 36 how it came back
; (1 call or fault, 2 clock, 3 other), 40..51 kernel x19..x30, 52 kernel stack, 53 kernel vectors.
  str.x x19 x0 40
  str.x x20 x0 41
  str.x x21 x0 42
  str.x x22 x0 43
  str.x x23 x0 44
  str.x x24 x0 45
  str.x x25 x0 46
  str.x x26 x0 47
  str.x x27 x0 48
  str.x x28 x0 49
  str.x x29 x0 50
  str.x x30 x0 51
  get.sp x9
  str.x x9 x0 52
  r.vbar x9
  str.x x9 x0 53
  adr x9 VEC
  w.vbar x9
  movz.x x9 16 1
  w.cpacr x9
  movz.x x9 0 0
  w.cntk x9
  w.pmu x9
  w.ctx x0
  ldr.x x9 x0 31
  w.spu x9
  ldr.x x9 x0 32
  w.elr x9
  ldr.x x9 x0 33
  w.spsr x9
  isb
  ldr.x x1 x0 1
  ldr.x x2 x0 2
  ldr.x x3 x0 3
  ldr.x x4 x0 4
  ldr.x x5 x0 5
  ldr.x x6 x0 6
  ldr.x x7 x0 7
  ldr.x x8 x0 8
  ldr.x x9 x0 9
  ldr.x x10 x0 10
  ldr.x x11 x0 11
  ldr.x x12 x0 12
  ldr.x x13 x0 13
  ldr.x x14 x0 14
  ldr.x x15 x0 15
  ldr.x x16 x0 16
  ldr.x x17 x0 17
  ldr.x x18 x0 18
  ldr.x x19 x0 19
  ldr.x x20 x0 20
  ldr.x x21 x0 21
  ldr.x x22 x0 22
  ldr.x x23 x0 23
  ldr.x x24 x0 24
  ldr.x x25 x0 25
  ldr.x x26 x0 26
  ldr.x x27 x0 27
  ldr.x x28 x0 28
  ldr.x x29 x0 29
  ldr.x x30 x0 30
  ldr.x x0 x0 0
  eret
:SAVE
  str.x x1 x0 36
  str.x x2 x0 2
  str.x x3 x0 3
  str.x x4 x0 4
  str.x x5 x0 5
  str.x x6 x0 6
  str.x x7 x0 7
  str.x x8 x0 8
  str.x x9 x0 9
  str.x x10 x0 10
  str.x x11 x0 11
  str.x x12 x0 12
  str.x x13 x0 13
  str.x x14 x0 14
  str.x x15 x0 15
  str.x x16 x0 16
  str.x x17 x0 17
  str.x x18 x0 18
  str.x x19 x0 19
  str.x x20 x0 20
  str.x x21 x0 21
  str.x x22 x0 22
  str.x x23 x0 23
  str.x x24 x0 24
  str.x x25 x0 25
  str.x x26 x0 26
  str.x x27 x0 27
  str.x x28 x0 28
  str.x x29 x0 29
  str.x x30 x0 30
  r.tmp x1
  str.x x1 x0 0
  r.spu x1
  str.x x1 x0 31
  r.elr x1
  str.x x1 x0 32
  r.spsr x1
  str.x x1 x0 33
  r.esr x1
  str.x x1 x0 34
  r.far x1
  str.x x1 x0 35
  ldr.x x9 x0 53
  w.vbar x9
  isb
  ldr.x x9 x0 52
  set.sp x9
  ldr.x x19 x0 40
  ldr.x x20 x0 41
  ldr.x x21 x0 42
  ldr.x x22 x0 43
  ldr.x x23 x0 44
  ldr.x x24 x0 45
  ldr.x x25 x0 46
  ldr.x x26 x0 47
  ldr.x x27 x0 48
  ldr.x x28 x0 49
  ldr.x x29 x0 50
  ldr.x x30 x0 51
  movz.x x0 0 0
  ret
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
:VEC
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 1 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 2 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  w.tmp x0
  r.ctx x0
  str.x x1 x0 1
  movz.x x1 3 0
  b SAVE
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
  .w 0
