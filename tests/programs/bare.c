// A program without an operating system, for the MMU, the exceptions, the interrupts and the
// instructions that copy memory. It prints what it sees. puy-a64 --linux and the machine `virt` of
// qemu have the RAM, the GIC and the data register of the UART at the same addresses, so both must
// print the same.
typedef unsigned long u64;
typedef unsigned int u32;
typedef unsigned char u8;

#define UART (*(volatile u32 *)0x09000000)
#define GICD(o) (*(volatile u32 *)(0x08000000 + (o)))
#define GICC(o) (*(volatile u32 *)(0x08010000 + (o)))
#define READ(r) ({ u64 v_; asm volatile("mrs %0, " #r : "=r"(v_)); v_; })
#define WRITE(r, v) asm volatile("msr " #r ", %0" : : "r"((u64)(v)))
#define ISB() asm volatile("isb")

__asm__(
    ".section .text.start, \"ax\"\n"
    ".globl _start\n_start: b 1f\n .word 0\n .quad 0x200000\n .quad 0x400000\n .quad 10\n .quad 0, 0, 0\n"
    " .word 0x644d5241\n .word 0\n"
    "1: adrp x1, stack_top\n mov sp, x1\n bl main\n"
    " .balign 2048\n"
    "vectors:\n"
    ".macro vector n\n .balign 128\n sub sp, sp, #272\n stp x0, x1, [sp]\n mov x0, #\\n\n b trap\n .endm\n"
    " .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15\n vector \\n\n .endr\n"
    "trap: stp x2, x3, [sp, #16]\n stp x4, x5, [sp, #32]\n stp x6, x7, [sp, #48]\n stp x8, x9, [sp, #64]\n"
    " stp x10, x11, [sp, #80]\n stp x12, x13, [sp, #96]\n stp x14, x15, [sp, #112]\n stp x16, x17, [sp, #128]\n"
    " stp x18, x19, [sp, #144]\n stp x29, x30, [sp, #160]\n mov x1, sp\n bl handle\n"
    " ldp x2, x3, [sp, #16]\n ldp x4, x5, [sp, #32]\n ldp x6, x7, [sp, #48]\n ldp x8, x9, [sp, #64]\n"
    " ldp x10, x11, [sp, #80]\n ldp x12, x13, [sp, #96]\n ldp x14, x15, [sp, #112]\n ldp x16, x17, [sp, #128]\n"
    " ldp x18, x19, [sp, #144]\n ldp x29, x30, [sp, #160]\n ldp x0, x1, [sp]\n add sp, sp, #272\n eret\n"
    // Runs at EL0: x0 is the test, the calls bring the results back
    " .balign 4096\n"
    "user_code: svc #7\n brk #9\n .inst 0x00000000\n ldr x1, [x2]\n str x1, [x3]\n"
    " ldr x1, [x4]\n mrs x5, nzcv\n mrs x5, ctr_el0\n mov x5, #0\n svc #1\n b .\n"
    " .balign 4096\n");

extern char vectors[], user_code[];
u64 level1[512] __attribute__((aligned(4096))), level2[512] __attribute__((aligned(4096)));
u64 level3[512] __attribute__((aligned(4096))), upper1[512] __attribute__((aligned(4096)));
u64 upper2[512] __attribute__((aligned(4096))), upper3[512] __attribute__((aligned(4096)));
u8 pages[8][4096] __attribute__((aligned(4096)));
u8 stack_area[16384] __attribute__((aligned(4096)));
u8 stack_top[16] __attribute__((aligned(4096)));

static void put(char c) { UART = c; }
static void text(const char *s) { while (*s) put(*s++); }
static void hex(u64 v) {
    for (int i = 60; i >= 0; i -= 4) put("0123456789abcdef"[v >> i & 15]);
}
static void show(const char *name, u64 v) { text(name); text("="); hex(v); text(" "); }
static void line(void) { text("\r\n"); }

static volatile u64 interrupts;
static volatile int done;

void handle(u64 vector, u64 *saved) {
    (void)saved;
    if ((vector & 3) == 1) {
        u32 id = GICC(0xC);
        show("irq", id & 1023);
        show("vector", vector);
        show("spsr", READ(spsr_el1) & 0x3df);
        if ((id & 1023) == 27) WRITE(cntv_ctl_el0, 2);
        GICC(0x10) = id;
        show("next", GICC(0xC) & 1023);
        line();
        interrupts++;
        return;
    }
    u64 esr = READ(esr_el1), elr = READ(elr_el1), class = esr >> 26;
    show("vector", vector);
    show("esr", esr);
    if (class == 0x24 || class == 0x25 || class == 0x20 || class == 0x21) show("far", READ(far_el1));
    show("spsr", READ(spsr_el1) & 0xf00003df);
    line();
    if (class == 0x15) {
        if ((esr & 0xffff) == 1) {
            // Back to EL1, behind enter_user
            done = 1;
            WRITE(spsr_el1, 0x3c5);
            asm volatile("mrs x9, tpidr_el1\n msr elr_el1, x9\n" : : : "x9");
        }
        return;
    }
    if (class == 0x20 || class == 0x21) {
        WRITE(elr_el1, saved[21]); // to the caller: x30
        return;
    }
    WRITE(elr_el1, elr + 4);
}

