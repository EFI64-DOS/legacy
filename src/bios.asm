; Dedicated BIOS boot disk. The MBR loads stage two, which reads the
; contiguous Multiboot image via EDD and supplies its framebuffer handoff.
%include "layout.inc"
bits 16
%ifdef CONFIG_BOOT
section .start progbits alloc exec
extern load_kernel
global videoMode
global sectors, copy_high, print, biosKey, biosClear
%define STAGE_SECTORS 48
%else
org 0x7c00
%define STAGE_SECTORS 4
%endif
%define MBI 0x5000
%define MODE 0x5200
%define VBE 0x5400
%define CHUNK 64
%define CHUNKS ((disk_end-wrapper)/(512*CHUNK))
    ; Some USB BIOSes write drive geometry into the BPB area even on
    ; an MBR. Keep bytes 3..89 free for firmware and the FAT volume BPB.
    jmp short normalize
    nop
    times 90-($-$$) db 0
normalize:
    jmp 0:boot
boot:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7c00
    cld
    sti
    mov [drive], dl
%ifdef CONFIG_BOOT
    ; El Torito loads both stages. The CD image builder supplies the
    ; embedded FAT volume's absolute 2048-byte LBA at offset 440.
    cmp dword [0x7c00+436], '4CD1'
    je stage
%endif
    mov bx, 0x55aa
    mov ah, 0x41
    int 0x13
    jc disk_error
    cmp bx, 0xaa55
    jne disk_error
    test cl, 1
    jz disk_error
    call try_read
%ifdef CONFIG_BOOT
    jc .volume
    cmp dword [stage_id], 'E64S'
    je stage
.volume:
    ; An external MBR may use the post-MBR gap for its own code. The
    ; FAT reserved area holds another copy after the volume boot sector.
    mov eax, [0x7c00+446+8]     ; first partition LBA in our MBR
    cmp dword [0x7c00+436], '4VB1'
    jne .retry
    mov eax, [0x7c00+28]        ; BPB hidden sectors when chainloaded
.retry:
    inc eax
    jz stage_error
    mov [dap+8], eax
    mov word [dap+2], STAGE_SECTORS
    call try_read
%endif
    jc disk_error
    cmp dword [stage_id], 'E64S'
    jne stage_error
    jmp stage
read:
    call try_read
    jc disk_error
    ret
try_read:
    push ds
    push es
    mov dl, [drive]
    mov si, dap
    mov ah, 0x42
    int 0x13
    pop es
    pop ds
    cld
    ret
stage_error:
    ; Report the BIOS drive and the bytes it returned, in disk order.
    mov di, drive_hex
    mov al, [drive]
    call hex_byte
    mov di, stage_hex
    mov si, stage_id
    mov cx, 4
.byte:
    lodsb
    call hex_byte
    loop .byte
    mov si, stage_msg
    jmp fatal
hex_byte:
    mov ah, al
    shr al, 4
    call .digit
    mov al, ah
    and al, 15
.digit:
    cmp al, 10
    jb .number
    add al, 'A'-'0'-10
.number:
    add al, '0'
    mov [di], al
    inc di
    ret
disk_error:
    mov si, disk_msg
fatal:
    cld
    lodsb
    test al, al
    jz .halt
    mov ah, 0xe
    mov bx, 7
    push si
    int 0x10
    pop si
    jmp fatal
.halt:
    cli
    hlt
    jmp .halt
disk_msg: db 'EFI64-DOS: BIOS EDD read failed',0
stage_msg: db 13,10,'EFI64-DOS: stage 2 missing. Drive='
drive_hex: db '00 data='
stage_hex: db '00000000',0
drive: db 0
align 4
dap:
    db 16,0
    dw STAGE_SECTORS
    dw 0x7e00,0
    dq 1
%ifdef CONFIG_BOOT
    times 432-($-$$) db 0
    db 'EFI64BL1'
%endif
times 446-($-$$) db 0
%ifndef CONFIG_BOOT
    ; Non-filesystem partition covering stage two and the wrapper.
    db 0x80,0,2,0,0xda,0xfe,0xff,0xff
    dd 1,(disk_end-$$)/512-1
%endif
times 510-($-$$) db 0
    dw 0xaa55
stage_id: db 'E64S'
stage:
    ; Require one usable RAM extent spanning the Multiboot load and BSS.
    xor ebx, ebx
