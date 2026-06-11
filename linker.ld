ENTRY(_start)

SECTIONS
{
  . = 0x40080000;
  _code_start = .;
  .text : {
    KEEP(*(.text.boot))
    *(.text)
  }

  .rodata : {
    *(.rodata .rodata.*)
  }

  .data : { 
    *(.data) 
  }
  .bss : ALIGN(16) {
    __bss_start = .;
    *(.bss .bss.*)
    __bss_end = .;
  }
  _code_end = .;

  /DISCARD/ : {
    *(.eh_frame)
    *(.eh_frame_hdr)
  }
}