#define KERNEL_PAGE 0x713UL /* valid page, AF, inner shareable, attribute 0, EL1 RW */
static void flush(void) { asm volatile("dsb ish\n tlbi vmalle1\n dsb ish\n isb"); }

static void map(void) {
    extern char _start[];
    // 1 GiB blocks: the devices and the RAM as they are; the tables of the third GiB below
    level1[0] = 0x0000000000000405UL | 1UL << 54 | 1UL << 53;
    level1[1] = 0x0000000040000701UL;
    level1[2] = (u64)level2 | 3;
    level2[0] = (u64)level3 | 3;
    level2[1] = (u64)0x40000701UL; // a block of 2 MiB over the start of the RAM
    for (int i = 0; i < 8; i++) level3[i] = (u64)pages[i] | KERNEL_PAGE;
    level3[1] |= 0x80;                          // read only
    level3[2] &= ~0x400UL;                      // no access flag
    level3[3] |= 0x40;                          // EL0 too
    level3[4] = (u64)pages[0] | KERNEL_PAGE;    // another address of the first one
    level3[5] |= 0x40 | 0x80;                   // EL0 reads
    level3[6] |= 0x40 | 0x80;                   // the program
    level3[7] = 0;
    upper1[511] = (u64)upper2 | 3;
    upper2[511] = (u64)upper3 | 3;
    upper3[511] = (u64)pages[3] | KERNEL_PAGE | 1UL << 53;
    WRITE(mair_el1, 0x00ff);
    // The attribute 1 (bits 4 to 2) is for the devices: 0x405 has it
    WRITE(tcr_el1, 25UL | 25UL << 16 | 2UL << 30 | 0x3500UL | 0x35000000UL | 2UL << 32);
    WRITE(ttbr0_el1, (u64)level1);
    WRITE(ttbr1_el1, (u64)upper1);
    flush();
    u64 control = READ(sctlr_el1);
    WRITE(sctlr_el1, (control | 1 | 1 << 2 | 1 << 12 | 1 << 26 | 1 << 14 | 1 << 15) & ~(1UL << 23 | 1UL << 19 | 1UL << 1));
    WRITE(sctlr_el1, READ(sctlr_el1) | 1UL << 23);
    ISB();
}

#define AT(p) (*(volatile u64 *)(p))
#define V(page, offset) (0x80000000UL + (page) * 4096UL + (offset))

static u64 translate(int write, int user, u64 address) {
    if (!write && !user) asm volatile("at s1e1r, %0\n isb" : : "r"(address));
    if (write && !user) asm volatile("at s1e1w, %0\n isb" : : "r"(address));
    if (!write && user) asm volatile("at s1e0r, %0\n isb" : : "r"(address));
    if (write && user) asm volatile("at s1e0w, %0\n isb" : : "r"(address));
    u64 par = READ(par_el1);
    return par & 1 ? par & 0x7f : par & 0xfffffffff000UL;
}

static u64 sum(const u8 *p, int n) {
    u64 s = 1469598103934665603UL;
    while (n--) s = (s ^ *p++) * 1099511628211UL;
    return s;
}

static void copy(int kind, u8 *to, u8 *from, u64 n) {
    register u64 d asm("x0") = (u64)to, s asm("x1") = (u64)from, c asm("x2") = n;
    if (kind == 0)
        asm volatile(".arch armv8.8-a\n cpyfp [x0]!, [x1]!, x2!\n cpyfm [x0]!, [x1]!, x2!\n cpyfe [x0]!, [x1]!, x2!"
                     : "+r"(d), "+r"(s), "+r"(c) : : "memory", "cc");
    else if (kind == 1)
        asm volatile(".arch armv8.8-a\n cpyp [x0]!, [x1]!, x2!\n cpym [x0]!, [x1]!, x2!\n cpye [x0]!, [x1]!, x2!"
                     : "+r"(d), "+r"(s), "+r"(c) : : "memory", "cc");
    else
        asm volatile(".arch armv8.8-a\n setp [x0]!, x2!, x1\n setm [x0]!, x2!, x1\n sete [x0]!, x2!, x1"
                     : "+r"(d), "+r"(s), "+r"(c) : : "memory", "cc");
}

