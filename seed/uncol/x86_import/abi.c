// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton
// seed/uncol/x86_import/abi.c: the foreign side of test_x86_import.sh. Each f<n> weighs its n arguments with
// distinct primes, so any swapped, lost or shifted argument changes the result, and faults on a misaligned stack.
// (This file is a C library on purpose: it is the other side of the calling convention under test.)
#include <stdint.h>
#include <stdbool.h>
#define A(k) uint64_t a##k
#define CHK if(((uintptr_t)__builtin_frame_address(0)&15)!=0) return 0xdead;\
  __asm__ volatile("movaps (%0),%%xmm0"::"r"(__builtin_frame_address(0)):"memory");
uint64_t f1(A(1)){CHK return a1*3;}
uint64_t f2(A(1),A(2)){CHK return a1*3+a2*5;}
uint64_t f3(A(1),A(2),A(3)){CHK return a1*3+a2*5+a3*7;}
uint64_t f4(A(1),A(2),A(3),A(4)){CHK return a1*3+a2*5+a3*7+a4*11;}
uint64_t f5(A(1),A(2),A(3),A(4),A(5)){CHK return a1*3+a2*5+a3*7+a4*11+a5*13;}
uint64_t f6(A(1),A(2),A(3),A(4),A(5),A(6)){CHK return a1*3+a2*5+a3*7+a4*11+a5*13+a6*17;}
uint64_t f7(A(1),A(2),A(3),A(4),A(5),A(6),A(7)){CHK return a1*3+a2*5+a3*7+a4*11+a5*13+a6*17+a7*19;}
uint64_t f8(A(1),A(2),A(3),A(4),A(5),A(6),A(7),A(8)){CHK return a1*3+a2*5+a3*7+a4*11+a5*13+a6*17+a7*19+a8*23;}
uint64_t f9(A(1),A(2),A(3),A(4),A(5),A(6),A(7),A(8),A(9)){CHK return a1*3+a2*5+a3*7+a4*11+a5*13+a6*17+a7*19+a8*23+a9*29;}
uint64_t f10(A(1),A(2),A(3),A(4),A(5),A(6),A(7),A(8),A(9),A(10)){CHK return a1*3+a2*5+a3*7+a4*11+a5*13+a6*17+a7*19+a8*23+a9*29+a10*31;}
uint64_t f16(A(1),A(2),A(3),A(4),A(5),A(6),A(7),A(8),A(9),A(10),A(11),A(12),A(13),A(14),A(15),A(16)){CHK return a1*3+a2*5+a3*7+a4*11+a5*13+a6*17+a7*19+a8*23+a9*29+a10*31+a11*37+a12*41+a13*43+a14*47+a15*53+a16*59;}
double mix(int32_t a,float b,uint64_t c,double d,int8_t e,float f){ return a*1000.0+b*100+c*10+d+e*0.5+f*0.25;}
/* every register the C rules let a function change is changed */
uint64_t scrub(uint64_t x){ __asm__ volatile("mov $-1,%%rax;mov %%rax,%%rcx;mov %%rax,%%rdx;mov %%rax,%%rsi;mov %%rax,%%rdi;mov %%rax,%%r8;mov %%rax,%%r9;mov %%rax,%%r10;mov %%rax,%%r11;"
 "pcmpeqd %%xmm0,%%xmm0;movaps %%xmm0,%%xmm1;movaps %%xmm0,%%xmm2;movaps %%xmm0,%%xmm3;movaps %%xmm0,%%xmm4;movaps %%xmm0,%%xmm5;movaps %%xmm0,%%xmm6;movaps %%xmm0,%%xmm7;movaps %%xmm0,%%xmm8;movaps %%xmm0,%%xmm9;movaps %%xmm0,%%xmm10;movaps %%xmm0,%%xmm11;movaps %%xmm0,%%xmm12;movaps %%xmm0,%%xmm13;movaps %%xmm0,%%xmm14;movaps %%xmm0,%%xmm15"
 :::"rax","rcx","rdx","rsi","rdi","r8","r9","r10","r11","xmm0","xmm1","xmm2","xmm3","xmm4","xmm5","xmm6","xmm7","xmm8","xmm9","xmm10","xmm11","xmm12","xmm13","xmm14","xmm15"); return x^1;}
__attribute__((naked)) bool rawbool(uint32_t x){ __asm__("mov %edi,%eax; and $1,%eax; or $0x55667700,%eax; ret"); }
int8_t sb(int8_t x){return x-1;} uint8_t ub(uint8_t x){return x+1;} int16_t ss(int16_t x){return x-1;} uint16_t us(uint16_t x){return x+1;}
int32_t si(int32_t x){return x-1;} uint32_t ui(uint32_t x){return x+1;} float ff(float x){return x*2;}
static int hits; void bump(void){hits++;} int nhits(void){return hits;}
uint64_t sumb(const uint8_t*p,uint64_t n){uint64_t s=0;for(uint64_t i=0;i<n;i++)s+=p[i];return s;}
