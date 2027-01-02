static const char tag[] = "multi-b";
static __thread long b_tls = 11;

const char *from_b(void) { return tag; }

long bump(long value) {
    b_tls += value;
    return b_tls;
}