.map:
    mov di, MBI
    mov eax, 0xe820
    mov edx, 0x534d4150
    mov ecx, 20
    int 0x15
    jc memory_error
    cmp eax, 0x534d4150
    jne memory_error
    cmp ecx, 20
    jb memory_error
    cmp dword [MBI+16], 1
    jne .next
    cmp dword [MBI+4], 0
    jne .next
    mov eax, [MBI]
    cmp eax, LOAD_BASE
    ja .next
    cmp dword [MBI+12], 0
    jne ram
    add eax, [MBI+8]
    jc ram
    cmp eax, LIMIT
    jae ram
.next:
    test ebx, ebx
    jnz .map
memory_error:
    mov si, memory_msg
    jmp fatal
ram:
    ; Keep the verified usable extent for the private protected-mode handoff.
    mov eax,[MBI]
    add eax,[MBI+8]
    jc .cap
    cmp dword [MBI+12],0
    jne .cap
    cmp eax,0x80000000
    jbe .save
.cap:
    mov eax,0x80000000
.save:
    and eax,0xfffff000
    mov [ram_top],eax
    ; Check for aliasing before and after enabling A20. Do not touch
    ; port 92h on machines where the BIOS already enabled the line.
    call check_a20
    jne load_image
    mov ax, 0x2401
    int 0x15
    call check_a20
    jne load_image
    in al, 0x92
    and al, 0xfe
    or al, 2
    out 0x92, al
    call check_a20
    jne load_image
    mov si, a20_msg
    jmp fatal

check_a20:
    push es
    mov ax, 0xffff
    mov es, ax
    mov al, [MBI]
    mov ah, [es:MBI+16]
    mov byte [MBI], 0
    mov byte [es:MBI+16], 1
    cmp byte [MBI], 1
    mov [es:MBI+16], ah
    mov [MBI], al
    pop es
    ret

load_image:
%ifdef CONFIG_BOOT
    mov esp, 0x7c00
    cld
    ; Save the successful stage LBA before sectors() reuses the DAP.
    sub esp, 8
    push dword [dap+8]
    mov eax, [wrapper+56]
    add eax, wrapper
    cmp dword [0x7c00+436], '4CD1'
    jne .disk
    mov dword [eax-4], -1      ; BootDrivePartitionLba before Startup
.disk:
    push eax
    call dword load_kernel
    add esp, 16
    test eax, eax
    jz fatal.halt
    mov [wrapper+48], eax
    mov esi, wrapper
    mov edi, LOAD_BASE
    mov ecx, 4096
    call transfer
    jmp video

; 32-bit cdecl entry points for clang -m16. DS, ES and SS have base zero.
; The saved GRUB MBR is in the FAT reserved area. core.img remains
; at its original LBAs. Fetch DL before overwriting our first stage.
global biosGrub
biosGrub:
    cli
    xor ax, ax
    mov es, ax
    mov dl, [drive]
    mov si, 0x1000
    mov di, 0x7c00
    mov cx, 256
    cld
    rep movsw
    mov esp, 0x7c00
    sti
    jmp 0:0x7c00
biosKey:
    xor eax, eax
    int 0x16
    movzx eax, ax
    o32 ret
biosClear:
    pushad
    mov ax, 3
    int 0x10
    popad
    o32 ret
print:
    pushad
    mov esi, [esp+36]
.loop:
    cld
    lodsb
    test al, al
    jz .done
    mov ah, 0x0e
    mov bx, 7
    push si
    int 0x10
    pop si
    jmp .loop
.done:
    popad
    o32 ret

sectors:
    pushad
    mov eax, [esp+36]
    cmp dword [0x7c00+436], '4CD1'
    je .cd
    mov [dap+8], eax
    mov ax, [esp+40]
    mov [dap+2], ax
    mov dword [dap+4], 0x1000
    call read
    popad
    o32 ret
.cd:
    ; Translate the FAT reader's 512-byte requests (at most 16 sectors)
    ; into aligned CD reads. Bounce at 1000:0000 to keep CONFIG intact.
    mov edx, eax
    and edx, 3
    shr eax, 2
    add eax, [0x7c00+440]
    mov [dap+8], eax
    add edx, [esp+40]
    add edx, 3
    shr edx, 2
    mov [dap+2], dx
    mov dword [dap+4], 0x10000000
    call read
    mov si, [esp+36]
    and si, 3
    shl si, 9
    mov cx, [esp+40]
    shl cx, 8
    mov di, 0x1000
    push ds
    mov ax, 0x1000
    mov ds, ax
    rep movsw
    pop ds
    popad
    o32 ret

copy_high:
    pushad
    mov esi, 0x1000
    mov edi, [esp+36]
    mov ecx, [esp+40]
    call transfer
    popad
    o32 ret
%else
    ; Read 32 KiB at a time to 1000:0000. Briefly use protected
    ; mode for the copy above 1 MiB, restoring real mode before BIOS I/O.
    mov dword [dap+4], 0x10000000
    mov dword [dap+8], 1+STAGE_SECTORS
.chunk:
    mov word [dap+2], CHUNK
    call read
    mov esi, 0x10000
    mov edi, [destination]
    mov ecx, CHUNK*512
    call transfer
    mov [destination], edi
    add dword [dap+8], CHUNK
    dec word [remaining]
    jnz .chunk
    jmp video
%endif

transfer:
    cli
    lgdt [gdtr]
    mov eax, cr0
    or al, 1
    mov cr0, eax
    jmp 8:.copy
.copy:
    mov ax, 16
    mov ds, ax
    mov es, ax
    cld
    a32 rep movsb
    mov ax, 24
    mov ds, ax
    mov es, ax
    mov eax, cr0
    and al, 0xfe
    mov cr0, eax
    jmp 0:.real
.real:
    xor ax, ax
    mov ds, ax
    mov es, ax
    sti
    ret

video:

    ; Enumerate VBE modes rather than assuming a vendor mode number.
    mov di, VBE
    mov dword [di], 'VBE2'
    mov ax, 0x4f00
    int 0x10
    cmp ax, 0x4f
    jne video_error
.scan:
    lfs si, [VBE+14]
.mode:
    fs lodsw
    cmp ax, 0xffff
    je .fallback
    mov cx, ax
    mov di, MODE
    push fs
    push si
    push cx
    mov ax, 0x4f01
    int 0x10
    pop cx
    pop si
    pop fs
    cmp ax, 0x4f
    jne .mode
    mov al, [MODE]
    and al, 0x91
    cmp al, 0x91
    jne .mode
    mov eax, [videoMode]
    cmp [MODE+18], eax
    jne .mode
    cmp byte [MODE+25], 32
    jne .mode
    cmp byte [MODE+27], 6
    jne .mode
    mov bx, cx
    or bx, 0x4000
    mov ax, 0x4f02
    int 0x10
    cmp ax, 0x4f
    jne .fallback
    cli
    cld
    xor ax, ax
    mov es, ax
    mov di, MBI
    mov cx, 64
    rep stosw
    mov dword [MBI], 1 << 12
    mov eax, [MODE+40]
    mov [MBI+88], eax
    mov ax, [MODE+16]
    cmp word [VBE+4], 0x300
    jb .pitch
    cmp word [MODE+50], 0
    je .pitch
    mov ax, [MODE+50]
.pitch:
    mov [MBI+96], ax
    mov ax, [MODE+18]
    mov [MBI+100], ax
    mov ax, [MODE+20]
    mov [MBI+104], ax
    mov word [MBI+108], 0x0120
    lgdt [gdtr]
    mov eax, cr0
    or al, 1
    mov cr0, eax
    jmp 32:protected
.fallback:
    cmp dword [videoMode], (768 << 16) | 1024
    je video_error
    mov dword [videoMode], (768 << 16) | 1024
    jmp .scan
videoMode: dd (768 << 16) | 1024
video_error:
    mov si, video_msg
    jmp fatal
a20_msg: db 'EFI64-DOS: A20 unavailable',0
memory_msg: db 'EFI64-DOS: need contiguous RAM through 224 MiB',0
video_msg: db 'EFI64-DOS: need VBE 1024x768x32 linear framebuffer',0
align 8
gdt:
    dq 0, 0x009a000000ffff, 0x00cf92000000ffff, 0x0092000000ffff, 0x00cf9a000000ffff
gdtr: dw $-gdt-1
    dd gdt
%ifndef CONFIG_BOOT
destination: dd LOAD_BASE
remaining: dw CHUNKS
%endif

ram_top: dd LIMIT
bits 32
protected:
    mov ax, 16
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x7c00
    mov esi, 0x534f4445
    mov edx, [ram_top]
    mov eax, MB_BOOT_MAGIC
    mov ebx, MBI
    jmp [LOAD_BASE+28]          ; Multiboot header entry_addr

%ifdef CONFIG_BOOT
wrapper: incbin "handoff.bin"
%else
times (1+STAGE_SECTORS)*512-($-$$) db 0
wrapper: incbin "EFI64DOS.MB"
times (-( $-wrapper )) & (CHUNK*512-1) db 0
disk_end:
%endif
