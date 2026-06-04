ENTRY(_start)

SECTIONS
{
  . = 0x40000000;
  .text : {
    KEEP(*(.text.boot))
    *(.text)
  }

  .data : { *(.data) }
  .bss : { 
    . = ALIGN(16);
    *(.bss) 
  }
}
