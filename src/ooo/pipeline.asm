; src/ooo/pipeline.asm
; Serial experimental timing loop over the architectural interpreter.
; The predictor records resolved conditional outcomes; a direction miss adds
; a modeled latency, not a simulated speculative pipeline flush.

        bits 64
        default rel

%include "macros.inc"
%include "cpu.inc"
%include "ooo.inc"
%include "cache.inc"
%include "rv32.inc"
%include "abi.inc"
%include "stats.inc"

        extern arena_alloc
        extern cache_create
        extern cache_probe
        extern tlb_create
        extern pred_create
        extern pred_direction
        extern pred_train
        extern btb_look
        extern btb_update
        extern interp_step
        extern decode_inst
        extern guest_load_u32
        extern guest_ok
        extern cpu_get_x

        section .bss
        align 16
odec:           resb DEC_SIZEOF
lat_tmp:        resd 1
kind_tmp:       resd 1
addr_tmp:       resd 1

        section .text

PROC ooo_init
        push    rbx
        push    r12
        mov     rbx, rdi
        ; L1I
        mov     edi, L1I_WAYS
        mov     esi, L1I_SETS
        mov     edx, L1I_TAG_SHIFT
        mov     ecx, L1I_HIT_LAT
        mov     r8d, L1I_MSHR
        xor     r9d, r9d
        call    cache_create
        mov     [rbx + CPU_L1I], rax
        ; L1D
        mov     edi, L1D_WAYS
        mov     esi, L1D_SETS
        mov     edx, L1D_TAG_SHIFT
        mov     ecx, L1D_HIT_LAT
        mov     r8d, L1D_MSHR
        mov     r9d, KIND_D
        call    cache_create
        mov     [rbx + CPU_L1D], rax
        ; L2
        mov     edi, L2_WAYS
        mov     esi, L2_SETS
        mov     edx, L2_TAG_SHIFT
        mov     ecx, L2_HIT_LAT
        mov     r8d, L2_MSHR
        mov     r9d, KIND_L2
        call    cache_create
        mov     [rbx + CPU_L2], rax
        call    tlb_create
        mov     [rbx + CPU_ITLB], rax
        call    tlb_create
        mov     [rbx + CPU_DTLB], rax
        call    pred_create
        mov     [rbx + CPU_PRED], rax
        ; ROB / RS / maps
        mov     edi, OOO_SIZE
        mov     esi, 64
        call    arena_alloc
        mov     [rbx + CPU_OOO], rax
        mov     r12, rax
        mov     edi, ROB_CAP * ROB_ENT_SIZE
        mov     esi, 64
        call    arena_alloc
        mov     [r12 + OOO_ROB], rax
        mov     edi, RS_TOTAL * RS_ENT_SIZE
        mov     esi, 64
        call    arena_alloc
        mov     [r12 + OOO_RS], rax
        mov     edi, 32 * 4
        mov     esi, 8
        call    arena_alloc
        mov     [r12 + OOO_MAP_S], rax
        mov     edi, 32 * 4
        mov     esi, 8
        call    arena_alloc
        mov     [r12 + OOO_MAP_A], rax
        mov     edi, PRF_CAP * 4
        mov     esi, 8
        call    arena_alloc
        mov     [r12 + OOO_FREELIST], rax
        mov     edi, PRF_CAP * 4
        mov     esi, 8
        call    arena_alloc
        mov     [r12 + OOO_PRF_VAL], rax
        mov     edi, PRF_CAP
        mov     esi, 8
        call    arena_alloc
        mov     [r12 + OOO_PRF_VLD], rax
        ; identity map 0..31, freelist 32..95
        xor     ecx, ecx
.m:
        cmp     ecx, 32
        jge     .fl
        mov     rax, [r12 + OOO_MAP_S]
        mov     [rax + rcx*4], ecx
        mov     rax, [r12 + OOO_MAP_A]
        mov     [rax + rcx*4], ecx
        mov     rax, [r12 + OOO_PRF_VLD]
        mov     byte [rax + rcx], 1
        inc     ecx
        jmp     .m
.fl:
        xor     ecx, ecx
.flp:
        cmp     ecx, 64
        jge     .ok
        mov     eax, ecx
        add     eax, 32
        mov     rdx, [r12 + OOO_FREELIST]
        mov     [rdx + rcx*4], eax
        inc     ecx
        jmp     .flp
.ok:
        mov     dword [r12 + OOO_FL_COUNT], 64
        pop     r12
        pop     rbx
        ret

; classify id → 1 if branch/jump
is_br:
        cmp     edi, ID_JAL
        je      .y
        cmp     edi, ID_JALR
        je      .y
        cmp     edi, ID_BEQ
        jb      .n
        cmp     edi, ID_BGEU
        jbe     .y
.n:
        xor     eax, eax
        ret
.y:
        mov     eax, 1
        ret

is_ld:
        cmp     edi, ID_LB
        jb      .n
        cmp     edi, ID_LHU
        jbe     .y
.n:     xor     eax, eax
        ret
.y:     mov     eax, 1
        ret

is_st:
        cmp     edi, ID_SB
        jb      .n
        cmp     edi, ID_SW
        jbe     .y
.n:     xor     eax, eax
        ret
.y:     mov     eax, 1
        ret

