set(source "${CMAKE_CURRENT_SOURCE_DIR}/src")
set(headers "${CMAKE_CURRENT_SOURCE_DIR}/include")
set(shared "${CMAKE_CURRENT_SOURCE_DIR}/../shared/include")
set(boot "${CMAKE_CURRENT_SOURCE_DIR}/../boot")
set(tools "${CMAKE_CURRENT_SOURCE_DIR}/../qemu")
set(out "${CMAKE_BINARY_DIR}")

add_custom_command(OUTPUT "${out}/EFI64DOS.MB"
    COMMAND nasm -Werror -f bin "-I${headers}/" "-I$<TARGET_FILE_DIR:KERNEL.EXE>/"
            "${source}/multiboot.asm" -o "${out}/EFI64DOS.MB"
    DEPENDS KERNEL.EXE "${source}/multiboot.asm" "${headers}/layout.inc"
    VERBATIM)
add_custom_command(OUTPUT "${out}/efi64dos-bios.img"
    COMMAND nasm -Werror -f bin "-I${headers}/" "-I${out}/"
            "${source}/bios.asm" -o "${out}/efi64dos-bios.img"
    DEPENDS "${out}/EFI64DOS.MB" "${source}/bios.asm" "${headers}/layout.inc"
    VERBATIM)
add_custom_target(multiboot DEPENDS "${out}/EFI64DOS.MB")
add_custom_target(legacy DEPENDS "${out}/efi64dos-bios.img")

add_custom_command(OUTPUT fatboot.bin
    COMMAND nasm -Werror -f bin -DCONFIG_BOOT "-I${headers}/"
            "${source}/multiboot.asm" -o handoff.bin
    COMMAND nasm -Werror -f elf32 -DCONFIG_BOOT "-I${headers}/"
            "${source}/bios.asm" -o fatbios.o
    COMMAND "${CMAKE_C_COMPILER}" --target=i386-none-elf -m16 -Oz
            -ffreestanding -fno-stack-protector -fno-pic -mno-sse
            "-I${shared}" -c "${source}/fatboot.c" -o fatboot.o
    COMMAND ld.lld -m elf_i386 -T "${source}/boot.ld" fatbios.o fatboot.o -o fatboot.bin
    BYPRODUCTS handoff.bin fatbios.o fatboot.o
    DEPENDS "${source}/multiboot.asm" "${headers}/layout.inc" "${source}/bios.asm"
            "${source}/boot.ld" "${source}/fatboot.c" "${shared}/blcfg.h" "${shared}/boot_commands.h"
    VERBATIM)

if(AUTOEXEC_FILE STREQUAL "${EFI64DOS_WORKSPACE}/src/boot/AUTOEXEC.BAT")
    unset(AUTOEXEC_FILE CACHE)
endif()
set(AUTOEXEC_FILE "${boot}/AUTOEXEC.BAT" CACHE FILEPATH "Startup script for the disk and CD (empty to omit)")
if(AUTOEXEC_FILE)
    set(autoexec_args --autoexec "${AUTOEXEC_FILE}")
endif()
if(BUILD_BUNDLED_APPS)
    set(boot_apps --hello "$<TARGET_FILE:HELLO.EXE>" --sketch "$<TARGET_FILE:SKETCH.EXE>")
    set(boot_app_targets HELLO.EXE SKETCH.EXE)
endif()

function(add_boot_image target output)
    add_custom_command(OUTPUT "${out}/${output}"
        COMMAND python3 "${tools}/make_boot_disk.py" fatboot.bin "$<TARGET_FILE:BOOTX64.EFI>"
                "$<TARGET_FILE:KERNEL.EXE>" "${boot}/blcfg.plist" "${out}/${output}"
                ${boot_apps} ${autoexec_args} ${ARGN}
        DEPENDS fatboot.bin BOOTX64.EFI KERNEL.EXE ${boot_app_targets}
                "${tools}/make_boot_disk.py" "${tools}/make_boot_iso.py"
                "${boot}/blcfg.plist" ${AUTOEXEC_FILE}
        VERBATIM)
    add_custom_target(${target} DEPENDS "${out}/${output}")
endfunction()
add_boot_image(bootdisk efi64dos.img)
add_boot_image(bootiso efi64dos.iso --iso)
