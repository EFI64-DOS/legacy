OUTPUT_FORMAT(binary)
SECTIONS {
  . = 0x7c00;
  .loader : { *(.start) *(.text*) *(.rodata*) *(.data*) *(.bss*) }
  ASSERT(. <= 0xde00, "BIOS loader exceeds 49 sectors")
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.llvm*) }
}
