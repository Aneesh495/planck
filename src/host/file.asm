; src/host/file.asm
; Read an entire file into an arena buffer.

        bits 64
        default rel

%include "macros.inc"
%include "syscall.inc"
%include "abi.inc"

        extern sys_openat
        extern sys_close
        extern sys_lseek
        extern sys_read
        extern sys_write
        extern arena_alloc
        extern host_die

        section .rodata
err_open:       db "cannot open file",0
err_size:       db "cannot stat file",0
err_big:        db "file too large",0
err_read:       db "short read",0
err_output:     db "cannot open output file",0
err_write:      db "cannot write output file",0
err_close:      db "cannot close output file",0

        section .text

; int host_read_file(const char *path, void **ptr, uint64 *len)
; 0 ok, dies on failure (simpler CLI). Returns 0.
PROC host_read_file
        push    rbx
        push    r12
        push    r13
        push    r14
        push    r15
        mov     r12, rdi                ; path
        mov     r13, rsi                ; **ptr
        mov     r14, rdx                ; *len
        mov     edi, AT_FDCWD
        mov     rsi, r12
        mov     edx, O_RDONLY
        xor     ecx, ecx
        call    sys_openat
        cmp     rax, -4096
        ja      .eopen
        mov     rbx, rax                ; fd
        mov     rdi, rbx
        xor     esi, esi
        mov     edx, SEEK_END
        call    sys_lseek
        cmp     rax, -4096
        ja      .esize
        mov     r15, rax                ; size
        cmp     r15, MAX_SOURCE_BYTES
        ja      .ebig
        mov     rdi, rbx
        xor     esi, esi
        mov     edx, SEEK_SET
        call    sys_lseek
        ; alloc size+1 for NUL
        mov     rdi, r15
        inc     rdi
        mov     esi, 8
        call    arena_alloc
        mov     r12, rax                ; buf (reuse r12)
        test    r15, r15
        jz      .empty
        mov     rdi, rbx
        mov     rsi, r12
        mov     rdx, r15
        call    sys_read
        cmp     rax, r15
        jne     .eread
.empty:
        mov     byte [r12 + r15], 0
        mov     [r13], r12
        mov     [r14], r15
        mov     rdi, rbx
        call    sys_close
        xor     eax, eax
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret
.eopen:
        lea     rdi, [rel err_open]
        call    host_die
.esize:
        lea     rdi, [rel err_size]
        call    host_die
.ebig:
        lea     rdi, [rel err_big]
        call    host_die
.eread:
        lea     rdi, [rel err_read]
        call    host_die
        pop     r15
        pop     r14
        pop     r13
        pop     r12
        pop     rbx
        ret

; int host_write_file(const char *path, const void *buf, uint64 len)
; Returns 0 on success; report failures through the same CLI path as reads.
PROC host_write_file
        push    rbx
        push    r12
        push    r13
        mov     r12, rsi                ; buffer
        mov     r13, rdx                ; bytes remaining
        mov     rsi, rdi                ; pathname is openat's second argument
        mov     edi, AT_FDCWD
        mov     edx, O_WRONLY | O_CREAT | O_TRUNC
        mov     ecx, 0644o
        call    sys_openat
        cmp     rax, -4096
        ja      .open_failed
        mov     rbx, rax
.write:
        test    r13, r13
        jz      .close
        mov     rdi, rbx
        mov     rsi, r12
        mov     rdx, r13
        call    sys_write
        cmp     rax, -4                 ; EINTR: no bytes written
        je      .write
        test    rax, rax
        jle     .write_failed
        add     r12, rax
        sub     r13, rax
        jmp     .write
.close:
        mov     rdi, rbx
        call    sys_close
        test    rax, rax
        js      .close_failed
        xor     eax, eax
        pop     r13
        pop     r12
        pop     rbx
        ret
.open_failed:
        lea     rdi, [rel err_output]
        jmp     host_die
.write_failed:
        mov     rdi, rbx
        call    sys_close
        lea     rdi, [rel err_write]
        jmp     host_die
.close_failed:
        lea     rdi, [rel err_close]
        jmp     host_die
