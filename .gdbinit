set architecture aarch64
target remote :1234
layout asm
layout regs
break _start
break bootmain
