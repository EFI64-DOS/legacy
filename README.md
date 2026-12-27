# EFI64-DOS BIOS and boot media

Builds BIOS and Multiboot loaders and packages the EFI64-DOS boot media. The `bootdisk`, `bootiso` and `legacy` targets produce `efi64dos.img`, `efi64dos.iso` and `efi64dos-bios.img`. The image builders live in the [QEMU tools repository](https://github.com/EFI64-DOS/qemu).

## Workspace build

This repository is part of the [EFI64-DOS organization](https://github.com/EFI64-DOS). Follow the [workspace clone instructions](https://github.com/EFI64-DOS/system#clone-the-workspace) and [build prerequisites](https://github.com/EFI64-DOS/system#build). Keep `legacy/` alongside `system/` and run the following commands from their parent directory.

```sh
cmake -S system -B cmake-build-debug -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$PWD/system/x86_64-efi-toolchain.cmake"
cmake --build cmake-build-debug --target bootdisk bootiso legacy -j4
```

## License

Original EFI64-DOS contributions use [GPL-2.0-only](LICENSE).
