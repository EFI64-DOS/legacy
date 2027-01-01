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

set(init "${EFI64DOS_INIT_TREE}")
if(BUILD_SYSTEMD)
    set(systemd_tools SYSTEMD SYSTEMCTL NETWORKCTL TIMEDATECTL SYSTEMD-NETWORKD SYSTEMD-TIMEDATED)
endif()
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
    DEPENDS "${efs}/src/journal.inc" "${efs}/src/efs.c" "${efs}/include/efs.h" "${efs}/tools/efsctl.c"
    VERBATIM)

# Carry the SDK and libc notices with the compiler embedded in the guest.
set(pkgconf_notice "${EFI64DOS_WORKSPACE}/pkgconf/upstream/COPYING")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${pkgconf_notice}")
if(TARGET pkgconf_cmd)
    file(READ "${pkgconf_notice}" pkgconf_text)
endif()
set(sdk_notice "${EFI64DOS_WORKSPACE}/system/LICENSE.MIT")
set(libc_notice "${EFI64DOS_WORKSPACE}/musl-libc/COPYRIGHT")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${sdk_notice}" "${libc_notice}")
set(ncurses_notice "${EFI64DOS_WORKSPACE}/ncurses/upstream/COPYING")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${ncurses_notice}")
file(READ "${ncurses_notice}" ncurses_text)
file(READ "${sdk_notice}" sdk_text)
file(READ "${libc_notice}" libc_text)
if(TARGET vterm)
    file(READ "${EFI64DOS_WORKSPACE}/libvterm/upstream/LICENSE" vterm_license)
    string(APPEND sdk_text "\n\nExplorer terminal - libvterm\n\n${vterm_license}")
endif()
file(GENERATE OUTPUT "${out}/SDK-LICENSE.txt"
     CONTENT "EFI64-DOS SDK contributions\n\n${sdk_text}\nUpstream musl notices\n\n${libc_text}\nUpstream ncurses notices\n\n${ncurses_text}\nUpstream pkgconf notices\n\n${pkgconf_text}")

set(DEVELOPER_TOOLS_ROOT "" CACHE PATH "Staged guest Git, NASM and Rust commands for tools-bootdisk")
set(linux_out "${CMAKE_BINARY_DIR}/linux-ports")
set(linux_loader "${linux_out}/guest/usr/lib/ld-musl-x86_64.so.1")
add_custom_command(OUTPUT "${linux_loader}"
    COMMAND ./musl-libc/build-linux.sh "${linux_out}"
    WORKING_DIRECTORY "${EFI64DOS_WORKSPACE}"
    DEPENDS "${EFI64DOS_WORKSPACE}/musl-libc/build-linux.sh" VERBATIM)
add_custom_target(linux-runtime DEPENDS "${linux_loader}")
if(NOT EFI64DOS_CONFIG OR CONFIG_PROCPS)
    add_subdirectory("${EFI64DOS_WORKSPACE}/procps" "${CMAKE_BINARY_DIR}/procps")
endif()
set(shadow_out "${CMAKE_BINARY_DIR}/shadow/tools")
file(MAKE_DIRECTORY "${shadow_out}")
if(EFI64DOS_RELEASE_MEDIA AND EXISTS "${EFI64DOS_WORKSPACE}/shadow/shadow-4.18.0.tar.xz")
    configure_file("${EFI64DOS_WORKSPACE}/shadow/shadow-4.18.0.tar.xz" "${shadow_out}/shadow-4.18.0.tar.xz" COPYONLY)
endif()
if(CONFIG_SHADOW_TOOLS AND CONFIG_OFFLINE)
    set(archive shadow-4.18.0.tar.xz)
    foreach(cache IN ITEMS "${EFI64DOS_SOURCE_CACHE}" "${EFI64DOS_WORKSPACE}/cmake-build-debug/shadow/tools")
        if(EXISTS "${cache}/${archive}" AND NOT EXISTS "${shadow_out}/${archive}")
            configure_file("${cache}/${archive}" "${shadow_out}/${archive}" COPYONLY)
        endif()
    endforeach()
    if(NOT EXISTS "${shadow_out}/${archive}")
        message(FATAL_ERROR "Offline build needs ${EFI64DOS_SOURCE_CACHE}/${archive}")
    endif()
endif()
set(shadow_files "${shadow_out}/bin/SHADOW-LICENSE.txt")
foreach(tool USERADD USERDEL USERMOD GROUPADD GROUPDEL GROUPMOD CHAGE GPASSWD GRPCK PWCK PWCONV GRPCONV)
    list(APPEND shadow_files "${shadow_out}/bin/${tool}.EXE")
endforeach()
add_custom_command(OUTPUT ${shadow_files}
    COMMAND "${CMAKE_COMMAND}" -E create_symlink "${linux_out}/linuxmusl" "${shadow_out}/linuxmusl"
    COMMAND "${CMAKE_COMMAND}" -E env "EDOS_OFFLINE=${CONFIG_OFFLINE}" sh "${EFI64DOS_WORKSPACE}/shadow/build-tools.sh" "${shadow_out}" ${SHADOW_TOOLS_ARGS}
    DEPENDS "${linux_loader}" "${EFI64DOS_WORKSPACE}/shadow/build-tools.sh" VERBATIM)
