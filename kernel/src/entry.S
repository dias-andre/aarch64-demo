.extern kernelmain

.section ".text.entry", "ax"
.global _start

.equ UART_BASE, 0x09000000
.equ UART_DR, 0x00
.equ UART_FR, 0x18
.equ TXFF, (1 << 5)

_start:
  mov x19, x0

  mrs x1, mpidr_el1
  and x1, x1, #3
  cbz x1, entry

idle:
  wfe
  b idle

entry:
  ldr x0, =stack_top
  mov sp, x0
  
  mrs x0, cpacr_el1
  orr x0, x0, #(3 << 20)
  msr cpacr_el1, x0

  ldr x1, =UART_BASE
  adr x0, message
  bl print_string

clear_bss:
  ldr x1, =__bss_start
  ldr x2, =__bss_end
  mov x3, #0

check:
  cmp x1, x2
  b.ge jump
  str x3, [x1], #8
  b check

jump:
  mov x0, x19
  bl kernelmain

print_string:
  ldr x1, =UART_BASE

loop_char:
  ldrb w2, [x0], #1
  cbz w2, end_print

wait_uart:
  ldr w3, [x1, #UART_FR]
  tst w3, #TXFF
  b.ne wait_uart

  strb w2, [x1, #UART_DR]
  b loop_char

end_print:
  ldr x1, =UART_BASE
  ret

.section ".text"
.global load_page_table
// Switches to the kernel page tables.
// isb: apply the register change before going on.
// tlbi + dsb + isb: forget old translations and wait until that is done.
load_page_table:
  ldr x1, =0xFF00
  msr mair_el1, x1

  ldr x1, =0x2B0103010
  msr tcr_el1, x1
  isb

  msr ttbr1_el1, x0
  isb

  tlbi vmalle1is
  dsb ish
  isb
  ret

.section ".rodata"
  message: .asciz "Reached kernel entry!\n"

.section ".bss"
.align 4
  stack:
    .space 16384
  stack_top:
