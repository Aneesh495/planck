; src/core/exec_br.asm
; Branches, JAL, JALR.

        bits 64
        default rel

%include "macros.inc"
%include "cpu.inc"
%include "rv32.inc"
%include "stats.inc"

        extern cpu_get_x
        extern cpu_set_x
        extern pc_advance
        extern pred_direction
        extern pred_train

        section .text

; compare rs1, rs2. ZF/SF/CF as cmp left, right. rbx=cpu r12=dec
cmp_rs:
        mov     rdi, rbx
        mov     esi, [r12 + DEC_RS1]
        call    cpu_get_x
        mov     r13d, eax
        mov     rdi, rbx
        mov     esi, [r12 + DEC_RS2]
        call    cpu_get_x
        cmp     r13d, eax
        ret

 ; Record the actual conditional outcome before advancing the PC.
 ; rbx = cpu, r12 = decoded branch, edx = taken bit.
record_conditional:
        cmp     dword [rbx + CPU_MODE], MODE_OOO
        jne     .skip
        mov     rdi, [rbx + CPU_PRED]
        test    rdi, rdi
        jz      .skip
        push    r13
        mov     r13d, edx
        mov     esi, [r12 + DEC_PC]
        call    pred_direction
        mov     rcx, [rbx + CPU_STATS]
        test    rcx, rcx
        jz      .train
        inc     qword [rcx + ST_BR_LOOK]
        test    r13d, r13d
        jz      .compare
        inc     qword [rcx + ST_BR_TAKEN]
.compare:
        cmp     eax, r13d
        je      .train
        inc     qword [rcx + ST_BR_MIS]
.train:
        mov     rdi, [rbx + CPU_PRED]
        mov     esi, [r12 + DEC_PC]
        mov     edx, r13d
        call    pred_train
        pop     r13
.skip:  ret

taken:
        sub     rsp, 8
        mov     edx, 1
        call    record_conditional
        add     rsp, 8
        mov     eax, [rbx + CPU_PC]
        add     eax, [r12 + DEC_IMM]
        mov     [rbx + CPU_PC], rax
        ret

not_taken:
        sub     rsp, 8
        xor     edx, edx
        call    record_conditional
        add     rsp, 8
        mov     rdi, rbx
        jmp     pc_advance

PROC exec_beq
        push    rbx
        push    r12
        push    r13
        mov     rbx, rdi
        mov     r12, rsi
        call    cmp_rs
        jne     .no
        call    taken
        jmp     .out
.no:    call    not_taken
.out:   pop     r13
        pop     r12
        pop     rbx
        ret

PROC exec_bne
        push    rbx
        push    r12
        push    r13
        mov     rbx, rdi
        mov     r12, rsi
        call    cmp_rs
        je      .no
        call    taken
        jmp     .out
.no:    call    not_taken
.out:   pop     r13
        pop     r12
        pop     rbx
        ret

PROC exec_blt
        push    rbx
        push    r12
        push    r13
        mov     rbx, rdi
        mov     r12, rsi
        call    cmp_rs
        jge     .no
        call    taken
        jmp     .out
.no:    call    not_taken
.out:   pop     r13
        pop     r12
        pop     rbx
        ret

PROC exec_bge
        push    rbx
        push    r12
        push    r13
        mov     rbx, rdi
        mov     r12, rsi
        call    cmp_rs
        jl      .no
        call    taken
        jmp     .out
.no:    call    not_taken
.out:   pop     r13
        pop     r12
        pop     rbx
        ret

PROC exec_bltu
        push    rbx
        push    r12
        push    r13
        mov     rbx, rdi
        mov     r12, rsi
        call    cmp_rs
        jae     .no
        call    taken
        jmp     .out
.no:    call    not_taken
.out:   pop     r13
        pop     r12
        pop     rbx
        ret

PROC exec_bgeu
        push    rbx
        push    r12
        push    r13
        mov     rbx, rdi
        mov     r12, rsi
        call    cmp_rs
        jb      .no
        call    taken
        jmp     .out
.no:    call    not_taken
.out:   pop     r13
        pop     r12
        pop     rbx
        ret

PROC exec_jal
        push    rbx
        push    r12
        mov     rbx, rdi
        mov     r12, rsi
        mov     eax, [rbx + CPU_PC]
        add     eax, 4
        mov     edx, eax
        mov     esi, [r12 + DEC_RD]
        call    cpu_set_x
        mov     eax, [rbx + CPU_PC]
        add     eax, [r12 + DEC_IMM]
        mov     [rbx + CPU_PC], rax
        pop     r12
        pop     rbx
        ret

PROC exec_jalr
        push    rbx
        push    r12
        push    r13
        mov     rbx, rdi
        mov     r12, rsi
        mov     r13d, [rbx + CPU_PC]
        add     r13d, 4                 ; link
        mov     esi, [r12 + DEC_RS1]
        call    cpu_get_x
        add     eax, [r12 + DEC_IMM]
        and     eax, ~1
        mov     [rbx + CPU_PC], rax
        mov     rdi, rbx
        mov     esi, [r12 + DEC_RD]
        mov     edx, r13d
        call    cpu_set_x
        pop     r13
        pop     r12
        pop     rbx
        ret