add_custom_target(shadow-tools DEPENDS ${shadow_files})
if(EFI64DOS_CONFIG)
    include(SourceImage.cmake)
    return()
endif()
function(add_boot_image target output)
    if(target STREQUAL "bootdisk" AND TARGET fuse3)
        get_target_property(fuse_headers fuse3 EDOS_HEADERS)
        if(TARGET NTFS-3G.EXE)
            list(APPEND boot_apps --app "$<TARGET_FILE:NTFS-3G.EXE>")
            list(APPEND boot_app_targets NTFS-3G.EXE "$<TARGET_FILE:NTFS-3G.EXE>")
        endif()
        foreach(program FUSEHELLO.EXE FUSELL.EXE FUSEUMOUNT.EXE fuse3)
            list(APPEND boot_apps --app "$<TARGET_FILE:${program}>")
            list(APPEND boot_app_targets ${program} "$<TARGET_FILE:${program}>")
        endforeach()
        foreach(input IN ITEMS ${fuse_headers} "${EFI64DOS_WORKSPACE}/libfuse/fuse3.pc"
                "${EFI64DOS_WORKSPACE}/libfuse/upstream/GPL2.txt"
                "${EFI64DOS_WORKSPACE}/libfuse/upstream/LGPL2.txt")
            list(APPEND boot_apps --app "${input}")
            list(APPEND boot_app_targets "${input}")
        endforeach()
    endif()
    if(target STREQUAL "linux-bootdisk")
        list(APPEND boot_app_targets linux-ports "${linux_out}/ports.stamp")
    endif()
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
            list(APPEND tool_files usr/bin/git.exe usr/bin/git-remote-http.exe usr/bin/git-remote-https.exe usr/share/GIT-LICENSE.txt)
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
    foreach(target commands_runtime user_zlib pax1 gnu_tar gnu_pax gnu_cpio)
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
        "${EFI64DOS_WORKSPACE}/zlib/upstream/zlib.h" "${EFI64DOS_WORKSPACE}/zlib/upstream/zconf.h"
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
    foreach(tool RUNIT RUNSVDIR ${systemd_tools} JAVA INSMOD RMMOD DMESG LOGIN PASSWD SU SUDO CHPASSWD GUI EXPLORER NOTES TASKMGR PREFS)
        list(APPEND boot_apps --app "$<TARGET_FILE:${tool}.EXE>")
        list(APPEND boot_app_targets ${tool}.EXE)
    endforeach()
    if(TARGET EPKG.EXE)
        list(APPEND boot_apps --app "$<TARGET_FILE:EPKG.EXE>" --usr-bin EPKG.EXE)
        list(APPEND boot_apps --app "${EFI64DOS_WORKSPACE}/epkg/EPKG-LICENSE.txt")
        list(APPEND boot_app_targets EPKG.EXE "${EFI64DOS_WORKSPACE}/epkg/EPKG-LICENSE.txt")
    endif()
    set(shadow_config "${EFI64DOS_WORKSPACE}/shadow/login.defs")
    list(APPEND boot_app_targets procps-tools ${procps_files})
    list(GET procps_files 0 procps_license)
    foreach(file IN LISTS procps_license shadow_files linux_loader shadow_config)
        list(APPEND boot_apps --app "${file}")
        list(APPEND boot_app_targets "${file}")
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

# The developer disk adds CPython and st to the shared musl runtime.
if(TARGET ST.EXE AND EXISTS "${EFI64DOS_WORKSPACE}/cpython/build.sh")
    set(linux_stage "${linux_out}/guest")
    add_custom_command(OUTPUT "${linux_out}/ports.stamp"

        COMMAND ./cpython/build.sh "${linux_out}"
        COMMAND "${CMAKE_COMMAND}" -E copy "$<TARGET_FILE:ST.EXE>" "${linux_stage}/usr/bin/ST.EXE"
        COMMAND "${CMAKE_COMMAND}" -E copy st/upstream/LICENSE "${linux_stage}/usr/share/licenses/st.txt"
        COMMAND "${CMAKE_COMMAND}" -E copy kernel/licenses/OFL-Terminus.txt "${linux_stage}/usr/share/licenses/"
        COMMAND "${CMAKE_COMMAND}" -E touch "${linux_out}/ports.stamp"
        WORKING_DIRECTORY "${EFI64DOS_WORKSPACE}"
        DEPENDS ST.EXE "${linux_loader}"
            "${EFI64DOS_WORKSPACE}/cpython/build.sh" "${EFI64DOS_WORKSPACE}/cpython/cc"
            "${EFI64DOS_WORKSPACE}/cpython/stdlib.py"
        VERBATIM)
    add_custom_target(linux-ports DEPENDS "${linux_out}/ports.stamp")
    add_boot_image(linux-bootdisk efi64dos-linux.img --extra-tree "${linux_stage}")
endif()
