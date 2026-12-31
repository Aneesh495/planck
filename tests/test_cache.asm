        bits 64
        default rel
%include "macros.inc"
%include "cache.inc"

        extern cache_create
        extern cache_probe

        section .rodata
trace:
        dd 64, 1, 0
        dd 128, 0, 0
        dd 192, 0, 0
        dd 256, 0, 0
        dd 64, 0, 1
        dd 320, 0, 0
        dd 128, 0, 0
        dd 64, 0, 1
        dd 256, 0, 1
        dd 384, 0, 0
        dd 448, 0, 0
        dd 512, 0, 0
        dd 576, 0, 0
trace_end:

        section .text
PROC test_cache
        push    rbx
        push    r12
        push    r13
        sub     rsp, 16
        mov     edi, 4
        mov     esi, 1
        mov     edx, LINE_SHIFT
        mov     ecx, L1D_HIT_LAT
        xor     r8d, r8d
        mov     r9d, KIND_D
        call    cache_create
        mov     rbx, rax
        lea     r12, [rel trace]
.next:
        lea     rax, [rel trace_end]
        cmp     r12, rax
        je      .counts
        mov     rdi, rbx
        mov     esi, [r12]
        mov     edx, [r12 + 4]
        lea     rcx, [rsp]
        call    cache_probe
        cmp     eax, [r12 + 8]
        jne     .fail
        ; Repeated hits must not age unrelated ways beyond their finite rank.
        lea     rax, [rel trace + 4*12]
        cmp     r12, rax
        jne     .advance
        mov     r13d, 70000
.repeat:
        mov     rdi, rbx
        mov     esi, 64
        xor     edx, edx
        lea     rcx, [rsp]
        call    cache_probe
        cmp     eax, 1
        jne     .fail
        dec     r13d
        jnz     .repeat
        mov     rax, [rbx + CH_TAGS]
        xor     ecx, ecx
.ranks:
        cmp     word [rax + TAG_LRU], 4
        jae     .fail
        add     rax, TAG_SIZE
        inc     ecx
        cmp     ecx, 4
        jb      .ranks
.advance:
        add     r12, 12
        jmp     .next
.counts:
        cmp     qword [rbx + CH_HITS], 70003
        jne     .fail
        cmp     qword [rbx + CH_MISSES], 10
        jne     .fail
        cmp     qword [rbx + CH_WRITEBACKS], 1
        jne     .fail
        xor     eax, eax
        jmp     .done
.fail:
        mov     eax, 1
.done:
        add     rsp, 16
        pop     r13
        pop     r12
        pop     rbx
        ret
