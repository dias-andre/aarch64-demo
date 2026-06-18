ENTRY(_start)

KERNEL_VMA = 0xFFFFFFFF80000000;

SECTIONS {
  . = KERNEL_VMA;
  _kernel_vma_start = .;
  .text : {
    KEEP(*(.text.entry))
    *(.text)
  }

  .rodata : ALIGN(4K) {
    *(.rodata*)
  }

  .data : ALIGN(4K) {
    *(.data*)
  }

  .bss : ALIGN(4K) {
    __bss_start = .;
    *(.bss*)
    __bss_end = .;
  }
  _kernel_vma_end = .;

  /DISCARD/ : {
      *(.eh_frame*)
      *(.note*)
      *(.comment*)
  }
}
