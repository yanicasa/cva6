# ------------------------------------------------------------------------------
#   Copyright 2026 Thales France
#
#   Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
#   you may not use this file except in compliance with the License.
#   SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#   You may obtain a copy of the License at https://solderpad.org/licenses/
# ------------------------------------------------------------------------------
#   pmp_write_then_access_test.S
#
#   A write to pmpcfg must apply to the very next access. Without page-based
#   virtual memory, "memory accesses check the PMP settings synchronously, so
#   no SFENCE.VMA is needed" (privileged specification, "PMP and Paging"). With
#   S-mode (page-based virtual memory possible), the specification asks for an
#   SFENCE.VMA after the write: the test adds it there.
#
#   CVA6 writes a CSR when the csrw commits, but keeps issuing the younger
#   instructions meanwhile, and the LSU checks the PMP when the access executes.
#   A load or store right behind the csrw can therefore be checked with the old
#   setting while the csrw waits to commit; the pipeline must be flushed after
#   the write (#3653). To make that window visible, independent loads are placed
#   just before the csrw: they do not block its issue but it can only commit
#   after their data came back from memory, while the younger access has already
#   gone through the PMP. A slow instruction that blocks the issue of the csrw
#   (div, dependent loads) would not open the window.
#
#   Two regions are matched by TOR entries with R only. Locking an entry makes
#   it apply in M-mode, so the test runs on targets without U-mode and without
#   NAPOT.
#     1. entries unlocked: M-mode stores to both regions succeed.
#     2. entry 1 locked with no permission: the load right behind the csrw
#        raises a load access fault (5) and does not write its destination.
#     3. entry 2 locked with R only: the store right behind the csrw raises a
#        store access fault (7), and memory keeps the value of 1.
#     4. a load from the region of entry 2 still succeeds.
#   The entries stay locked until reset, so the test ends there.
#   The exit code is the number of the failing check, 10 for an unexpected
#   trap.
# ------------------------------------------------------------------------------

    .equ CAUSE_LOAD_ACCESS,  5
    .equ CAUSE_STORE_ACCESS, 7
    .equ CFG_TOR,            0x08
    .equ CFG_L,              0x80
    .equ CFG_R,              0x01
    .equ CFG_RWX,            0x07
    .equ CFG_E0,             (CFG_TOR | CFG_RWX)
    .equ CFG_E3,             ((CFG_TOR | CFG_RWX) << 24)
    .equ CFG_UNLOCKED,       CFG_E3 | ((CFG_TOR | CFG_R) << 16) | ((CFG_TOR | CFG_R) << 8) | CFG_E0
    .equ CFG_LOCK_1,         CFG_E3 | ((CFG_TOR | CFG_R) << 16) | ((CFG_L | CFG_TOR) << 8) | CFG_E0
    .equ CFG_LOCK_2,         CFG_E3 | ((CFG_L | CFG_TOR | CFG_R) << 16) | ((CFG_L | CFG_TOR) << 8) | CFG_E0
    .equ VALUE,              0x11111111
    .equ SENTINEL,           0x5a5a5a5a

    .text
    .globl main
main:
    la s0, region_a
    la s1, region_b
    la s2, slow
    la t0, trap_count
    sw zero, 0(t0)
    la t0, expect_cause
    sw zero, 0(t0)

    # Entry 0: TOR [0, region_a): RWX.
    # Entry 1: TOR [region_a, region_b): R only.
    # Entry 2: TOR [region_b, region_end): R only.
    # Entry 3: TOR [region_end, max): RWX.
    la t0, region_a
    srli t0, t0, 2
    csrw pmpaddr0, t0
    la t0, region_b
    srli t0, t0, 2
    csrw pmpaddr1, t0
    la t0, region_end
    srli t0, t0, 2
    csrw pmpaddr2, t0
    li t0, -1
    csrw pmpaddr3, t0

    # S-mode targets need an SFENCE.VMA after the PMP write (s3 = misa.S).
    csrr s3, misa
    srli s3, s3, 18
    andi s3, s3, 1

    # 1. Entries 1 and 2 unlocked: M-mode is not restricted.
    li a0, 1
    li t0, CFG_UNLOCKED
    csrw pmpcfg0, t0
    li t1, VALUE
    sw t1, 0(s0)
    sw t1, 0(s1)
    call no_trap

    # 2. Lock entry 1 with no permission; the load right behind the csrw must
    #    fault and leave t1 unchanged.
    li a0, 2
    li t2, CAUSE_LOAD_ACCESS
    call set_expect
    li t0, CFG_LOCK_1
    li t1, SENTINEL
    .option push
    .option norvc
    bnez s3, 4f
    # Independent loads: the csrw is issued, its commit waits for their data.
    lw a2, 0(s2)
    lw a3, 4(s2)
    lw a4, 8(s2)
    lw a5, 12(s2)
    csrw pmpcfg0, t0
    lw t1, 0(s0)
    j 5f
4:  csrw pmpcfg0, t0
    sfence.vma
    lw t1, 0(s0)
5:
    .option pop
    call one_trap
    li t2, SENTINEL
    bne t1, t2, fail

    # 3. Lock entry 2 with R only; the store right behind the csrw must fault.
    li a0, 3
    li t2, CAUSE_STORE_ACCESS
    call set_expect
    li t0, CFG_LOCK_2
    .option push
    .option norvc
    bnez s3, 4f
    lw a2, 0(s2)
    lw a3, 4(s2)
    lw a4, 8(s2)
    lw a5, 12(s2)
    csrw pmpcfg0, t0
    sw zero, 0(s1)
    j 5f
4:  csrw pmpcfg0, t0
    sfence.vma
    sw zero, 0(s1)
5:
    .option pop
    call one_trap

    # 4. Reading region_b is still allowed, and the faulting store did not
    #    write it.
    li a0, 4
    li t2, 0
    call set_expect
    lw t1, 0(s1)
    call no_trap
    li t2, VALUE
    bne t1, t2, fail

    li a0, 0
fail:
    tail exit

# Expect a trap of cause t2 (0: none) and clear the trap count.
set_expect:
    la t3, expect_cause
    sw t2, 0(t3)
    la t3, trap_count
    sw zero, 0(t3)
    ret

# Fail with the current check number unless exactly 0 / 1 trap was taken.
no_trap:
    la t3, trap_count
    lw t3, 0(t3)
    bnez t3, fail
    ret

one_trap:
    la t3, trap_count
    lw t3, 0(t3)
    li t4, 1
    bne t3, t4, fail
    ret

# a0 = mcause, a1 = mepc (crt.S). Only the cause in expect_cause is expected.
    .globl handle_trap
handle_trap:
    la t3, expect_cause
    lw t3, 0(t3)
    beqz t3, unexpected
    bne a0, t3, unexpected
    la t3, trap_count
    lw t4, 0(t3)
    addi t4, t4, 1
    sw t4, 0(t3)
    # Skip the 4-byte load or store.
    addi a0, a1, 4
    ret

unexpected:
    li a0, 10
    tail exit

    .section .data
    .align 4
slow:
    .word 1, 2, 3, 4
trap_count:
    .word 0
expect_cause:
    .word 0
    .balign 4096
region_a:
    .zero 4096
region_b:
    .zero 4096
region_end:
