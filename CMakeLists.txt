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
            "-I${shared}" "-I${EFI64DOS_WORKSPACE}/efs/include" -c "${source}/fatboot.c" -o fatboot.o
    COMMAND ld.lld -m elf_i386 -T "${source}/boot.ld" fatbios.o fatboot.o -o fatboot.bin
    BYPRODUCTS handoff.bin fatbios.o fatboot.o
    DEPENDS "${EFI64DOS_WORKSPACE}/efs/include/efs_boot.h" "${EFI64DOS_WORKSPACE}/efs/include/efs.h"
            "${source}/multiboot.asm" "${headers}/layout.inc" "${source}/bios.asm"
            "${source}/boot.ld" "${source}/fatboot.c" "${shared}/desktop_preferences.h" "${shared}/blcfg.h" "${shared}/boot_commands.h"
    VERBATIM)

set(init "${EFI64DOS_WORKSPACE}/runit")
file(GLOB_RECURSE init_files CONFIGURE_DEPENDS "${init}/etc/*")
set(boot_apps --app "${out}/classpath.jar")
foreach(extra IN LISTS INSTALLER_EXTRA_FILES)
    get_filename_component(input "${extra}" ABSOLUTE BASE_DIR "${EFI64DOS_WORKSPACE}")
    list(APPEND boot_apps --app "${input}")
    list(APPEND boot_app_targets "${input}")
endforeach()
if(BUILD_BUNDLED_APPS)
    list(APPEND boot_apps --app "${out}/TCC.EXE")
    list(APPEND boot_app_targets tcc-guest "${out}/TCC.EXE")
    set(demo "${EFI64DOS_WORKSPACE}/tinycc/examples/DEMO.C")
    list(APPEND boot_apps --app "${demo}")
    list(APPEND boot_app_targets "${demo}")
    foreach(app HELLO SKETCH CURSES DOOM QUAKE NANO)
        list(APPEND boot_apps --app "$<TARGET_FILE:${app}.EXE>")
        list(APPEND boot_app_targets ${app}.EXE)
    endforeach()
endif()

# The image builder runs on the host even in the freestanding cross build.
find_program(EFS_HOST_CC NAMES cc clang REQUIRED NO_CMAKE_FIND_ROOT_PATH)
set(efs "${EFI64DOS_WORKSPACE}/efs")
add_custom_command(OUTPUT efsctl
    COMMAND "${EFS_HOST_CC}" -std=c11 -O2 "-I${efs}/include"
            "${efs}/src/efs.c" "${efs}/tools/efsctl.c" -o efsctl
    DEPENDS "${efs}/src/efs.c" "${efs}/include/efs.h" "${efs}/tools/efsctl.c"
    VERBATIM)

# Carry the SDK and libc notices with the compiler embedded in the guest.
set(pkgconf_notice "${EFI64DOS_WORKSPACE}/pkgconf/upstream/COPYING")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${pkgconf_notice}")
file(READ "${pkgconf_notice}" pkgconf_text)
set(sdk_notice "${EFI64DOS_WORKSPACE}/system/LICENSE.MIT")
set(libc_notice "${EFI64DOS_WORKSPACE}/musl-libc/COPYRIGHT")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${sdk_notice}" "${libc_notice}")
set(ncurses_notice "${EFI64DOS_WORKSPACE}/ncurses/upstream/COPYING")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${ncurses_notice}")
file(READ "${ncurses_notice}" ncurses_text)
file(READ "${sdk_notice}" sdk_text)
file(READ "${libc_notice}" libc_text)
file(GENERATE OUTPUT "${out}/SDK-LICENSE.txt"
     CONTENT "EFI64-DOS SDK contributions\n\n${sdk_text}\nUpstream musl notices\n\n${libc_text}\nUpstream ncurses notices\n\n${ncurses_text}\nUpstream pkgconf notices\n\n${pkgconf_text}")

set(DEVELOPER_TOOLS_ROOT "" CACHE PATH "Staged guest Git, NASM and Rust commands for tools-bootdisk")
function(add_boot_image target output)
    if(target STREQUAL "autotools-bootdisk")
        if(NOT BUILD_BUNDLED_APPS)
            list(APPEND boot_apps --app "${out}/TCC.EXE")
            list(APPEND boot_app_targets tcc-guest "${out}/TCC.EXE")
        endif()
        list(APPEND boot_app_targets autotools-guest "${CMAKE_BINARY_DIR}/autotools/guest.stamp")
    endif()
    if(target STREQUAL "perl-bootdisk")
        list(APPEND boot_app_targets perl-guest "${CMAKE_BINARY_DIR}/perl/guest.stamp")
    endif()
    if(target STREQUAL "tools-bootdisk")
        if(EXISTS "${DEVELOPER_TOOLS_ROOT}/usr/bin/rustc.exe")
            file(GLOB_RECURSE native_files CONFIGURE_DEPENDS
                 "${DEVELOPER_TOOLS_ROOT}/usr/lib/rustlib/*")
            list(APPEND boot_apps --native-rust "${DEVELOPER_TOOLS_ROOT}")
            list(APPEND boot_app_targets ${native_files}
                 "${DEVELOPER_TOOLS_ROOT}/usr/bin/rustc.exe"
                 "${DEVELOPER_TOOLS_ROOT}/usr/bin/cargo.exe"
                 "${DEVELOPER_TOOLS_ROOT}/usr/bin/efi64dos-rust-link.exe")
            set(tool_files usr/share/RUST-LICENSE.txt)
            if(EXISTS "${DEVELOPER_TOOLS_ROOT}/bin/NASM.EXE")
                list(APPEND tool_files bin/NASM.EXE usr/share/NASM-LICENSE.txt)
            endif()
        elseif(EXISTS "${DEVELOPER_TOOLS_ROOT}/usr/bin/git.exe" AND NOT EXISTS "${DEVELOPER_TOOLS_ROOT}/bin/rustc.exe")
            set(tool_files)
            if(EXISTS "${DEVELOPER_TOOLS_ROOT}/bin/NASM.EXE")
                list(APPEND tool_files bin/NASM.EXE usr/share/NASM-LICENSE.txt)
            endif()
        else()
            set(tool_files bin/NASM.EXE bin/cargo.exe bin/rustc.exe usr/lib/rustlink.kd
                           usr/share/NASM-LICENSE.txt usr/share/RUST-LICENSE.txt)
        endif()
        if(EXISTS "${DEVELOPER_TOOLS_ROOT}/usr/bin/git.exe")
            list(APPEND tool_files usr/bin/git.exe usr/bin/git-remote-https.exe usr/share/GIT-LICENSE.txt)
        endif()
        foreach(file IN LISTS tool_files)
            list(APPEND boot_apps --app "${DEVELOPER_TOOLS_ROOT}/${file}")
            list(APPEND boot_app_targets "${DEVELOPER_TOOLS_ROOT}/${file}")
        endforeach()
    endif()
    if(target STREQUAL "gcc-bootdisk")
        list(APPEND boot_apps --app "$<TARGET_FILE:GCC.EXE>")
        get_target_property(gcc_files gcc-guest EDOS_FILES)
        foreach(file IN LISTS gcc_files)
            list(APPEND boot_apps --app "${file}")
        endforeach()
        if(TARGET binutils-guest)
            get_target_property(binutils_files binutils-guest EDOS_FILES)
            foreach(file IN LISTS binutils_files)
                list(APPEND boot_apps --app "${file}")
            endforeach()
            list(APPEND boot_app_targets binutils-guest ${binutils_files})
        endif()
        get_target_property(runtime_libs GCC.EXE RUNTIME_ARCHIVES)
        list(APPEND boot_app_targets ${runtime_libs} gcc-guest GCC.EXE ${gcc_files})
        if(NOT BUILD_BUNDLED_APPS)
            list(APPEND boot_apps --app "${out}/TCC.EXE" --app "${EFI64DOS_WORKSPACE}/tinycc/examples/DEMO.C")
            list(APPEND boot_app_targets tcc-guest "${out}/TCC.EXE" "${EFI64DOS_WORKSPACE}/tinycc/examples/DEMO.C")
        endif()
    endif()
    if(target STREQUAL "installer-iso")
        set(INSTALLER_MANIFEST "${SETUP_PROFILE}")
        set(demo "${EFI64DOS_WORKSPACE}/tinycc/examples/DEMO.C")
        set(boot_apps --app "${out}/classpath.jar" --app "${out}/TCC.EXE" --app "${demo}")
        set(boot_app_targets tcc-guest "${out}/TCC.EXE" "${demo}")
    endif()
    if(NOT target STREQUAL "installer-iso")
        list(APPEND boot_apps --app "$<TARGET_FILE:gnu_make>")
        list(APPEND boot_app_targets gnu_make "${out}/make.exe")
    endif()
    foreach(target commands_runtime pax1 gnu_tar gnu_pax gnu_cpio)
        list(APPEND boot_apps --app "$<TARGET_FILE:${target}>")
        list(APPEND boot_app_targets ${target})
    endforeach()
    list(APPEND boot_apps --app "${out}/ca-certificates.crt")
    list(APPEND boot_app_targets tls-roots "${out}/ca-certificates.crt")
    file(STRINGS "${EFI64DOS_WORKSPACE}/gnu/coreutils/commands.txt" commands)
    file(STRINGS "${EFI64DOS_WORKSPACE}/system/utils/tools/commands.txt" extra_commands)
    foreach(command IN LISTS commands extra_commands)
        list(APPEND boot_apps --app "$<TARGET_FILE:gnu_${command}>")
        list(APPEND boot_app_targets gnu_${command})
    endforeach()
    get_target_property(pkgconf_files pkgconf_cmd EDOS_FILES)
    list(APPEND boot_app_targets pkgconf)
    set(sdk_files ${pkgconf_files} "${out}/SDK-LICENSE.txt"
        "${CMAKE_BINARY_DIR}/ncurses/generated/target/curses.h" "${shared}/edos.h"
        "$<TARGET_FILE:ncurses>" "$<TARGET_FILE:efi64dos_musl>")
    foreach(header dlfcn.h edos_tls.h edos_syscall.h efi64dos.h os_api.h account.h)
        list(APPEND sdk_files "${CMAKE_BINARY_DIR}/musl-libc/edos/include/${header}")
    endforeach()
    foreach(file IN LISTS sdk_files)
        list(APPEND boot_apps --app "${file}")
        list(APPEND boot_app_targets "${file}")
    endforeach()
    if(TARGET gui-icons)
        get_target_property(icon_pack gui-icons PACK_FILE)
        list(APPEND boot_apps --app "${icon_pack}")
        list(APPEND boot_app_targets gui-icons "${icon_pack}")
    endif()
    list(APPEND boot_apps --app "${out}/OPENSSL.EXE" --app "${out}/libcrypto.dynll" --app "${out}/libssl.dynll")
    list(APPEND boot_app_targets OPENSSL.EXE "${out}/OPENSSL.EXE" "${out}/libcrypto.dynll" "${out}/libssl.dynll")
    foreach(tool RUNIT RUNSVDIR JAVA INSMOD RMMOD DMESG LOGIN PASSWD SU SUDO CHPASSWD USERADD CHAGE GUI EXPLORER NOTES TASKMGR PREFS)
        list(APPEND boot_apps --app "$<TARGET_FILE:${tool}.EXE>")
        list(APPEND boot_app_targets ${tool}.EXE)
    endforeach()
    add_custom_command(OUTPUT "${out}/${output}"
        COMMAND python3 "${tools}/make_boot_disk.py" fatboot.bin "$<TARGET_FILE:BOOTX64.EFI>"
                "$<TARGET_FILE:KERNEL.EXE>" "${boot}/blcfg.plist" "${out}/${output}"
                --shell "$<TARGET_FILE:gnu_bash>" --setup "$<TARGET_FILE:SETUP.EXE>" --efsctl "${CMAKE_CURRENT_BINARY_DIR}/efsctl" --manifest "${INSTALLER_MANIFEST}" ${boot_apps} --init-tree "${init}" ${ARGN}
        DEPENDS "${EFI64DOS_WORKSPACE}/system/utils/tools/commands.txt" "${EFI64DOS_WORKSPACE}/gnu/coreutils/commands.txt" efsctl gnu_bash SETUP.EXE fatboot.bin BOOTX64.EFI KERNEL.EXE gnu-classpath "${out}/classpath.jar" ${boot_app_targets}
                "${tools}/make_boot_disk.py" "${tools}/make_boot_iso.py"
                "${boot}/blcfg.plist" "${INSTALLER_MANIFEST}" "${init}/include/files.inc" ${init_files}
        VERBATIM)
    add_custom_target(${target} DEPENDS "${out}/${output}")
endfunction()
add_boot_image(bootdisk efi64dos.img)
if(TARGET autotools-guest)
    add_boot_image(autotools-bootdisk efi64dos-autotools.img --extra-tree "${CMAKE_BINARY_DIR}/autotools/stage")
endif()
if(TARGET perl-guest)
    add_boot_image(perl-bootdisk efi64dos-perl.img --extra-tree "${CMAKE_BINARY_DIR}/perl/stage")
endif()
if(DEVELOPER_TOOLS_ROOT)
    add_boot_image(tools-bootdisk efi64dos-tools.img)
endif()
if(TARGET gcc-guest)
    add_boot_image(gcc-bootdisk efi64dos-gcc.img --extra-tree "${CMAKE_BINARY_DIR}/gnu/gcc/runtime/stage")
endif()
add_boot_image(bootiso efi64dos.iso --iso)

# The only release medium. Local bootdisk and bootiso remain developer targets.
add_boot_image(installer-iso EFI64DOS-Installer.iso --iso)
