// Portions adapted from xv6-aarch64 (https://github.com/k-mrm/xv6-aarch64)
// Copyright (c) 2006-2019 Frans Kaashoek, Robert Morris, Russ Cox,
//                         Massachusetts Institute of Technology
// MIT License: see THIRD_PARTY_LICENSES
//
// interrupts and exceptions while in EL1(kernel mode) and EL0(user mod)
// come here
//
.section ".text"

.macro savereg
  // make room to save registers
  sub sp, sp, #272
  // save the registers
  stp x0, x1, [sp, #16 * 0]
  stp x2, x3, [sp, #16 * 1]
  stp x4, x5, [sp, #16 * 2]
  stp x6, x7, [sp, #16 * 3]
  stp x8, x9, [sp, #16 * 4]
  stp x10, x11, [sp, #16 * 5]
  stp x12, x13, [sp, #16 * 6]
  stp x14, x15, [sp, #16 * 7]
  stp x16, x17, [sp, #16 * 8]
  stp x18, x19, [sp, #16 * 9]
  stp x20, x21, [sp, #16 * 10]
  stp x22, x23, [sp, #16 * 11]
  stp x24, x25, [sp, #16 * 12]
  stp x26, x27, [sp, #16 * 13]
  stp x28, x29, [sp, #16 * 14]
  mrs x9, elr_el1
  mrs x10, spsr_el1
  add x11, sp, #272
  stp x30, x9, [sp, #16 * 15]
  stp x10, x11, [sp, #16 * 16]
.endm

.macro restorereg
  ldp x30, x9, [sp, #16 * 15]
  ldp x10, x11, [sp, #16 * 16]

  msr elr_el1, x9
  msr spsr_el1, x10

  ldp x0, x1, [sp, #16 * 0]
  ldp x2, x3, [sp, #16 * 1]
  ldp x4, x5, [sp, #16 * 2]
  ldp x6, x7, [sp, #16 * 3]
  ldp x8, x9, [sp, #16 * 4]
  ldp x10, x11, [sp, #16 * 5]
  ldp x12, x13, [sp, #16 * 6]
  ldp x14, x15, [sp, #16 * 7]
  ldp x16, x17, [sp, #16 * 8]
  ldp x18, x19, [sp, #16 * 9]
  ldp x20, x21, [sp, #16 * 10]
  ldp x22, x23, [sp, #16 * 11]
  ldp x24, x25, [sp, #16 * 12]
  ldp x26, x27, [sp, #16 * 13]
  ldp x28, x29, [sp, #16 * 14]
  add sp, sp, #272
.endm

.macro usavereg
  sub sp, sp, #272

  stp x0, x1, [sp, #16 * 0]
  stp x2, x3, [sp, #16 * 1]
  stp x4, x5, [sp, #16 * 2]
  stp x6, x7, [sp, #16 * 3]
  stp x8, x9, [sp, #16 * 4]
  stp x10, x11, [sp, #16 * 5]
  stp x12, x13, [sp, #16 * 6]
  stp x14, x15, [sp, #16 * 7]
  stp x16, x17, [sp, #16 * 8]
  stp x18, x19, [sp, #16 * 9]
  stp x20, x21, [sp, #16 * 10]
  stp x22, x23, [sp, #16 * 11]
  stp x24, x25, [sp, #16 * 12]
  stp x26, x27, [sp, #16 * 13]
  stp x28, x29, [sp, #16 * 14]

  mrs x9, elr_el1
  mrs x10, spsr_el1
  mrs x11, sp_el0

  stp x30, x9, [sp, #16 * 15]
  stp x10, x11, [sp, #16 * 16]
.endm

.macro urestorereg
  ldp x30, x9, [sp, #16 * 15]
  ldp x10, x11, [sp, #16 * 16]

  msr elr_el1, x9
  msr spsr_el1, x10
  msr sp_el0, x11

  ldp x0, x1, [sp, #16 * 0]
  ldp x2, x3, [sp, #16 * 1]
  ldp x4, x5, [sp, #16 * 2]
  ldp x6, x7, [sp, #16 * 3]
  ldp x8, x9, [sp, #16 * 4]
  ldp x10, x11, [sp, #16 * 5]
  ldp x12, x13, [sp, #16 * 6]
  ldp x14, x15, [sp, #16 * 7]
  ldp x16, x17, [sp, #16 * 8]
  ldp x18, x19, [sp, #16 * 9]
  ldp x20, x21, [sp, #16 * 10]
  ldp x22, x23, [sp, #16 * 11]
  ldp x24, x25, [sp, #16 * 12]
  ldp x26, x27, [sp, #16 * 13]
  ldp x28, x29, [sp, #16 * 14]

  add sp, sp, #272
.endm

.extern kerneltrap
.extern kernelirq
.extern usertrap
.extern userirq
.extern kernelserror

handle_sync_el1:
  savereg
  mov x0, sp
  bl kerneltrap
  restorereg
  eret

handle_irq_el1:
  savereg
  mov x0, sp
  bl kernelirq
  restorereg
  eret

handle_serror_el1:
    savereg
    mov x0, sp
    bl kernelserror
    b .

handle_sync_el0:
  usavereg
  mov x0, sp
  bl usertrap
  urestorereg
  eret

handle_irq_el0:
  usavereg
  mov x0, sp
  bl userirq

trapret:
  urestorereg
  eret

.global usertrapret
usertrapret:
  mov sp, x0
  b trapret

.global load_alltraps
.global get_exception_data

// Installs the exception table. isb makes it take effect right away.
load_alltraps:
  adr x0, alltraps
  msr vbar_el1, x0
  isb
  ret

get_exception_data:
  mrs x0, esr_el1
  mrs x1, far_el1
  ret

.global alltraps
.balign 2048

alltraps:
  // group 0, SP_EL0
  .balign 128
  b .
  .balign 128
  b .
  .balign 128
  b .
  .balign 128
  b .

  // group 1
  .balign 128 // SYNC
  b handle_sync_el1
  .balign 128 // IRQ
  b handle_irq_el1
  .balign 128 // FIQ
  b .
  .balign 128 // SError
  b handle_serror_el1

  // group 2 
  .balign 128
  b handle_sync_el0
  .balign 128
  b handle_irq_el0
  .balign 128
  b .
  .balign 128
  b .

  // group 3
  .balign 128
  b .
  .balign 128
  b .
  .balign 128
  b .

  // group 4
  .balign 128
  b .
  .balign 128
  b .
  .balign 128
  b .
  .balign 128
  b .