int main(void) {
    WRITE(vbar_el1, vectors);
    WRITE(cpacr_el1, 3UL << 20);
    ISB();
    show("level", READ(currentel));
    line();
    map();
    text("the MMU is on\r\n");

    // The same page at two addresses, and at the top of the address space
    AT(V(0, 8)) = 0x1122334455667788UL;
    show("alias", AT(V(4, 8)));
    AT(V(3, 16)) = 42;
    show("top", AT(0xfffffffffffff010UL));
    show("block", (AT(0x80200000UL) == AT(0x40000000UL)));
    // Over the end of a page
    AT(V(3, 4092)) = 0x0102030405060708UL;
    line();

    // Faults: each prints its line
    (void)AT(V(7, 24));            // no page
    (void)AT(0xc0000000UL);        // no table
    (void)AT(0x0000010000000000UL); // beyond both halves
    AT(V(1, 8)) = 1;               // read only
    show("kept", AT(V(1, 8)));
    line();
    (void)AT(V(2, 8));             // the access flag
    AT(V(5, 4092)) = 5;            // read only and over its end
    asm volatile(".arch armv8.8-a\n cas x9, x9, [%0]" : : "r"(V(3, 12)) : "x9");           // not aligned, over 16 bytes
    asm volatile("ldtr x9, [%0]" : : "r"(V(0, 8)) : "x9");            // EL0 may not
    asm volatile("ldtr x9, [%0]\n mov %0, x9" : : "r"(V(3, 16)) : "x9");
    asm volatile("mov x30, %1\n blr %0" : : "r"(V(3, 0)), "r"(0UL) : "x30"); // EL0 can write it
    asm volatile("brk #77");
    asm volatile("mov x9, #9\n msr daifset, #15\n cmp x9, #9\n svc #5" : : : "x9", "cc");
    show("daif", READ(daif));
    line();
    u64 places[] = {V(0, 8), V(1, 8), V(2, 8), V(3, 8), V(5, 8), V(7, 8), 0x80212345UL, 0xfffffffffffff010UL};
    for (int i = 0; i < 8; i++) {
        for (int k = 0; k < 4; k++) {
            u64 r = translate(k & 1, k >> 1, places[i]);
            hex(r >= 0x40000000 ? r - (i < 6 || i == 7 ? (u64)pages : 0) : r);
            put(' ');
        }
        line();
    }

    // A page that goes away and comes back somewhere else
    level3[4] = (u64)pages[3] | KERNEL_PAGE;
    asm volatile("dsb ish\n tlbi vaae1, %0\n dsb ish\n isb" : : "r"(V(4, 0) >> 12));
    show("moved", AT(V(4, 16)));
    line();

    // Copies: directions, alignments, over pages
    u8 *area = pages[0];
    for (int i = 0; i < 16384; i++) area[i] = i * 7 + (i >> 8);
    static const int cases[][4] = {{0, 100, 5000, 9000}, {0, 1, 8193, 4096}, {1, 64, 3000, 5000}, {1, 3000, 64, 5000},
                                   {1, 3, 4, 777}, {1, 4, 3, 777}, {1, 8, 16, 4096}, {1, 9000, 0, 0}, {2, 5, 0xa5, 6000},
                                   {2, 4096, 0, 4096}, {2, 7000, 1, 3}};
    for (int i = 0; i < 11; i++) {
        copy(cases[i][0], area + cases[i][1], cases[i][0] == 2 ? (u8 *)(u64)cases[i][2] : area + cases[i][2], cases[i][3]);
        hex(sum(area, 16384));
        line();
    }

    // The timer and a software interrupt through the GIC
    GICD(0) = 1;
    GICC(0) = 1;
    GICC(4) = 0xff;
    show("lines", GICD(4) & 0x1f ? 1 : 0);
    show("version", GICC(0xfc) >> 16 & 15);
    line();
    GICD(0x100) = 1 << 27 | 1 << 3;
    WRITE(cntv_cval_el0, READ(cntvct_el0) + READ(cntfrq_el0) / 100);
    WRITE(cntv_ctl_el0, 1);
    show("early", GICC(0x18) & 1023);
    asm volatile("wfi");
    while (!(READ(cntv_ctl_el0) & 4)) {}
    show("masked", interrupts);
    line();
    asm volatile("msr daifclr, #2\n isb");
    while (interrupts < 1) {}
    GICD(0xf00) = 2 << 24 | 3;
    while (interrupts < 2) {}
    asm volatile("msr daifset, #2");

    // A program at EL0
    for (int i = 0; i < 4096; i++) pages[6][i] = user_code[i];
    asm volatile("ic iallu\n dsb ish\n isb");
    WRITE(sp_el0, V(3, 4096));
    asm volatile("adr x9, 1f\n msr tpidr_el1, x9\n msr elr_el1, %0\n msr spsr_el1, %1\n"
                 " mov x2, %2\n mov x3, %3\n mov x4, %4\n eret\n1:\n"
                 : : "r"(V(6, 0)), "r"(0x60000000UL), "r"(V(0, 8)), "r"(V(5, 8)), "r"(V(3, 16))
                 : "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13", "x14",
                   "x15", "x16", "x17", "x18", "x30", "memory", "cc");
    show("done", done);
    line();
    text("end\r\n");
    asm volatile("mov x0, #8\n movk x0, #0x8400, lsl #16\n hvc #0" : : : "x0");
    for (;;) {}
}
