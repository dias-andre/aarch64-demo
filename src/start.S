.section .text
.global _start

.equ UART_BASE, 0x09000000
.equ UART_DR, 0x00
.equ UART_FR, 0x18
.equ TXFF, (1 << 5)

_start:
  wfe
  ldr x0, =stack_top
  mov sp, x0

  ldr x1, =UART_BASE
  adr x0, message
  bl print_string

inf_loop:
  b inf_loop

print_string:
  ldr x1, =UART_BASE

loop_char:
  ldrb w2, [x0], #1
  cbz w2, end_print
  strb w2, [x1]
  b loop_char
wait_uart:
  ldr w3, [x1, #UART_FR]
  tst w3, #TXFF
  b.ne wait_uart

  strb w2, [x1, #UART_DR]
  b loop_char

end_print:
  ldr x1, =UART_BASE
  ret

.section .rodata
message: .ascii "Hello World from ARM64 hardware!\n"

.section .bss
.align 4
  stack:
    .space 16348
  stack_top:
