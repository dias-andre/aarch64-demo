.extern bootmain
.section .text.boot, "ax"
.global _start

.equ UART_BASE, 0x09000000
.equ UART_DR, 0x00
.equ UART_FR, 0x18
.equ TXFF, (1 << 5)

_start:
  // save the device tree pointer
  mov x19, x0
  // read cpu id, stop slave cores
  mrs x1, mpidr_el1
  and x1, x1, #3
  cbz x1, boot

1: wfe
  b 1b

boot:
  // set top of stack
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
  bl bootmain

inf_loop:
  b inf_loop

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

.global enable_mmu
// Turns the MMU on. Each isb makes sure the new register values
// are in effect before the next instructions run.
enable_mmu:
  ldr x1, =0xFF00
  msr mair_el1, x1

  ldr x1, =0x2B0103010
  msr tcr_el1, x1

  msr ttbr0_el1, x0
  msr ttbr1_el1, x0

  isb

  mrs x0, sctlr_el1
  orr x0, x0, #1
  msr sctlr_el1, x0
  isb
  ret

.section .rodata
message: .asciz "Hello World from ARM64 hardware!\n"

.section .bss
.align 4
  stack:
    .space 65536
  stack_top:
