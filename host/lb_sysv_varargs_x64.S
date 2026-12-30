/*
 * LogicBridge: SysV variadic entry points for the printf family.
 * Each entry saves the SysV register arguments, builds a Darwin x86-64
 * va_list (gp_offset, fp_offset, overflow_arg_area, reg_save_area) and calls
 * the matching v* function in lb_abi.hpp with the va_list as last argument.
 */
.intel_syntax noprefix
.text

.macro LB_SYSV_VARARGS name, fixed, vfunc, va_reg
.globl \name
.p2align 4
\name:
    sub rsp, 0xd8
    mov [rsp+0x00], rdi
    mov [rsp+0x08], rsi
    mov [rsp+0x10], rdx
    mov [rsp+0x18], rcx
    mov [rsp+0x20], r8
    mov [rsp+0x28], r9
    test al, al
    je 1f
    movaps xmmword ptr [rsp+0x30], xmm0
    movaps xmmword ptr [rsp+0x40], xmm1
    movaps xmmword ptr [rsp+0x50], xmm2
    movaps xmmword ptr [rsp+0x60], xmm3
    movaps xmmword ptr [rsp+0x70], xmm4
    movaps xmmword ptr [rsp+0x80], xmm5
    movaps xmmword ptr [rsp+0x90], xmm6
    movaps xmmword ptr [rsp+0xa0], xmm7
1:
    mov dword ptr [rsp+0xb0], \fixed * 8
    mov dword ptr [rsp+0xb4], 48
    lea rax, [rsp+0xe0]
    mov [rsp+0xb8], rax
    mov [rsp+0xc0], rsp
    lea \va_reg, [rsp+0xb0]
    call \vfunc
    add rsp, 0xd8
    ret
.endm

LB_SYSV_VARARGS lb_abi_snprintf, 3, lb_abi_vsnprintf, rcx
LB_SYSV_VARARGS lb_abi_sprintf, 2, lb_abi_vsprintf, rdx
LB_SYSV_VARARGS lb_abi_asprintf, 2, lb_abi_vasprintf, rdx
LB_SYSV_VARARGS lb_abi_fprintf, 2, lb_abi_vfprintf, rdx
LB_SYSV_VARARGS lb_abi_printf, 1, lb_abi_vprintf, rsi
LB_SYSV_VARARGS lb_abi_dprintf, 2, lb_abi_vdprintf, rdx
LB_SYSV_VARARGS lb_dispatch_syslog, 2, lb_dispatch_vsyslog, rdx
LB_SYSV_VARARGS lb_cf_sprintf_chk, 4, lb_cf_vsprintf_chk, r8
LB_SYSV_VARARGS lb_cf_snprintf_l, 4, lb_cf_vsnprintf_l, r8
LB_SYSV_VARARGS lb_cf_snprintf_chk, 5, lb_cf_vsnprintf_chk, r9
LB_SYSV_VARARGS lb_cf_fprintf_l, 3, lb_cf_vfprintf_l, rcx
LB_SYSV_VARARGS lb_cf_sscanf, 2, lb_cf_vsscanf, rdx
LB_SYSV_VARARGS lb_cf_fscanf, 2, lb_cf_vfscanf, rdx
LB_SYSV_VARARGS lb_libc_asprintf_l, 3, lb_libc_vasprintf_l, rcx
LB_SYSV_VARARGS lb_libc_sscanf_l, 3, lb_libc_vsscanf_l, rcx
LB_SYSV_VARARGS lb_libc_swprintf, 3, lb_libc_vswprintf, rcx

/*
 * Darwin x86-64 long double is the 80-bit x87 type returned in st(0).
 * strtold/wcstold: convert via double (SysV helper) and load it into st(0).
 */
.macro LB_X87_RETURN name, helper
.globl \name
.p2align 4
\name:
    push rbp
    mov rbp, rsp
    sub rsp, 16
    call \helper
    movsd qword ptr [rsp], xmm0
    fld qword ptr [rsp]
    leave
    ret
.endm
LB_X87_RETURN lb_libc_strtold, lb_libc_strtod_for_ld
LB_X87_RETURN lb_libc_wcstold, lb_libc_wcstod_for_ld

/*
 * Darwin long double math on the x87 unit. SysV passes each long double in a
 * 16-byte stack slot (first at [rsp+8] on entry) and returns it in st(0).
 * Frame: 24 bytes local -> first operand at [rsp+32], second [rsp+48], third [rsp+64].
 * Only operand orders that read unambiguously in Intel syntax are used.
 */
.macro LB_X87_ENTER name
.globl \name
.p2align 4
\name:
    sub rsp, 24
.endm
.macro LB_X87_LEAVE
    add rsp, 24
    ret
.endm
/* st(0) = rint(st(0)) with rounding-control bits \rc (0 nearest, 0x400 down, 0x800 up, 0xC00 trunc) */
.macro LB_X87_RNDINT rc
    fnstcw word ptr [rsp]
    movzx eax, word ptr [rsp]
    and eax, 0xF3FF
    or eax, \rc
    mov word ptr [rsp+2], ax
    fldcw word ptr [rsp+2]
    frndint
    fldcw word ptr [rsp]
.endm
.macro LB_X87_ROUNDING name, rc
LB_X87_ENTER \name
    fld tbyte ptr [rsp+32]
    LB_X87_RNDINT \rc
LB_X87_LEAVE
.endm
LB_X87_ROUNDING lb_libc_floorl, 0x400
LB_X87_ROUNDING lb_libc_ceill, 0x800
LB_X87_ROUNDING lb_libc_truncl, 0xC00

LB_X87_ENTER lb_libc_rintl
    fld tbyte ptr [rsp+32]
    frndint
LB_X87_LEAVE

/* roundl: half away from zero. t = trunc(x); if |x - t| >= 0.5, t += sign(x). */
LB_X87_ENTER lb_libc_roundl
    fld tbyte ptr [rsp+32]          /* x */
    fld st(0)                       /* x x */
    LB_X87_RNDINT 0xC00             /* t x */
    fld st(1)                       /* x t x */
    fsub st, st(1)                  /* d=x-t t x */
    fabs                            /* |d| t x */
    mov rax, 0x3FE0000000000000
    mov qword ptr [rsp+8], rax
    fld qword ptr [rsp+8]           /* 0.5 |d| t x */
    fcomip st, st(1)                /* flags(0.5 ? |d|), pop -> |d| t x */
    fstp st(0)                      /* t x */
    fstp st(1)                      /* t */
    ja 1f                           /* 0.5 > |d|: keep t */
    jp 1f                           /* NaN */
    fld1
    test byte ptr [rsp+41], 0x80
    jz 2f
    fchs
2:  faddp st(1), st
1:
LB_X87_LEAVE

/* fmodl / remainderl: partial remainder until C2 clears. */
.macro LB_X87_PREM name, op
LB_X87_ENTER \name
    fld tbyte ptr [rsp+48]          /* y */
    fld tbyte ptr [rsp+32]          /* x y */
3:  \op
    fnstsw ax
    test ah, 4
    jnz 3b
    fstp st(1)
LB_X87_LEAVE
.endm
LB_X87_PREM lb_libc_fmodl, fprem
LB_X87_PREM lb_libc_remainderl, fprem1

/* sinl / cosl: reduce by 2*pi when the operand is outside fsin/fcos range. */
.macro LB_X87_TRIG name, op
LB_X87_ENTER \name
    fld tbyte ptr [rsp+32]
    \op
    fnstsw ax
    test ah, 4
    jz 5f
    fldpi
    fadd st, st(0)                  /* 2pi x */
    fxch st(1)                      /* x 2pi */
4:  fprem1
    fnstsw ax
    test ah, 4
    jnz 4b
    fstp st(1)
    \op
5:
LB_X87_LEAVE
.endm
LB_X87_TRIG lb_libc_sinl, fsin
LB_X87_TRIG lb_libc_cosl, fcos

/* logarithms: fyl2x computes st(1) * log2(st(0)). */
.macro LB_X87_LOG name, scale
LB_X87_ENTER \name
    \scale
    fld tbyte ptr [rsp+32]
    fyl2x
LB_X87_LEAVE
.endm
LB_X87_LOG lb_libc_logl, fldln2
LB_X87_LOG lb_libc_log2l, fld1
LB_X87_LOG lb_libc_log10l, fldlg2

/* 2^st(0) for finite st(0): n = rint(x), 2^(x-n) via f2xm1, scaled by fscale. */
.macro LB_X87_EXP2_BODY
    fld st(0)                       /* x x */
    frndint                         /* n x */
    fxch st(1)                      /* x n */
    fsub st, st(1)                  /* f n */
    f2xm1                           /* 2^f-1 n */
    fld1
    faddp st(1), st                 /* 2^f n */
    fscale                          /* 2^x n */
    fstp st(1)
.endm
/* infinities and NaN: +inf/NaN -> x, -inf -> 0 */
.macro LB_X87_EXP_SPECIAL
    movzx eax, word ptr [rsp+40]
    and eax, 0x7FFF
    cmp eax, 0x7FFF
    jne 6f
    fld tbyte ptr [rsp+32]
    test byte ptr [rsp+41], 0x80
    jz 7f
    mov rax, qword ptr [rsp+32]
    shl rax, 1
    jnz 7f                          /* -NaN stays NaN */
    fstp st(0)
    fldz
    jmp 7f
6:
.endm
LB_X87_ENTER lb_libc_exp2l
    LB_X87_EXP_SPECIAL
    fld tbyte ptr [rsp+32]
    LB_X87_EXP2_BODY
7:
LB_X87_LEAVE
LB_X87_ENTER lb_libc_expl
    LB_X87_EXP_SPECIAL
    fld tbyte ptr [rsp+32]
    fldl2e
    fmulp st(1), st
    LB_X87_EXP2_BODY
7:
LB_X87_LEAVE

/* fmal: a*b+c, rounded twice (the x87 unit has no fused multiply-add). */
LB_X87_ENTER lb_libc_fmal
    fld tbyte ptr [rsp+32]
    fld tbyte ptr [rsp+48]
    fmulp st(1), st
    fld tbyte ptr [rsp+64]
    faddp st(1), st
LB_X87_LEAVE

/*
 * Darwin TLV accessor (descriptor->thunk). Apple's tlv_get_addr contract:
 * descriptor in rdi, address in rax, EVERY other register preserved - the
 * compiler keeps live values in rcx/rdx/rsi/r8-r11/xmm across the call.
 * Calls the Windows-ABI resolver lb_tlv_resolve(descriptor).
 */
.globl lb_tlv_get_addr
.p2align 4
lb_tlv_get_addr:
    push rbp
    mov rbp, rsp
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    sub rsp, 0x120
    movdqu xmmword ptr [rsp+0x20], xmm0
    movdqu xmmword ptr [rsp+0x30], xmm1
    movdqu xmmword ptr [rsp+0x40], xmm2
    movdqu xmmword ptr [rsp+0x50], xmm3
    movdqu xmmword ptr [rsp+0x60], xmm4
    movdqu xmmword ptr [rsp+0x70], xmm5
    movdqu xmmword ptr [rsp+0x80], xmm6
    movdqu xmmword ptr [rsp+0x90], xmm7
    movdqu xmmword ptr [rsp+0xa0], xmm8
    movdqu xmmword ptr [rsp+0xb0], xmm9
    movdqu xmmword ptr [rsp+0xc0], xmm10
    movdqu xmmword ptr [rsp+0xd0], xmm11
    movdqu xmmword ptr [rsp+0xe0], xmm12
    movdqu xmmword ptr [rsp+0xf0], xmm13
    movdqu xmmword ptr [rsp+0x100], xmm14
    movdqu xmmword ptr [rsp+0x110], xmm15
    mov rcx, rdi
    call lb_tlv_resolve
    movdqu xmm0, xmmword ptr [rsp+0x20]
    movdqu xmm1, xmmword ptr [rsp+0x30]
    movdqu xmm2, xmmword ptr [rsp+0x40]
    movdqu xmm3, xmmword ptr [rsp+0x50]
    movdqu xmm4, xmmword ptr [rsp+0x60]
    movdqu xmm5, xmmword ptr [rsp+0x70]
    movdqu xmm6, xmmword ptr [rsp+0x80]
    movdqu xmm7, xmmword ptr [rsp+0x90]
    movdqu xmm8, xmmword ptr [rsp+0xa0]
    movdqu xmm9, xmmword ptr [rsp+0xb0]
    movdqu xmm10, xmmword ptr [rsp+0xc0]
    movdqu xmm11, xmmword ptr [rsp+0xd0]
    movdqu xmm12, xmmword ptr [rsp+0xe0]
    movdqu xmm13, xmmword ptr [rsp+0xf0]
    movdqu xmm14, xmmword ptr [rsp+0x100]
    movdqu xmm15, xmmword ptr [rsp+0x110]
    add rsp, 0x120
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbp
    ret

/*
 * ___chkstk_darwin: Darwin's stack probe. rax = bytes the caller is about to allocate below its rsp;
 * touches every page of that range from the top down (Windows commits the stack through its guard page
 * one page at a time) and preserves every register.
 */
.globl lb_chkstk_darwin
.p2align 4
lb_chkstk_darwin:
    push rcx
    push rax
    lea rcx, [rsp+24]
    cmp rax, 0x1000
    jb 2f
1:
    sub rcx, 0x1000
    test byte ptr [rcx], 0
    sub rax, 0x1000
    cmp rax, 0x1000
    ja 1b
2:
    sub rcx, rax
    test byte ptr [rcx], 0
    pop rax
    pop rcx
    ret

/*
 * Darwin setjmp/longjmp for guest code (SysV ABI). jmp_buf layout of this implementation (Darwin's is
 * private to its libc; only these functions read it): rbx, rbp, rsp, r12-r15, rip, MXCSR, x87 control word.
 * No signal mask is saved: this platform delivers no signals to the guest.
 */
.globl lb_darwin_setjmp
.p2align 4
lb_darwin_setjmp:
    mov [rdi], rbx
    mov [rdi+8], rbp
    lea rax, [rsp+8]
    mov [rdi+16], rax
    mov [rdi+24], r12
    mov [rdi+32], r13
    mov [rdi+40], r14
    mov [rdi+48], r15
    mov rax, [rsp]
    mov [rdi+56], rax
    stmxcsr [rdi+64]
    fnstcw [rdi+68]
    xor eax, eax
    ret

.globl lb_darwin_longjmp
.p2align 4
lb_darwin_longjmp:
    mov eax, esi
    test eax, eax
    jnz 1f
    inc eax
1:
    mov rbx, [rdi]
    mov rbp, [rdi+8]
    mov r12, [rdi+24]
    mov r13, [rdi+32]
    mov r14, [rdi+40]
    mov r15, [rdi+48]
    ldmxcsr [rdi+64]
    fnclex
    fldcw [rdi+68]
    mov rsp, [rdi+16]
    jmp qword ptr [rdi+56]

/* atanl(x): fpatan computes atan(st(1)/st(0)). */
LB_X87_ENTER lb_libc_atanl
    fld tbyte ptr [rsp+32]
    fld1
    fpatan
LB_X87_LEAVE