PROC ooo_run
        push    rbx
        push    r12
        push    r13
        mov     rbx, rdi
        call    ooo_init
        mov     dword [rbx + CPU_MODE], MODE_OOO
        ; reset mcycle; interp will not bump it
        mov     qword [rbx + CPU_MCYCLE], 0
.loop:
        cmp     dword [rbx + CPU_HALT], 0
        jne     .done
        mov     rax, [rbx + CPU_MCYCLE]
        cmp     rax, [rbx + CPU_MAX_CYCLE]
        jae     .maxc
        mov     rax, [rbx + CPU_MINSTRET]
        cmp     rax, [rbx + CPU_MAX_INST]
        jae     .maxi
        ; fetch probe
        mov     rdi, [rbx + CPU_L1I]
        test    rdi, rdi
        jz      .nof
        mov     esi, [rbx + CPU_PC]
        xor     edx, edx
        lea     rcx, [rel lat_tmp]
        call    cache_probe
        mov     r12d, [rel lat_tmp]
        test    r12d, r12d
        jnz     .got
.nof:
        mov     r12d, 1
.got:
        ; Decode and capture the data operand before the architectural
        ; interpreter can overwrite its base register (rd may equal rs1).
        mov     dword [rel kind_tmp], -1       ; no data reference
        mov     dword [rel odec + DEC_ID], ID_ILLEGAL
        sub     rsp, 16
        mov     rdi, rbx
        mov     esi, [rbx + CPU_PC]
        test    esi, 3
        jnz     .decode_done
        lea     rdx, [rsp]
        call    guest_load_u32
        test    eax, eax
        jnz     .decode_done
        mov     edi, [rsp]
        mov     esi, [rbx + CPU_PC]
        lea     rdx, [rel odec]
        call    decode_inst
        cmp     dword [rel odec + DEC_ILLEGAL], 0
        jne     .decode_done
        mov     edi, [rel odec + DEC_ID]
        call    is_ld
        test    eax, eax
        jnz     .read_ref
        mov     edi, [rel odec + DEC_ID]
        call    is_st
        test    eax, eax
        jz      .decode_done
        mov     dword [rel kind_tmp], 1
        jmp     .capture_ref
.read_ref:
        mov     dword [rel kind_tmp], 0
.capture_ref:
        mov     rdi, rbx
        mov     esi, [rel odec + DEC_RS1]
        call    cpu_get_x
        add     eax, [rel odec + DEC_IMM]
        mov     [rel addr_tmp], eax
        ; Match the interpreter's range check for the complete access.
        mov     esi, eax
        mov     edi, [rel odec + DEC_ID]
        mov     edx, 1
        cmp     edi, ID_LH
        je      .half_ref
        cmp     edi, ID_LHU
        je      .half_ref
        cmp     edi, ID_SH
        je      .half_ref
        cmp     edi, ID_LW
        je      .word_ref
        cmp     edi, ID_SW
        jne     .check_ref
.word_ref:
        mov     edx, 4
        jmp     .check_ref
.half_ref:
        mov     edx, 2
.check_ref:
        mov     rdi, rbx
        call    guest_ok
        test    eax, eax
        jnz     .decode_done
        mov     dword [rel kind_tmp], -1       ; no successful data access
.decode_done:
        add     rsp, 16
        xor     r13d, r13d
        mov     rax, [rbx + CPU_STATS]
        test    rax, rax
        jz      .step
        mov     r13, [rax + ST_BR_MIS]
.step:
        mov     rdi, rbx
        call    interp_step
        ; Apply the captured address and actual load/store class.
        mov     edx, [rel kind_tmp]
        cmp     edx, -1
        je      .nod
        mov     rdi, [rbx + CPU_L1D]
        test    rdi, rdi
        jz      .nod
        mov     esi, [rel addr_tmp]
        lea     rcx, [rel lat_tmp]
        call    cache_probe
        add     r12d, [rel lat_tmp]
.nod:
        ; Conditional direction resolution occurs in the architectural branch
        ; handlers. Keep jump/branch base timing and add a fixed modeled miss
        ; penalty only when a genuine predictor mismatch occurred.
        mov     edi, [rel odec + DEC_ID]
        call    is_br
        test    eax, eax
        jz      .nbr
        add     r12d, 1
        mov     rax, [rbx + CPU_STATS]
        test    rax, rax
        jz      .nbr
        cmp     [rax + ST_BR_MIS], r13
        je      .nbr
        add     r12d, 3
.nbr:
        ; occupy a ROB slot (circular counter)
        mov     rax, [rbx + CPU_OOO]
        test    rax, rax
        jz      .nrob
        inc     dword [rax + OOO_COUNT]
        cmp     dword [rax + OOO_COUNT], ROB_CAP
        jbe     .nrob
        mov     dword [rax + OOO_COUNT], ROB_CAP
.nrob:
        ; Serial timing: each instruction pays at least one modeled cycle.
        cmp     r12d, 1
        jae     .add
        mov     r12d, 1
.add:
        add     [rbx + CPU_MCYCLE], r12
        jmp     .loop
.maxc:
        mov     dword [rbx + CPU_HALT], HALT_MAX_CYCLE
        jmp     .done
.maxi:
        mov     dword [rbx + CPU_HALT], HALT_MAX_INST
.done:
        pop     r13
        pop     r12
        pop     rbx
        ret
