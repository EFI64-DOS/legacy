; Flat Multiboot 1 image. GRUB reserves the whole working range with
; bss_end_addr. The BIOS loader checks the same range against E820.
bits 32
%include "layout.inc"
org LOAD_BASE
%define MAGIC 0x1badb002
%define FLAGS 0x10007
%define KERNEL 0x200000
%define HEAP 0x6000000
%define PML4 0x110000

header:
    dd MAGIC, FLAGS, -(MAGIC + FLAGS)
    dd header, header, image_end, LIMIT, start
    dd 0, 1024, 768, 32
; BIOS stage two supplies the actual file length when loading from FAT.
file_size: dd image_end-payload
file_end: dd 0
    dd startup-header          ; offset 56, populated by FAT stage two

start:
    cli
    cld
    cmp eax, MB_BOOT_MAGIC
    jne fail
    ; Multiboot provides flat segments but no usable GDT or stack.
    lgdt [gdtr]
    jmp 8:.flat
.flat:
    mov ax, 16
    mov ds, ax
    mov es, ax
    mov ss, ax
    xor eax, eax
    mov fs, ax
    mov gs, ax
    mov esp, 0x101000
    ; Only the paired BIOS stage supplies an E820-verified top. External
    ; multiboot loaders reserve just the BSS range in the header.
    cmp esi, 0x534f4445
    jne .fixed
    cmp edx, LIMIT+0x2000000
    jb .fixed
    cmp edx, 0x80000000
    ja .fixed
    cmp edx,[ebx+88]
    ja .fixed
    sub edx,HEAP
    mov [heap_size],edx
.fixed:
    mov eax, 0x80000000
    mov ebp, ebx
    cpuid
    cmp eax, 0x80000001
    jb fail
    mov eax, 0x80000001
    cpuid
    test edx, 1 << 29
    jz fail
    mov ebx, ebp

    ; Copy the Multiboot framebuffer fields before reclaiming loader data.
    test dword [ebx], 1 << 12
    jz fail
    cmp byte [ebx+109], 1
    jne fail
    cmp byte [ebx+108], 32
    jne fail
    cmp dword [ebx+92], 0
    jne fail
    mov eax, [ebx+88]
    cmp eax, LIMIT
    jb fail
    mov [fb], eax
    mov eax, [ebx+100]
    cmp eax, 640
    jb fail
    mov [fb+16], eax
    mov ecx, [ebx+104]
    cmp ecx, 400
    jb fail
    mov [fb+20], ecx
    mov eax, [ebx+96]
    test eax, 3
    jnz fail
    shr eax, 2
    cmp eax, [fb+16]
    jb fail
    mov [fb+24], eax
    shl eax, 2
    mul ecx
    test edx, edx
    jnz fail
    mov [fb+8], eax
    add eax, [fb]
    jc fail

    ; Stage the embedded PE in the future heap, clear the image including
    ; .bss, then map sections at their link-time RVAs. No relocation needed.
    cmp dword [media_sectors], 0
    je .no_media
    sub dword [heap_size], 0x2000000
    mov edi,[heap_size]
    add edi,HEAP
    mov esi,[media_sectors-8]
    cmp esi,edi
    je .no_media
    mov [media_sectors-8],edi
    mov ecx,[media_sectors]
    shl ecx,7
    rep movsd
.no_media:
    mov esi,payload
    mov edi, HEAP
    mov ecx, [file_size]
    cmp ecx, 112
    jb fail
    lea eax, [ecx+HEAP]
    mov [file_end], eax
    rep movsb
    cmp word [HEAP], 'MZ'
    jne fail
    mov ebp, [HEAP+0x3c]
    mov eax, [file_size]
    sub eax, 112
    cmp ebp, eax
    ja fail
    add ebp, HEAP
    cmp dword [ebp], 0x4550
    jne fail
    cmp word [ebp+4], 0x8664
    jne fail
    cmp word [ebp+24], 0x20b
    jne fail
    cmp dword [ebp+48], KERNEL
    jne fail
    cmp dword [ebp+52], 0
    jne fail
    mov ecx, [ebp+80]
    cmp ecx, HEAP-KERNEL
    ja fail
    mov [kernel_size], ecx
    mov edi, KERNEL
    xor eax, eax
    rep stosb
    mov edi, KERNEL
    mov esi, HEAP
    mov ecx, [ebp+84]
    cmp ecx, [file_size]
    ja fail
    cmp ecx, [kernel_size]
    ja fail
    rep movsb
    mov eax, [ebp+40]
    cmp eax, [kernel_size]
    jae fail
    add eax, KERNEL
    mov [entry], eax
    movzx edx, word [ebp+6]
    test edx, edx
    jz fail
    movzx eax, word [ebp+20]
    lea ebx, [ebp+24+eax]
.section:
    lea eax, [ebx+40]
    cmp eax, [file_end]
    ja fail
    mov ecx, [ebx+16]
    mov esi, [ebx+20]
    mov edi, [ebx+12]
    mov eax, esi
    add eax, ecx
    jc fail
    cmp eax, [file_size]
    ja fail
    mov eax, edi
    add eax, ecx
    jc fail
    cmp eax, [kernel_size]
    ja fail
    add esi, HEAP
    add edi, KERNEL
    rep movsb
    add ebx, 40
    dec edx
    jnz .section

    ; Identity-map the first 4 GiB including PCI MMIO and video memory.
    mov edi, PML4
    xor eax, eax
    mov ecx, 6*1024
    rep stosd
    mov dword [PML4], PML4+0x1003
    mov edi, PML4+0x1000
    mov eax, PML4+0x2003
    mov ecx, 4
.pd:
    stosd
    add edi, 4
    add eax, 4096
    loop .pd
    mov edi, PML4+0x2000
    mov eax, 0x83
    mov ecx, 2048
.page:
    stosd
    add edi, 4
    add eax, 0x200000
    loop .page
    mov eax, 0x620             ; PAE, OSFXSR, OSXMMEXCPT
    mov cr4, eax
    mov eax, PML4
    mov cr3, eax
    mov ecx, 0xc0000080
    rdmsr
    or eax, 0x100
    wrmsr
    mov eax, cr0
    and eax, ~0xc             ; clear EM and TS
    or eax, 0x80000003
    mov cr0, eax
    jmp 24:long_mode

fail:
    mov dx, 0x3f8
    mov esi, error
.print:
    lodsb
    test al, al
    jz .stop
    out dx, al
    jmp .print
.stop:
    hlt
    jmp .stop
error: db 'EFI64-DOS: invalid Multiboot handoff, framebuffer, CPU or kernel',13,10,0

bits 64
long_mode:
    fninit
    mov rsp, KERNEL-32         ; MS x64 shadow space
    mov ecx, info
    call [rel entry]
    cli
    jmp fail.stop

align 8
gdt:
    dq 0, 0x00cf9a000000ffff, 0x00cf92000000ffff, 0x00af9a000000ffff
gdtr: dw $-gdt-1
    dd gdt
align 8
entry: dq 0
; shared/include/bootinfo.h. Legacy boot has no EFI runtime or EFI memory map.
info: dq 0x4546493634444f53
fb: dq 0, 0
    dd 0, 0, 0, 1
    times 6 dq 0
    dq KERNEL
kernel_size: dq 0
    dq HEAP
heap_size: dq LIMIT-HEAP
    dd 0
startup: dd 0
    times 4*128+12 db 0           ; BootCommands, shared/include/boot_commands.h
media_sectors: dd 0
times 4096-($-$$) db 0
payload:
%ifndef CONFIG_BOOT
    incbin "KERNEL.EXE"
%endif
image_end:
