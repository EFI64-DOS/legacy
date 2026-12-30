# EFI64-DOS BIOS and boot media

Builds BIOS and Multiboot loaders and packages the EFI64-DOS boot media. The `bootdisk`, `bootiso` and `legacy` targets produce `efi64dos.img`, `efi64dos.iso` and `efi64dos-bios.img`. The image builders live in the [QEMU tools repository](https://github.com/EFI64-DOS/qemu).

The BIOS menu loader reads `blcfg.plist` from FAT, then resolves the selected kernel path on the primary EFS partition (MBR type `0xEA`). For CD and volume-relative boot, the FAT boot record carries an EFS1 locator at byte 446 with the relative 512-byte sector offset and 4096-byte block count. The standalone Multiboot and raw `legacy` targets still embed the kernel directly.

## Workspace build

This repository is part of the [EFI64-DOS organization](https://github.com/EFI64-DOS). Follow the [workspace clone instructions](https://github.com/EFI64-DOS/system#clone-the-workspace) and [build prerequisites](https://github.com/EFI64-DOS/system#build). Keep `legacy/` alongside `system/` and run the following commands from their parent directory.

```sh
cmake -S system -B cmake-build-debug -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$PWD/system/x86_64-efi-toolchain.cmake"
cmake --build cmake-build-debug --target bootdisk bootiso legacy -j4
```

## License

Original EFI64-DOS contributions use [GPL-2.0-only OR GPL-3.0-or-later](LICENSE).

## Display preferences

The loader reads `resolution=WIDTHxHEIGHT` from `/etc/preferences.conf` on
the same EFS volume as the kernel. The file is limited to 256 bytes.
The EFS BIOS loader selects the requested 32-bit linear VBE mode, falling back to 1024×768. The embedded raw and Multiboot targets retain their original video policies.
Missing or malformed settings select the default. Use GUI Preferences
to choose a mode for the next boot.
