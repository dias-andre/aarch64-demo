// Based on code of xv6-aarch64
// interrupts and exceptions while in EL1(kernel mode) and EL0(user mod)
// come here
//

.extern exception_handler
.section ".text"

handle_sync_el1:
  sub sp, sp, #32
  stp x0, x1, [sp]

  bl exception_handler
  ldp x0, x1, [sp]
  add sp, sp, #32
  eret

.global load_vbar
load_vbar:
  adr x0, exception_vector_table
  msr vbar_el1, x0
  isb
  ret

.global exception_vector_table
.balign 2048
exception_vector_table:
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
  .balign 128
  b handle_sync_el1
  .balign 128
  b .
  .balign 128
  b .
  .balign 128

  // group 2 
  .balign 128
  b .
  .balign 128
  b .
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
