OUTPUT_FORMAT(binary)
SECTIONS {
  . = 0x7c00;
  .loader : { *(.start) *(.text*) *(.rodata*) *(.data*) *(.bss*) }
  ASSERT(. <= 0xdc00, "BIOS loader overlaps saved GRUB MBR")
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.llvm*) }
}
