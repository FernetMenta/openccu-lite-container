/* Control program: static, no libc, linked with 0x1000 segment alignment. On a 4 KiB kernel it prints a line and exits 0;
   on a 16 KiB kernel the loader cannot map its segments apart and it dies with SIGSEGV (or does not start). */
static const char msg[] = "ctl: ran\n";
static long sys3(long n, long a, long b, long c)
{
    register long x8 __asm__("x8") = n;
    register long x0 __asm__("x0") = a;
    register long x1 __asm__("x1") = b;
    register long x2 __asm__("x2") = c;
    __asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2) : "memory");
    return x0;
}
void _start(void)
{
    sys3(64, 1, (long)msg, sizeof msg - 1);
    sys3(93, 0, 0, 0);
    for (;;)
        ;
}
